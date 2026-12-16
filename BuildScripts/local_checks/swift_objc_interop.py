"""Compiler-AST-backed, target- and platform-aware Swift <-> Objective-C interop analyzer.

Uses the official Swift compiler frontend (`swift-frontend -frontend -dump-parse -swift-version 5`)
per platform target triple (`arm64-apple-ios*` / `arm64-apple-tvos*`) with line-preserving Swift
`#if` platform filtering (requiring zero experimental compiler flags so production macOS Xcode,
Windows, Linux, and WSL Swift toolchains all work identically) to build a structured cross-file
Swift-to-Objective-C interface index implementing Swift's exact selector synthesis rules
(`swiftlang/swift/lib/AST/Decl.cpp` + `PartsOfSpeech.def` 30-word preposition list).

Verifies Objective-C call sites against the index scoped by Xcode Target Membership and platform
conditional compilation (`#if os(tvOS)` vs `#if TARGET_OS_TV`), while failing closed on any
compiler, invocation, timeout, or AST parse error and cleanly separating:
  - Definite compile errors (mismatched selectors, preposition rule errors, omitted default args,
    class vs instance confusion, private/non-ObjC-representable members, wrong target/platform)
  - Verified exported Swift interfaces (explicit & implicit selectors, extensions, inheritance, properties)
  - Unverifiable calls (inherited external Apple framework superclass selectors or dynamic `id` sends)
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass, field
from enum import Enum
import hashlib
import json
import pathlib
import re
import shlex
import subprocess
import time
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Set, Tuple

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .objcpp_checker import (
    BuildConfigSettings,
    XcodeTargetInfo,
    _build_file_index,
    _rel,
    _swift_interface_header_name,
    parse_xcode_targets,
)
from .project_checker import strip_c_like_comments_and_strings
from .swift_checker import _resolve_swift_frontend
from .tool_registry import ToolInfo, host_description

AST_CACHE_SCHEMA_VERSION = "v4"
AST_DUMP_FLAGS_SIGNATURE = "-frontend -dump-parse -swift-version 5 -stdin"

# Exact 30-word preposition list from `swiftlang/swift/lib/Basic/PartsOfSpeech.def`
SWIFT_OBJC_PREPOSITIONS: frozenset[str] = frozenset({
    "above", "after", "along", "alongside", "as", "at", "before", "below",
    "by", "following", "for", "from", "given", "in", "including", "inside",
    "into", "matching", "of", "on", "passing", "preceding", "since", "to",
    "until", "using", "via", "when", "with", "within",
})

# Known NSObject base class selectors (so subclasses of plain NSObject can be verified strictly)
NSOBJECT_CLASS_SELECTORS: frozenset[str] = frozenset({
    "alloc", "new", "class", "superclass", "isSubclassOfClass:",
    "instancesRespondToSelector:", "conformsToProtocol:", "description",
    "debugDescription", "initialize", "load", "version", "setVersion:",
    "automaticallyNotifiesObserversForKey:", "keyPathsForValuesAffectingValueForKey:",
})

NSOBJECT_INSTANCE_SELECTORS: frozenset[str] = frozenset({
    "init", "class", "superclass", "isEqual:", "hash", "self",
    "isKindOfClass:", "isMemberOfClass:", "respondsToSelector:", "conformsToProtocol:",
    "description", "debugDescription", "performSelector:", "performSelector:withObject:",
    "performSelector:withObject:withObject:", "performSelectorOnMainThread:withObject:waitUntilDone:",
    "performSelectorInBackground:withObject:", "copy", "mutableCopy",
    "valueForKey:", "setValue:forKey:", "valueForKeyPath:", "setValue:forKeyPath:",
    "addObserver:forKeyPath:options:context:", "removeObserver:forKeyPath:",
    "removeObserver:forKeyPath:context:", "observeValueForKeyPath:ofObject:change:context:",
    "dealloc", "doesNotRecognizeSelector:", "forwardingTargetForSelector:",
})

# Common Apple framework base classes whose inherited selectors cannot be verified without Apple SDK
APPLE_FRAMEWORK_BASE_CLASSES: frozenset[str] = frozenset({
    "UIViewController", "UINavigationController", "UITabBarController", "UITableViewController",
    "UICollectionViewController", "UIPageViewController", "UISplitViewController",
    "UIAlertController", "UIActivityViewController", "UIDocumentPickerViewController",
    "UIView", "UIControl", "UIButton", "UILabel", "UIImageView", "UIScrollView",
    "UITableView", "UICollectionView", "UITableViewCell", "UICollectionViewCell",
    "UITextField", "UITextView", "UISlider", "UISwitch", "UISegmentedControl",
    "UIStackView", "UIVisualEffectView", "UIWindow", "UIResponder",
    "UIGestureRecognizer", "UITapGestureRecognizer", "UIPanGestureRecognizer",
    "UIPinchGestureRecognizer", "UILongPressGestureRecognizer", "UISwipeGestureRecognizer",
    "CALayer", "CAMetalLayer", "CAShapeLayer", "CAGradientLayer",
    "NSOperation", "NSManagedObject", "NSCoder", "NSFormatter", "NSNumberFormatter",
    "MTKView", "AVAudioEngine", "GCController", "SKScene", "SKNode", "SCNNode",
    "TVTopShelfContentProvider",
})

# Swift primitive types that are NOT ObjC-representable when Optional (`Int?`, `Bool?`, etc.)
SWIFT_NON_OBJC_OPTIONAL_PRIMITIVES: frozenset[str] = frozenset({
    "Bool", "Int", "Int8", "Int16", "Int32", "Int64",
    "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
    "Float", "Double", "CGFloat", "TimeInterval", "NSInteger", "NSUInteger",
    "Character", "UnicodeScalar",
})


class MemberKind(str, Enum):
    INITIALIZER = "initializer"
    INSTANCE_METHOD = "instance_method"
    CLASS_METHOD = "class_method"
    INSTANCE_PROPERTY = "instance_property"
    CLASS_PROPERTY = "class_property"


class ExportCertainty(str, Enum):
    CERTAIN_EXPORTED = "certain_exported"
    CERTAIN_NOT_EXPORTED = "certain_not_exported"
    UNVERIFIABLE = "unverifiable"


@dataclass
class SwiftParamSpec:
    api_name: str  # External argument label ("" or "_" if unlabeled)
    internal_name: str
    type_name: str
    has_default: bool = False


@dataclass
class ExportedMemberRecord:
    owner_type: str
    swift_name: str
    kind: MemberKind
    selector: str  # Primary ObjC selector (or getter selector for properties)
    setter_selector: Optional[str] = None  # Mutable var setter (`setFoo:`)
    explicit_selector: Optional[str] = None
    implicit_selector: Optional[str] = None
    param_count: int = 0
    params: List[SwiftParamSpec] = field(default_factory=list)
    return_type: str = "Void"
    access_level: str = "internal"
    is_mutable: bool = False
    is_override: bool = False
    is_required: bool = False
    is_convenience: bool = False
    has_default_args: bool = False
    has_objc_attr: bool = False
    is_throws: bool = False
    is_async: bool = False
    certainty: ExportCertainty = ExportCertainty.CERTAIN_EXPORTED
    certainty_reason: str = ""
    file_rel: str = ""
    line: int = 0


@dataclass
class ExportedTypeRecord:
    swift_name: str
    objc_name: str
    kind: str  # "class", "protocol", "enum", "extension"
    inherits: List[str] = field(default_factory=list)
    access_level: str = "internal"
    has_objc_attr: bool = False
    has_objc_members: bool = False
    file_rel: str = ""
    line: int = 0
    members: List[ExportedMemberRecord] = field(default_factory=list)


# ---------------------------------------------------------------------------
# Exact Swift Compiler Selector Synthesis (`Decl.cpp` + `StringExtras.cpp`)
# ---------------------------------------------------------------------------

def camel_case_first_word(ident: str) -> str:
    """Matches `swift::camel_case::getFirstWord` in `lib/Basic/StringExtras.cpp`."""
    if not ident:
        return ""
    if ident[0] == "_":
        return "_"
    n = len(ident)
    i = 0
    # Leading uppercase acronym (e.g., URLString -> URL, UTF8 -> UTF8)
    while i < n and ident[i].isupper():
        i += 1
    if i > 1:
        if i == n:
            return ident
        # Check plural suffix like URLs -> URLs
        end_next = i
        while end_next < n and ident[end_next].islower():
            end_next += 1
        tail = ident[i:end_next]
        if tail in {"s", "es", "ies"} and ident[i - 1:end_next] != "Is":
            return ident[:end_next]
        if ident[i].islower():
            return ident[:i - 1]
        return ident[:i]
    # Standard word starting with uppercase or lowercase
    while i < n and not ident[i].isupper() and ident[i] != "_":
        i += 1
    return ident[:i]


def camel_case_last_word(ident: str) -> str:
    """Matches `swift::camel_case::getLastWord` in `lib/Basic/StringExtras.cpp`."""
    if not ident:
        return ""
    words: List[str] = []
    pos = 0
    n = len(ident)
    while pos < n:
        w = camel_case_first_word(ident[pos:])
        if not w:
            break
        words.append(w)
        pos += len(w)
    return words[-1] if words else ident


def append_sentence_case(prefix: str, word: str) -> str:
    """Matches `swift::camel_case::appendSentenceCase`: uppercases first char if lowercase."""
    if not word:
        return prefix
    return prefix + word[0].upper() + word[1:]


def synthesize_swift_objc_selector(
    base_name: str,
    arg_labels: Sequence[str],
    is_init: bool = False,
    is_throws: bool = False,
    is_async: bool = False,
) -> str:
    """Synthesizes the exact implicit Objective-C selector for a Swift `init` or `func`.

    Mirrors `AbstractFunctionDecl::getObjCSelector` in `swiftlang/swift/lib/AST/Decl.cpp`:
      - Inserts `"With"` before the first argument label ONLY when NEITHER `firstWord(firstLabel)`
        NOR `lastWord(baseName)` is in Swift's 30-word `PartsOfSpeech.def` preposition list.
      - Handles `throws` (`error:` / `AndReturnError:`) and `async` (`completionHandler:` / `WithCompletionHandler:`).
    """
    base = "init" if is_init else base_name
    labels = [("" if lbl == "_" else lbl) for lbl in arg_labels]
    total_pieces = len(labels) + (1 if is_async else 0) + (1 if is_throws else 0)

    if total_pieces == 0:
        return base
    if total_pieces == 1 and len(labels) == 1 and labels[0] == "":
        return f"{base}:"

    pieces: List[str] = []
    # Piece 0
    if len(labels) == 0:
        if is_async:
            pieces.append(append_sentence_case(base, "WithCompletionHandler"))
            if is_throws:
                pieces.append("error")
        elif is_throws:
            pieces.append(append_sentence_case(base, "AndReturnError"))
    else:
        first_label = labels[0]
        if first_label == "":
            pieces.append(base)
        else:
            first_word = camel_case_first_word(first_label).lower()
            last_word = camel_case_last_word(base).lower()
            scratch = base
            if first_word not in SWIFT_OBJC_PREPOSITIONS and last_word not in SWIFT_OBJC_PREPOSITIONS:
                scratch = append_sentence_case(scratch, "With")
            scratch = append_sentence_case(scratch, first_label)
            pieces.append(scratch)

        for lbl in labels[1:]:
            pieces.append(lbl)
        if is_async:
            pieces.append("completionHandler")
        if is_throws:
            pieces.append("error")

    return "".join(f"{p}:" for p in pieces)


def synthesize_property_setter(prop_name: str) -> str:
    if not prop_name:
        return ""
    return "set" + prop_name[0].upper() + prop_name[1:] + ":"


def check_type_objc_representable(type_str: str) -> Tuple[bool, str]:
    """Conservative check for Swift types that definitely cannot be exported to Objective-C."""
    t = type_str.strip()
    if not t or t == "Void" or t == "()":
        return True, ""
    # Tuple return/param (excluding Void `()`)
    if t.startswith("(") and t.endswith(")") and "->" not in t and "," in t:
        return False, f"Swift tuple type '{t}' is not representable in Objective-C"
    # Optional Swift primitive (`Int?`, `Bool?`, `UInt32?`, `CGFloat?`, etc.)
    m_opt = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*[?!]$", t)
    if m_opt and m_opt.group(1) in SWIFT_NON_OBJC_OPTIONAL_PRIMITIVES:
        return False, f"Optional Swift primitive '{t}' is not representable in Objective-C"
    if re.match(r"^Optional<\s*([A-Za-z_][A-Za-z0-9_]*)\s*>$", t):
        inner = re.match(r"^Optional<\s*([A-Za-z_][A-Za-z0-9_]*)\s*>$", t).group(1)  # type: ignore[union-attr]
        if inner in SWIFT_NON_OBJC_OPTIONAL_PRIMITIVES:
            return False, f"Optional Swift primitive '{t}' is not representable in Objective-C"
    if re.match(r"^(?:Swift\.)?Result<", t):
        return False, f"Swift generic '{t}' is not representable in Objective-C"
    return True, ""


# ---------------------------------------------------------------------------
# Official Swift Compiler S-Expression AST Parser (`swift-frontend -dump-parse`)
# ---------------------------------------------------------------------------

@dataclass
class SExpNode:
    tag: str
    header: str
    children: List["SExpNode"] = field(default_factory=list)


class ASTExtractionStatus(str, Enum):
    OK = "ok"
    FILE_READ_FAILED = "file_read_failed"
    COMPILER_NOT_FOUND = "compiler_not_found"
    COMPILER_LAUNCH_FAILED = "compiler_launch_failed"
    COMPILER_TIMEOUT = "compiler_timeout"
    COMPILER_UNSUPPORTED_FLAG = "compiler_unsupported_flag"
    SOURCE_SYNTAX_ERROR = "source_syntax_error"
    COMPILER_NONZERO_EXIT = "compiler_nonzero_exit"
    EMPTY_COMPILER_OUTPUT = "empty_compiler_output"
    UNPARSEABLE_AST = "unparseable_ast"


@dataclass
class SwiftASTExtractionResult:
    file_rel: str
    target_triple: str
    status: ASTExtractionStatus
    records: List[ExportedTypeRecord] = field(default_factory=list)
    command: List[str] = field(default_factory=list)
    exit_code: Optional[int] = None
    stdout_excerpt: str = ""
    stderr_excerpt: str = ""
    error_message: str = ""
    cache_hit: bool = False
    cache_invalidated: bool = False


def _parse_swift_version_tuple(version_str: Optional[str]) -> Tuple[int, int]:
    if not version_str:
        return (6, 0)
    m = re.search(r"(?:Swift\s+version|swift-)(\d+)\.(\d+)", version_str, re.I)
    if m:
        return int(m.group(1)), int(m.group(2))
    m2 = re.search(r"(\d+)\.(\d+)", version_str)
    if m2:
        return int(m2.group(1)), int(m2.group(2))
    return (6, 0)


def _eval_swift_if_expr(
    expr: str,
    platform: str,
    active_defines: Set[str],
    swift_ver: Tuple[int, int],
) -> Optional[bool]:
    """Evaluates Swift `#if` / `#elseif` boolean expressions for iOS/tvOS targets."""
    tokens = re.findall(
        r"&&|\|\||!|\(|\)|(?:os|canImport|targetEnvironment|compiler|swift|arch)\s*\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*",
        expr,
    )
    if not tokens:
        return None
    pos = 0

    def eval_atom(tok: str) -> Optional[bool]:
        t = tok.strip()
        if t == "true":
            return True
        if t == "false":
            return False
        m_os = re.fullmatch(r"os\s*\(\s*([A-Za-z0-9_]+)\s*\)", t)
        if m_os:
            arg = m_os.group(1).lower()
            if platform == "tvos":
                return arg == "tvos"
            if platform == "ios":
                return arg == "ios"
            return arg == platform.lower()
        m_can = re.fullmatch(r"canImport\s*\(\s*([A-Za-z0-9_.]+)\s*\)", t)
        if m_can:
            mod = m_can.group(1)
            if mod in {"UIKit", "Foundation", "SwiftUI", "CoreGraphics", "AVFoundation", "Metal", "GameController", "Security", "CommonCrypto", "Combine", "os"}:
                return platform in {"ios", "tvos"}
            if mod in {"AppKit", "Cocoa"}:
                return platform == "macos"
            return True
        m_env = re.fullmatch(r"targetEnvironment\s*\(\s*([A-Za-z0-9_]+)\s*\)", t)
        if m_env:
            env_name = m_env.group(1).lower()
            if env_name in {"simulator", "maccatalyst"}:
                return False
            return False
        m_comp = re.fullmatch(r"(?:compiler|swift)\s*\(\s*(>=|<=|>|<|==)\s*(\d+)(?:\.(\d+))?(?:\.\d+)?\s*\)", t)
        if m_comp:
            op, maj, mn = m_comp.group(1), int(m_comp.group(2)), int(m_comp.group(3) or "0")
            rhs = (maj, mn)
            if op == ">=":
                return swift_ver >= rhs
            if op == "<=":
                return swift_ver <= rhs
            if op == ">":
                return swift_ver > rhs
            if op == "<":
                return swift_ver < rhs
            return swift_ver == rhs
        m_arch = re.fullmatch(r"arch\s*\(\s*([A-Za-z0-9_]+)\s*\)", t)
        if m_arch:
            return m_arch.group(1).lower() in {"arm64", "arm64e"}
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", t):
            return t in active_defines
        return None

    def parse_or() -> Optional[bool]:
        nonlocal pos
        left = parse_and()
        while pos < len(tokens) and tokens[pos] == "||":
            pos += 1
            right = parse_and()
            if left is True or right is True:
                left = True
            elif left is False and right is False:
                left = False
            else:
                left = None
        return left

    def parse_and() -> Optional[bool]:
        nonlocal pos
        left = parse_not()
        while pos < len(tokens) and tokens[pos] == "&&":
            pos += 1
            right = parse_not()
            if left is False or right is False:
                left = False
            elif left is True and right is True:
                left = True
            else:
                left = None
        return left

    def parse_not() -> Optional[bool]:
        nonlocal pos
        if pos < len(tokens) and tokens[pos] == "!":
            pos += 1
            val = parse_not()
            return (not val) if val is not None else None
        if pos < len(tokens) and tokens[pos] == "(":
            pos += 1
            val = parse_or()
            if pos < len(tokens) and tokens[pos] == ")":
                pos += 1
            return val
        if pos < len(tokens):
            tok = tokens[pos]
            pos += 1
            return eval_atom(tok)
        return None

    return parse_or()


def _filter_swift_for_platform(
    raw_text: str,
    platform: str,
    active_defines: Set[str],
    swift_ver: Tuple[int, int],
) -> str:
    """Evaluates Swift `#if` / `#elseif` / `#else` / `#endif` preserving exact 1-based line numbers.

    Plain `swift-frontend -frontend -dump-parse` (without experimental `ParserASTGen`, which Apple's
    production Xcode Swift compiler rejects) omits declarations inside `IfConfigDecl` blocks.
    Evaluating conditional compilation blocks while blanking directive/inactive lines lets standard
    `-dump-parse` parse all active declarations identically on macOS Xcode, Windows, Linux, and WSL.
    """
    out_lines: List[str] = []
    # Stack items: (parent_active, branch_active, any_branch_taken)
    stack: List[Tuple[bool, bool, bool]] = []
    block_comment_depth = 0
    in_multiline_string = False

    for line in raw_text.splitlines():
        parent_active = all(item[1] for item in stack)
        s = line.strip()

        if block_comment_depth == 0 and not in_multiline_string:
            m_if = re.match(r"^#\s*if\s+(.+?)(?://.*)?$", s)
            m_elif = re.match(r"^#\s*elseif\s+(.+?)(?://.*)?$", s)
            m_else = re.match(r"^#\s*else\b", s)
            m_endif = re.match(r"^#\s*endif\b", s)

            if m_if:
                cond = _eval_swift_if_expr(m_if.group(1), platform, active_defines, swift_ver)
                eff = True if cond is None else cond
                stack.append((parent_active, parent_active and eff, eff))
                out_lines.append("")
                continue
            if m_elif and stack:
                p_act, _, taken = stack.pop()
                cond = _eval_swift_if_expr(m_elif.group(1), platform, active_defines, swift_ver)
                eff = (not taken) and (True if cond is None else cond)
                stack.append((p_act, p_act and eff, taken or eff))
                out_lines.append("")
                continue
            if m_else and stack:
                p_act, _, taken = stack.pop()
                eff = not taken
                stack.append((p_act, p_act and eff, True))
                out_lines.append("")
                continue
            if m_endif and stack:
                stack.pop()
                out_lines.append("")
                continue

        # Track nested Swift block comments `/* ... */` and `"""` multiline strings
        idx = 0
        n = len(line)
        while idx < n:
            if not in_multiline_string and line[idx:idx + 2] == "/*":
                block_comment_depth += 1
                idx += 2
                continue
            if not in_multiline_string and block_comment_depth > 0 and line[idx:idx + 2] == "*/":
                block_comment_depth -= 1
                idx += 2
                continue
            if block_comment_depth == 0 and line[idx:idx + 2] == "//" and not in_multiline_string:
                break
            if block_comment_depth == 0 and line[idx:idx + 3] == '"""':
                in_multiline_string = not in_multiline_string
                idx += 3
                continue
            idx += 1

        out_lines.append(line if parent_active else "")

    return "\n".join(out_lines) + ("\n" if raw_text.endswith("\n") else "")


def _parse_swift_dump_sexp(dump_text: str) -> Tuple[List[SExpNode], bool]:
    """Parses indentation-structured S-expressions emitted by `swift-frontend -dump-parse`.

    Returns `(roots, has_source_file_root)`. Only retains top-level & type-member declaration
    subtrees (skips deep function body `brace_stmt` nodes for fast O(N) parsing).
    """
    roots: List[SExpNode] = []
    stack: List[Tuple[int, SExpNode]] = []
    skip_indent: Optional[int] = None

    for raw_line in dump_text.splitlines():
        if not raw_line.strip():
            continue
        indent = len(raw_line) - len(raw_line.lstrip(" "))
        stripped = raw_line[indent:]

        if skip_indent is not None:
            if indent > skip_indent:
                continue
            skip_indent = None

        if not stripped.startswith("("):
            continue

        # Extract node tag
        m_tag = re.match(r"\(([A-Za-z0-9_=-]+)(.*)", stripped)
        if not m_tag:
            continue
        tag = m_tag.group(1)
        rest = m_tag.group(2)

        # Skip function/accessor bodies (`brace_stmt`) — we only need declarations & attributes!
        if tag in {"brace_stmt", "original_init=sequence_expr", "processed_init=sequence_expr"}:
            skip_indent = indent
            continue

        node = SExpNode(tag=tag, header=rest)
        while stack and stack[-1][0] >= indent:
            stack.pop()
        if stack:
            stack[-1][1].children.append(node)
        else:
            roots.append(node)
        stack.append((indent, node))

    has_source_file = any(r.tag == "source_file" for r in roots)
    return roots, has_source_file


def _extract_range_line(header: str) -> int:
    # Use greedy `[^\]]+` before `:LINE:COL` so Windows drive-letter colons (e.g. `C:\...`) are handled cleanly.
    m = re.search(r"range=\[[^\]]+?:(\d+):\d+(?:\s*-|\])", header)
    if m:
        return int(m.group(1))
    # Fallback: match the start path:line:col before ` - ` or `]`
    m2 = re.search(r"range=\[(.+?)\]", header)
    if m2:
        first_part = m2.group(1).split(" - ", 1)[0]
        lm = re.search(r":(\d+):\d+$", first_part)
        if lm:
            return int(lm.group(1))
    return 0


def _extract_decl_quoted_name(header: str) -> str:
    # Swift 6.x format: `decl_context=... range=[...] "Name" ...`
    m = re.search(r'\]\s*"([^"]+)"', header)
    if m:
        return m.group(1)
    # Swift 5.x format: `"Name" range=[...] ...` or standalone `"Name"`
    m2 = re.search(r'^\s*"([^"]+)"', header)
    if m2:
        return m2.group(1)
    # Fallback: first quoted token not preceded by `=`
    m3 = re.search(r'(?<!=)\s+"([^"]+)"', header)
    return m3.group(1) if m3 else ""


def _extract_attr_info(node: SExpNode) -> Tuple[str, bool, Optional[str], bool]:
    """Returns (access_level, has_objc, explicit_objc_name, has_objc_members) across Swift 5.9–6.4 AST formats."""
    access = "internal"
    # Support inline `access=<level>` (Swift 5.x/6.x) as well as child `access_control_attr`
    inline_acc = re.search(r"\baccess=(open|public|package|internal|fileprivate|private)\b", node.header)
    if inline_acc:
        access = inline_acc.group(1)

    has_objc = bool(re.search(r"(?:^|\s)@objc\b", node.header))
    explicit_objc: Optional[str] = None
    inline_objc_name = re.search(r"@objc\s*\(\s*([^)]+)\s*\)", node.header)
    if inline_objc_name:
        has_objc = True
        explicit_objc = inline_objc_name.group(1).strip()
    has_objc_members = bool(re.search(r"(?:^|\s)@objcMembers\b", node.header))

    for ch in node.children:
        if ch.tag == "access_control_attr":
            am = re.search(r"access_level=([a-z]+)", ch.header)
            if am:
                access = am.group(1)
        elif ch.tag == "objc_attr":
            has_objc = True
            nm = re.search(r'name="([^"]+)"', ch.header)
            if nm:
                explicit_objc = nm.group(1)
        elif ch.tag == "objc_members_attr":
            has_objc_members = True
    return access, has_objc, explicit_objc, has_objc_members


def _extract_inheritance_from_source(source_lines: Sequence[str], decl_line: int, kind: str, name: str) -> List[str]:
    """Reads the inheritance/conformance clause for a Swift class/protocol/extension at `decl_line`."""
    if decl_line <= 0 or decl_line > len(source_lines):
        return []
    # Collect lines from decl_line until `{`
    chunk_parts: List[str] = []
    for idx in range(decl_line - 1, min(len(source_lines), decl_line + 8)):
        line = source_lines[idx]
        chunk_parts.append(line)
        if "{" in line:
            break
    header = " ".join(chunk_parts)
    header = strip_c_like_comments_and_strings(header, keep_strings=False)
    brace = header.find("{")
    if brace != -1:
        header = header[:brace]
    # Remove `where ...` clause
    header = re.sub(r"\bwhere\b.*$", "", header)
    m = re.search(rf"\b{re.escape(kind)}\s+{re.escape(name)}\b(?:<[^>]+>)?\s*:\s*(.+)$", header)
    if not m:
        return []
    raw_list = m.group(1)
    # Split top-level commas
    items: List[str] = []
    depth = 0
    cur: List[str] = []
    for ch in raw_list:
        if ch in "<([":
            depth += 1
        elif ch in ">)]":
            depth = max(0, depth - 1)
        if ch == "," and depth == 0:
            tok = "".join(cur).strip()
            if tok:
                items.append(tok.split("<", 1)[0].strip())
            cur = []
        else:
            cur.append(ch)
    if cur:
        tok = "".join(cur).strip()
        if tok:
            items.append(tok.split("<", 1)[0].strip())
    return items


def _extract_param_types_from_source(source_lines: Sequence[str], param_range_header: str) -> List[str]:
    """Reads exact source text inside `(parameter_list range=[file:L1:C1 - line:L2:C2])` to extract param types."""
    rm = re.search(r"range=\[(.+?)\s*-\s*(?:line:)?(\d+):(\d+)\]", param_range_header)
    if not rm:
        return []
    start_m = re.search(r":(\d+):(\d+)$", rm.group(1))
    if not start_m:
        return []
    l1, c1, l2, c2 = int(start_m.group(1)), int(start_m.group(2)), int(rm.group(2)), int(rm.group(3))
    if l1 <= 0 or l2 > len(source_lines) or l1 > l2:
        return []
    if l1 == l2:
        snippet = source_lines[l1 - 1][max(0, c1 - 1):c2]
    else:
        parts = [source_lines[l1 - 1][max(0, c1 - 1):]]
        for ln in range(l1, l2 - 1):
            parts.append(source_lines[ln])
        parts.append(source_lines[l2 - 1][:c2])
        snippet = "\n".join(parts)
    snippet = strip_c_like_comments_and_strings(snippet, keep_strings=False).strip()
    if snippet.startswith("(") and snippet.endswith(")"):
        snippet = snippet[1:-1].strip()
    if not snippet:
        return []
    # Split top-level commas
    types: List[str] = []
    depth = 0
    cur: List[str] = []
    for ch in snippet:
        if ch in "([<":
            depth += 1
        elif ch in ")]>":
            depth = max(0, depth - 1)
        if ch == "," and depth == 0:
            part = "".join(cur).strip()
            if ":" in part:
                rhs = part.split(":", 1)[1]
                # Strip default value `= ...` at depth 0
                eq_idx = _find_top_level_char(rhs, "=")
                if eq_idx != -1:
                    rhs = rhs[:eq_idx]
                rhs = re.sub(r"@\w+(?:\([^)]*\))?\s*", "", rhs).strip()
                types.append(rhs)
            cur = []
        else:
            cur.append(ch)
    if cur:
        part = "".join(cur).strip()
        if ":" in part:
            rhs = part.split(":", 1)[1]
            eq_idx = _find_top_level_char(rhs, "=")
            if eq_idx != -1:
                rhs = rhs[:eq_idx]
            rhs = re.sub(r"@\w+(?:\([^)]*\))?\s*", "", rhs).strip()
            types.append(rhs)
    return types


def _find_top_level_char(text: str, target: str) -> int:
    depth = 0
    for idx, ch in enumerate(text):
        if ch in "([<":
            depth += 1
        elif ch in ")]>":
            depth = max(0, depth - 1)
        elif ch == target and depth == 0:
            return idx
    return -1


def _extract_decl_header_snippet(source_lines: Sequence[str], line: int) -> str:
    if line <= 0 or line > len(source_lines):
        return ""
    parts: List[str] = []
    for idx in range(line - 1, min(len(source_lines), line + 12)):
        s = source_lines[idx]
        parts.append(s)
        if "{" in s:
            break
    joined = " ".join(parts)
    joined = strip_c_like_comments_and_strings(joined, keep_strings=False)
    brace = joined.find("{")
    return joined[:brace] if brace != -1 else joined


def _extract_extension_target_name(source_lines: Sequence[str], line: int) -> str:
    header = _extract_decl_header_snippet(source_lines, line)
    m = re.search(r"\bextension\s+([A-Za-z_][A-Za-z0-9_.]*)", header)
    return m.group(1) if m else ""


def _build_types_from_ast(
    roots: List[SExpNode],
    source_lines: Sequence[str],
    file_rel: str,
) -> List[ExportedTypeRecord]:
    types: List[ExportedTypeRecord] = []

    def _visit_type_decl(node: SExpNode, kind: str) -> None:
        line = _extract_range_line(node.header)
        if kind == "extension":
            swift_name = _extract_extension_target_name(source_lines, line)
            if not swift_name:
                return
            inherits = _extract_inheritance_from_source(source_lines, line, "extension", swift_name)
        else:
            swift_name = _extract_decl_quoted_name(node.header)
            if not swift_name:
                return
            inherits = _extract_inheritance_from_source(source_lines, line, kind, swift_name)

        access, has_objc, explicit_objc_name, has_objc_members = _extract_attr_info(node)
        objc_name = explicit_objc_name or swift_name
        type_rec = ExportedTypeRecord(
            swift_name=swift_name,
            objc_name=objc_name,
            kind=kind,
            inherits=inherits,
            access_level=access,
            has_objc_attr=has_objc or has_objc_members,
            has_objc_members=has_objc_members,
            file_rel=file_rel,
            line=line,
        )

        # Collect var types from sibling pattern_binding_decl nodes
        var_types: Dict[str, str] = {}
        for ch in node.children:
            if ch.tag == "pattern_binding_decl":
                _collect_pattern_binding_types(ch, var_types)

        for ch in node.children:
            if ch.tag in {"constructor_decl", "func_decl"}:
                member = _parse_callable_member(ch, type_rec, source_lines, file_rel)
                if member is not None:
                    type_rec.members.append(member)
            elif ch.tag == "var_decl":
                member = _parse_var_member(ch, type_rec, var_types, source_lines, file_rel)
                if member is not None:
                    type_rec.members.append(member)
            elif ch.tag == "class_decl":
                _visit_type_decl(ch, "class")
            elif ch.tag in {"protocol", "protocol_decl"}:
                _visit_type_decl(ch, "protocol")

        types.append(type_rec)

    def _walk(nodes: Sequence[SExpNode]) -> None:
        for n in nodes:
            if n.tag == "class_decl":
                _visit_type_decl(n, "class")
            elif n.tag in {"protocol", "protocol_decl"}:
                _visit_type_decl(n, "protocol")
            elif n.tag == "extension_decl":
                _visit_type_decl(n, "extension")
            elif n.tag == "enum_decl":
                _visit_type_decl(n, "enum")
            else:
                _walk(n.children)

    _walk(roots)
    return types


def _collect_pattern_binding_types(pbd: SExpNode, out: Dict[str, str]) -> None:
    def _walk(node: SExpNode) -> None:
        if node.tag == "pattern_typed" and len(node.children) >= 2:
            name_node = node.children[0]
            type_node = node.children[1]
            nm = re.search(r'"([^"]+)"', name_node.header)
            tm = re.search(r'id="([^"]+)"', type_node.header)
            if nm and tm:
                tname = tm.group(1)
                if type_node.tag == "type_optional":
                    tname += "?"
                out[nm.group(1)] = tname
            elif nm and type_node.tag == "type_optional" and type_node.children:
                im = re.search(r'id="([^"]+)"', type_node.children[0].header)
                if im:
                    out[nm.group(1)] = im.group(1) + "?"
        for c in node.children:
            _walk(c)
    _walk(pbd)


def _parse_callable_member(
    node: SExpNode,
    owner: ExportedTypeRecord,
    source_lines: Sequence[str],
    file_rel: str,
) -> Optional[ExportedMemberRecord]:
    is_init = node.tag == "constructor_decl"
    line = _extract_range_line(node.header)
    swift_name = _extract_decl_quoted_name(node.header)
    if not swift_name:
        return None
    base_name = "init" if is_init else swift_name.split("(", 1)[0]

    access, has_objc, explicit_sel, _ = _extract_attr_info(node)
    is_static = " static" in node.header or " class" in node.header
    is_override = any(c.tag == "override_attr" for c in node.children) or bool(re.search(r"\boverride\b", node.header))
    is_required = any(c.tag == "required_attr" for c in node.children) or " required" in node.header
    is_convenience = " convenience" in node.header
    has_nonobjc = any(c.tag in {"non_objc_attr", "nonobjc_attr"} for c in node.children) or "@nonobjc" in node.header

    # Detect throws / async from header snippet (before body `{`)
    hdr_snippet = _extract_decl_header_snippet(source_lines, line)
    is_throws = bool(re.search(r"\)\s*(?:async\s+)?throws\b", hdr_snippet))
    is_async = bool(re.search(r"\)\s*async\b", hdr_snippet))

    # Extract parameters from AST `parameter_list`
    params: List[SwiftParamSpec] = []
    param_types: List[str] = []
    param_list_node = next((c for c in node.children if c.tag == "parameter_list"), None)
    if param_list_node is not None:
        param_types = _extract_param_types_from_source(source_lines, param_list_node.header)
        for idx, pnode in enumerate(c for c in param_list_node.children if c.tag == "parameter"):
            iname_m = re.match(r'\s*"([^"]*)"', pnode.header)
            iname = iname_m.group(1) if iname_m else ""
            api_m = re.search(r'(?:apiName|api_name)="([^"]*)"', pnode.header)
            api_name = api_m.group(1) if api_m else "_"
            has_def = "default_arg=" in pnode.header
            tstr = param_types[idx] if idx < len(param_types) else ""
            params.append(SwiftParamSpec(api_name=api_name, internal_name=iname, type_name=tstr, has_default=has_def))

    # Return type
    ret_type = "Void"
    for ch in node.children:
        if ch.tag.startswith("result="):
            rm = re.search(r'id="([^"]+)"', ch.header)
            if rm:
                ret_type = rm.group(1)
            elif "type_optional" in ch.tag and ch.children:
                im = re.search(r'id="([^"]+)"', ch.children[0].header)
                if im:
                    ret_type = im.group(1) + "?"

    # Check if method is exposed to Objective-C
    exposed_by_context = (
        has_objc
        or owner.has_objc_members
        or (owner.kind == "protocol" and owner.has_objc_attr)
        or (owner.kind == "extension" and owner.has_objc_attr)
        or is_override
    )

    implicit_sel = synthesize_swift_objc_selector(
        base_name=base_name,
        arg_labels=[p.api_name for p in params],
        is_init=is_init,
        is_throws=is_throws,
        is_async=is_async,
    )
    selector = explicit_sel or implicit_sel

    certainty = ExportCertainty.CERTAIN_EXPORTED
    reason = "explicit @objc selector" if explicit_sel else "synthesized via Swift Decl.cpp rules"

    if has_nonobjc:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = "marked @nonobjc"
    elif access in {"private", "fileprivate"}:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = f"access level '{access}' is not emitted to -Swift.h"
    elif not exposed_by_context:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = "lacks @objc and enclosing type is not @objcMembers"
    else:
        for p in params:
            ok, why = check_type_objc_representable(p.type_name)
            if not ok:
                certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
                reason = why
                break
        if certainty == ExportCertainty.CERTAIN_EXPORTED:
            ok, why = check_type_objc_representable(ret_type)
            if not ok:
                certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
                reason = why

    kind = (
        MemberKind.INITIALIZER
        if is_init
        else (MemberKind.CLASS_METHOD if is_static else MemberKind.INSTANCE_METHOD)
    )
    return ExportedMemberRecord(
        owner_type=owner.objc_name,
        swift_name=swift_name,
        kind=kind,
        selector=selector,
        explicit_selector=explicit_sel,
        implicit_selector=implicit_sel,
        param_count=len(params) + (1 if is_throws else 0) + (1 if is_async else 0),
        params=params,
        return_type=ret_type,
        access_level=access,
        is_override=is_override,
        is_required=is_required,
        is_convenience=is_convenience,
        has_default_args=any(p.has_default for p in params),
        has_objc_attr=has_objc or owner.has_objc_members,
        is_throws=is_throws,
        is_async=is_async,
        certainty=certainty,
        certainty_reason=reason,
        file_rel=file_rel,
        line=line,
    )


def _parse_var_member(
    node: SExpNode,
    owner: ExportedTypeRecord,
    var_types: Dict[str, str],
    source_lines: Sequence[str],
    file_rel: str,
) -> Optional[ExportedMemberRecord]:
    line = _extract_range_line(node.header)
    swift_name = _extract_decl_quoted_name(node.header)
    if not swift_name:
        return None
    access, has_objc, explicit_sel, _ = _extract_attr_info(node)
    has_nonobjc = any(c.tag in {"non_objc_attr", "nonobjc_attr"} for c in node.children) or "@nonobjc" in node.header
    is_static = " static" in node.header or " class" in node.header
    is_let = " let" in node.header
    is_override = any(c.tag == "override_attr" for c in node.children) or bool(re.search(r"\boverride\b", node.header))

    # Check if computed read-only (has `get` accessor without `set`, and not stored `var`)
    has_setter_accessor = any(c.tag == "accessor_decl" and " set" in c.header for c in node.children)
    has_getter_only = any(c.tag == "accessor_decl" and " get" in c.header for c in node.children) and not has_setter_accessor
    # Check `private(set)` / `fileprivate(set)` strictly on this property's own declaration line(s) (and AST attrs),
    # never scanning forward past the end of a stored property into subsequent declarations.
    own_var_line = source_lines[line - 1] if 0 < line <= len(source_lines) else ""
    is_private_set = (
        "setter_access=private" in node.header
        or "setter_access=fileprivate" in node.header
        or any(
            c.tag in {"setter_access_control_attr", "access_control_attr"}
            and ("setter_access=private" in c.header or "setter_access=fileprivate" in c.header)
            for c in node.children
        )
        or bool(re.search(r"\b(?:private|fileprivate)\s*\(\s*set\s*\)", own_var_line))
    )
    is_mutable = (not is_let) and (not has_getter_only) and (not is_private_set)

    exposed_by_context = (
        has_objc
        or owner.has_objc_members
        or (owner.kind == "protocol" and owner.has_objc_attr)
        or (owner.kind == "extension" and owner.has_objc_attr)
        or is_override
    )

    prop_type = var_types.get(swift_name, "")
    getter_sel = explicit_sel or swift_name
    setter_sel = synthesize_property_setter(swift_name) if is_mutable else None

    certainty = ExportCertainty.CERTAIN_EXPORTED
    reason = "explicit @objc property" if explicit_sel else "property exported via @objc/@objcMembers"
    if has_nonobjc:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = "marked @nonobjc"
    elif access in {"private", "fileprivate"}:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = f"access level '{access}' is not emitted to -Swift.h"
    elif not exposed_by_context:
        certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
        reason = "lacks @objc and enclosing type is not @objcMembers"
    else:
        ok, why = check_type_objc_representable(prop_type)
        if not ok:
            certainty = ExportCertainty.CERTAIN_NOT_EXPORTED
            reason = why

    return ExportedMemberRecord(
        owner_type=owner.objc_name,
        swift_name=swift_name,
        kind=MemberKind.CLASS_PROPERTY if is_static else MemberKind.INSTANCE_PROPERTY,
        selector=getter_sel,
        setter_selector=setter_sel,
        explicit_selector=explicit_sel,
        implicit_selector=swift_name,
        param_count=0,
        return_type=prop_type or "Any",
        access_level=access,
        is_mutable=is_mutable,
        is_override=is_override,
        has_objc_attr=has_objc or owner.has_objc_members,
        certainty=certainty,
        certainty_reason=reason,
        file_rel=file_rel,
        line=line,
    )


def _excerpt(text: str, limit: int = 400) -> str:
    cleaned = " ".join(line.strip() for line in text.splitlines() if line.strip())
    if len(cleaned) <= limit:
        return cleaned
    return cleaned[:limit] + "..."


def _classify_nonzero_compiler_error(stderr_text: str, stdout_text: str) -> ASTExtractionStatus:
    combined = (stderr_text + "\n" + stdout_text).lower()
    unsupported_markers = (
        "unknown argument",
        "unsupported option",
        "unrecognized option",
        "unknown option",
        "cannot be enabled in production compiler",
        "experimental feature",
        "invalid value",
        "unsupported target",
    )
    if any(marker in combined for marker in unsupported_markers):
        return ASTExtractionStatus.COMPILER_UNSUPPORTED_FLAG
    if re.search(r":\d+:\d+:\s*error:", stderr_text) or "<stdin>:" in stderr_text and "error:" in stderr_text.lower():
        return ASTExtractionStatus.SOURCE_SYNTAX_ERROR
    return ASTExtractionStatus.COMPILER_NONZERO_EXIT


def _dump_and_extract_swift_file(
    repo_root: pathlib.Path,
    swift_path: pathlib.Path,
    frontend_path: str,
    target_triple: str,
    platform: str,
    active_defines: Sequence[str],
    compiler_version: str,
    cache_dir: pathlib.Path,
    timeout_sec: int = 30,
) -> SwiftASTExtractionResult:
    """Extracts Swift declarations via official `swift-frontend -frontend -dump-parse`, failing closed on errors."""
    rel = _rel(repo_root, swift_path)
    try:
        st = swift_path.stat()
        raw = swift_path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.FILE_READ_FAILED,
            error_message=f"Failed to read Swift source file '{rel}': {type(exc).__name__}: {exc}",
        )

    defines_sorted = sorted(set(active_defines))
    defines_key = ",".join(defines_sorted)
    swift_ver = _parse_swift_version_tuple(compiler_version)
    cmd = [
        frontend_path,
        "-frontend",
        "-dump-parse",
        "-swift-version",
        "5",
        "-target",
        target_triple,
        "-",
    ]
    key_material = (
        f"{rel}|{st.st_mtime_ns}|{st.st_size}|{target_triple}|{platform}|{defines_key}|"
        f"{frontend_path}|{compiler_version}|{AST_DUMP_FLAGS_SIGNATURE}|{AST_CACHE_SCHEMA_VERSION}"
    )
    cache_key = hashlib.sha256(key_material.encode("utf-8")).hexdigest()[:24]
    cache_file = cache_dir / f"{cache_key}.json"
    cache_invalidated = False
    if cache_file.is_file():
        try:
            payload = json.loads(cache_file.read_text(encoding="utf-8"))
            if (
                isinstance(payload, dict)
                and payload.get("schema_version") == AST_CACHE_SCHEMA_VERSION
                and payload.get("compiler_version") == compiler_version
                and payload.get("frontend_path") == frontend_path
                and payload.get("target_triple") == target_triple
                and payload.get("flags_signature") == AST_DUMP_FLAGS_SIGNATURE
                and payload.get("defines_key") == defines_key
                and isinstance(payload.get("records"), list)
            ):
                records = [_deserialize_type_record(d) for d in payload["records"]]
                return SwiftASTExtractionResult(
                    file_rel=rel,
                    target_triple=target_triple,
                    status=ASTExtractionStatus.OK,
                    records=records,
                    command=cmd,
                    exit_code=0,
                    cache_hit=True,
                )
            cache_invalidated = True
        except Exception:
            cache_invalidated = True

    filtered_swift = _filter_swift_for_platform(raw, platform, set(defines_sorted), swift_ver)
    try:
        proc = subprocess.run(
            cmd,
            input=filtered_swift,
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout_sec,
        )
    except FileNotFoundError as exc:
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.COMPILER_NOT_FOUND,
            command=cmd,
            error_message=f"Swift frontend executable not found: '{frontend_path}' ({exc})",
            cache_invalidated=cache_invalidated,
        )
    except subprocess.TimeoutExpired as exc:
        stderr_out = (exc.stderr or "") if isinstance(exc.stderr, str) else ""
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.COMPILER_TIMEOUT,
            command=cmd,
            stderr_excerpt=_excerpt(stderr_out),
            error_message=f"swift-frontend -dump-parse timed out after {timeout_sec}s on '{rel}' ({target_triple}).",
            cache_invalidated=cache_invalidated,
        )
    except OSError as exc:
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.COMPILER_LAUNCH_FAILED,
            command=cmd,
            error_message=f"Failed to launch swift-frontend '{frontend_path}': {type(exc).__name__}: {exc}",
            cache_invalidated=cache_invalidated,
        )

    stdout_txt = proc.stdout or ""
    stderr_txt = proc.stderr or ""
    if proc.returncode != 0:
        status = _classify_nonzero_compiler_error(stderr_txt, stdout_txt)
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=status,
            command=cmd,
            exit_code=proc.returncode,
            stdout_excerpt=_excerpt(stdout_txt),
            stderr_excerpt=_excerpt(stderr_txt),
            error_message=(
                f"swift-frontend exited with code {proc.returncode} for '{rel}' ({target_triple}): "
                f"{_excerpt(stderr_txt or stdout_txt) or '<no compiler output>'}"
            ),
            cache_invalidated=cache_invalidated,
        )

    # Prefer stdout if it carries the AST, falling back to stderr (some Swift builds write dumps to stderr)
    dump_text = ""
    if "(source_file" in stdout_txt:
        dump_text = stdout_txt
    elif "(source_file" in stderr_txt:
        dump_text = stderr_txt
    else:
        combined_nonempty = (stdout_txt + "\n" + stderr_txt).strip()
        if not combined_nonempty:
            return SwiftASTExtractionResult(
                file_rel=rel,
                target_triple=target_triple,
                status=ASTExtractionStatus.EMPTY_COMPILER_OUTPUT,
                command=cmd,
                exit_code=proc.returncode,
                error_message=f"swift-frontend exited 0 but emitted empty AST output for '{rel}' ({target_triple}).",
                cache_invalidated=cache_invalidated,
            )
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.UNPARSEABLE_AST,
            command=cmd,
            exit_code=proc.returncode,
            stdout_excerpt=_excerpt(stdout_txt),
            stderr_excerpt=_excerpt(stderr_txt),
            error_message=(
                f"swift-frontend exited 0 but output did not contain a valid '(source_file ...)' AST for '{rel}' "
                f"({target_triple}): {_excerpt(combined_nonempty)}"
            ),
            cache_invalidated=cache_invalidated,
        )

    roots, has_source_file = _parse_swift_dump_sexp(dump_text)
    if not has_source_file:
        return SwiftASTExtractionResult(
            file_rel=rel,
            target_triple=target_triple,
            status=ASTExtractionStatus.UNPARSEABLE_AST,
            command=cmd,
            exit_code=proc.returncode,
            stdout_excerpt=_excerpt(stdout_txt),
            stderr_excerpt=_excerpt(stderr_txt),
            error_message=f"Failed to parse '(source_file ...)' root node from swift-frontend AST for '{rel}'.",
            cache_invalidated=cache_invalidated,
        )

    source_lines = raw.splitlines()
    records = _build_types_from_ast(roots, source_lines, rel)

    # Only persist validated, successful extractions into the disk cache
    try:
        cache_dir.mkdir(parents=True, exist_ok=True)
        cache_payload = {
            "schema_version": AST_CACHE_SCHEMA_VERSION,
            "compiler_version": compiler_version,
            "frontend_path": frontend_path,
            "target_triple": target_triple,
            "flags_signature": AST_DUMP_FLAGS_SIGNATURE,
            "defines_key": defines_key,
            "records": [_serialize_type_record(r) for r in records],
        }
        cache_file.write_text(json.dumps(cache_payload, ensure_ascii=False), encoding="utf-8")
    except OSError:
        pass

    return SwiftASTExtractionResult(
        file_rel=rel,
        target_triple=target_triple,
        status=ASTExtractionStatus.OK,
        records=records,
        command=cmd,
        exit_code=0,
        cache_hit=False,
        cache_invalidated=cache_invalidated,
    )


def _serialize_type_record(rec: ExportedTypeRecord) -> Dict[str, Any]:
    d = asdict(rec)
    for m in d["members"]:
        m["kind"] = m["kind"].value if isinstance(m["kind"], Enum) else m["kind"]
        m["certainty"] = m["certainty"].value if isinstance(m["certainty"], Enum) else m["certainty"]
    return d


def _deserialize_type_record(d: Dict[str, Any]) -> ExportedTypeRecord:
    members: List[ExportedMemberRecord] = []
    for m in d.get("members", []):
        params = [SwiftParamSpec(**p) for p in m.get("params", [])]
        members.append(
            ExportedMemberRecord(
                owner_type=m["owner_type"],
                swift_name=m["swift_name"],
                kind=MemberKind(m["kind"]),
                selector=m["selector"],
                setter_selector=m.get("setter_selector"),
                explicit_selector=m.get("explicit_selector"),
                implicit_selector=m.get("implicit_selector"),
                param_count=m.get("param_count", 0),
                params=params,
                return_type=m.get("return_type", "Void"),
                access_level=m.get("access_level", "internal"),
                is_mutable=m.get("is_mutable", False),
                is_override=m.get("is_override", False),
                is_required=m.get("is_required", False),
                is_convenience=m.get("is_convenience", False),
                has_default_args=m.get("has_default_args", False),
                has_objc_attr=m.get("has_objc_attr", False),
                is_throws=m.get("is_throws", False),
                is_async=m.get("is_async", False),
                certainty=ExportCertainty(m["certainty"]),
                certainty_reason=m.get("certainty_reason", ""),
                file_rel=m.get("file_rel", ""),
                line=m.get("line", 0),
            )
        )
    return ExportedTypeRecord(
        swift_name=d["swift_name"],
        objc_name=d["objc_name"],
        kind=d["kind"],
        inherits=d.get("inherits", []),
        access_level=d.get("access_level", "internal"),
        has_objc_attr=d.get("has_objc_attr", False),
        has_objc_members=d.get("has_objc_members", False),
        file_rel=d.get("file_rel", ""),
        line=d.get("line", 0),
        members=members,
    )


# ---------------------------------------------------------------------------
# Target- & Platform-Scoped Interop Index
# ---------------------------------------------------------------------------

@dataclass
class ResolvedSwiftTypeView:
    swift_name: str
    objc_name: str
    kind: str
    inherits: List[str]
    file_rel: str
    line: int
    exported_inits: Dict[str, ExportedMemberRecord] = field(default_factory=dict)
    exported_class_methods: Dict[str, ExportedMemberRecord] = field(default_factory=dict)
    exported_instance_methods: Dict[str, ExportedMemberRecord] = field(default_factory=dict)
    exported_class_props: Dict[str, ExportedMemberRecord] = field(default_factory=dict)
    exported_instance_props: Dict[str, ExportedMemberRecord] = field(default_factory=dict)
    unexported_members: List[ExportedMemberRecord] = field(default_factory=list)
    inherits_external_framework_class: bool = False
    inherits_nsobject: bool = False
    has_designated_init: bool = False
    declares_zero_arg_init: bool = False


class SwiftObjCInteropIndex:
    """Target + Platform scoped cross-file Swift -> Objective-C interface index."""

    def __init__(self, target_name: str, platform: str) -> None:
        self.target_name = target_name
        self.platform = platform
        self.types_by_objc_name: Dict[str, ResolvedSwiftTypeView] = {}
        self.types_by_swift_name: Dict[str, ResolvedSwiftTypeView] = {}

    @classmethod
    def build(
        cls,
        target_name: str,
        platform: str,
        raw_types: Sequence[ExportedTypeRecord],
    ) -> "SwiftObjCInteropIndex":
        index = cls(target_name=target_name, platform=platform)

        # 1. Register primary class/protocol/enum declarations
        primary_by_swift: Dict[str, ExportedTypeRecord] = {}
        extensions: List[ExportedTypeRecord] = []
        for rec in raw_types:
            if rec.kind == "extension":
                extensions.append(rec)
                continue
            if rec.access_level in {"private", "fileprivate"}:
                continue
            # Only classes/protocols/enums with @objc/@objcMembers or NSObject/UIKit inheritance can appear in -Swift.h
            if rec.kind == "class":
                primary_by_swift[rec.swift_name] = rec
            elif rec.kind == "protocol" and rec.has_objc_attr:
                primary_by_swift[rec.swift_name] = rec

        # 2. Merge extensions onto their declaring type
        members_by_swift: Dict[str, List[ExportedMemberRecord]] = {
            k: list(v.members) for k, v in primary_by_swift.items()
        }
        for ext in extensions:
            if ext.swift_name in members_by_swift:
                members_by_swift[ext.swift_name].extend(ext.members)

        # 3. Determine inheritance chain (local Swift classes + external Apple framework base classes)
        def _resolve_ancestors(swift_name: str) -> Tuple[List[str], bool, bool]:
            ancestors: List[str] = []
            seen: Set[str] = {swift_name}
            cur = primary_by_swift.get(swift_name)
            inherits_ext = False
            inherits_nsobj = False
            queue = list(cur.inherits) if cur else []
            while queue:
                base = queue.pop(0)
                if base in seen:
                    continue
                seen.add(base)
                if base == "NSObject":
                    inherits_nsobj = True
                elif base in APPLE_FRAMEWORK_BASE_CLASSES or base.startswith(("UI", "NS", "CA", "AV", "MTK", "GC", "SK", "SCN", "TV")):
                    inherits_ext = True
                    inherits_nsobj = True
                elif base in primary_by_swift:
                    ancestors.append(base)
                    queue.extend(primary_by_swift[base].inherits)
            return ancestors, inherits_ext, inherits_nsobj

        for sname, rec in primary_by_swift.items():
            ancestors, inherits_ext, inherits_nsobj = _resolve_ancestors(sname)
            if rec.kind == "class" and not (rec.has_objc_attr or rec.has_objc_members or inherits_nsobj or inherits_ext):
                continue

            view = ResolvedSwiftTypeView(
                swift_name=rec.swift_name,
                objc_name=rec.objc_name,
                kind=rec.kind,
                inherits=list(rec.inherits),
                file_rel=rec.file_rel,
                line=rec.line,
                inherits_external_framework_class=inherits_ext,
                inherits_nsobject=inherits_nsobj,
            )

            # Collect own + inherited members (own overrides take precedence)
            ordered_sources = [sname] + ancestors
            for src_name in ordered_sources:
                is_own = src_name == sname
                for m in members_by_swift.get(src_name, []):
                    if m.certainty == ExportCertainty.CERTAIN_EXPORTED:
                        if m.kind == MemberKind.INITIALIZER:
                            view.exported_inits.setdefault(m.selector, m)
                            if is_own and not m.is_convenience and not m.is_required:
                                view.has_designated_init = True
                            if m.selector == "init":
                                view.declares_zero_arg_init = True
                        elif m.kind == MemberKind.CLASS_METHOD:
                            view.exported_class_methods.setdefault(m.selector, m)
                        elif m.kind == MemberKind.INSTANCE_METHOD:
                            view.exported_instance_methods.setdefault(m.selector, m)
                        elif m.kind == MemberKind.CLASS_PROPERTY:
                            view.exported_class_props.setdefault(m.swift_name, m)
                            view.exported_class_methods.setdefault(m.selector, m)
                            if m.setter_selector:
                                view.exported_class_methods.setdefault(m.setter_selector, m)
                        elif m.kind == MemberKind.INSTANCE_PROPERTY:
                            view.exported_instance_props.setdefault(m.swift_name, m)
                            view.exported_instance_methods.setdefault(m.selector, m)
                            if m.setter_selector:
                                view.exported_instance_methods.setdefault(m.setter_selector, m)
                    elif is_own:
                        view.unexported_members.append(m)

            index.types_by_objc_name[rec.objc_name] = view
            index.types_by_swift_name[rec.swift_name] = view

        return index


# ---------------------------------------------------------------------------
# Structured Objective-C Conditional & Message Expression Parser
# ---------------------------------------------------------------------------

def _filter_objc_for_platform(raw_text: str, platform: str) -> str:
    """Evaluates simple `#if TARGET_OS_TV` / `#if !TARGET_OS_TV` branches preserving exact line numbers."""
    is_tv = platform == "tvos"
    out_lines: List[str] = []
    # Stack items: (parent_active, this_branch_active, any_branch_taken, is_platform_if)
    stack: List[Tuple[bool, bool, bool, bool]] = []

    for line in raw_text.splitlines():
        s = line.strip()
        parent_active = all(item[1] for item in stack)

        m_if = re.match(r"^#\s*if\s+(.+)$", s)
        m_ifdef = re.match(r"^#\s*if(?:n)?def\b", s)
        m_elif = re.match(r"^#\s*elif\s+(.+)$", s)
        m_else = re.match(r"^#\s*else\b", s)
        m_endif = re.match(r"^#\s*endif\b", s)

        if m_if:
            expr = m_if.group(1).strip()
            if re.fullmatch(r"!?\s*\(?\s*TARGET_OS_TV\s*\)?", expr):
                neg = expr.startswith("!")
                cond = (not is_tv) if neg else is_tv
                active = parent_active and cond
                stack.append((parent_active, active, cond, True))
            else:
                stack.append((parent_active, parent_active, True, False))
            out_lines.append("")
            continue
        if m_ifdef:
            stack.append((parent_active, parent_active, True, False))
            out_lines.append("")
            continue
        if m_elif and stack:
            p_act, _, taken, is_plat = stack.pop()
            expr = m_elif.group(1).strip()
            if is_plat and re.fullmatch(r"!?\s*\(?\s*TARGET_OS_TV\s*\)?", expr):
                neg = expr.startswith("!")
                cond = (not is_tv) if neg else is_tv
                active = p_act and (not taken) and cond
                stack.append((p_act, active, taken or cond, True))
            else:
                stack.append((p_act, p_act and (not taken if is_plat else True), True, is_plat))
            out_lines.append("")
            continue
        if m_else and stack:
            p_act, _, taken, is_plat = stack.pop()
            active = p_act and (not taken) if is_plat else p_act
            stack.append((p_act, active, True, is_plat))
            out_lines.append("")
            continue
        if m_endif and stack:
            stack.pop()
            out_lines.append("")
            continue

        out_lines.append(line if parent_active else "")

    return "\n".join(out_lines)


@dataclass
class ObjCCallSite:
    kind: str  # "alloc_init", "class_msg", "instance_msg", "class_prop", "instance_prop_read", "instance_prop_write"
    type_name: str
    selector: str
    offset: int


def _parse_selector_from_msg_body(body: str) -> Optional[str]:
    """Extracts the Objective-C selector from a balanced message body (handles multi-line, nested [], ternary ?:)."""
    flat = body.strip()
    if not flat:
        return None
    if ":" not in flat:
        toks = flat.split()
        if len(toks) == 1 and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", toks[0]):
            return toks[0]
        return None

    parts: List[str] = []
    ternary_depth = 0
    idx = 0
    n = len(flat)
    while idx < n:
        ch = flat[idx]
        if ch == "?":
            if idx + 1 < n and flat[idx + 1] == ":":
                idx += 2
                continue
            ternary_depth += 1
            idx += 1
            continue
        if ch == ":":
            if idx + 1 < n and flat[idx + 1] == ":":
                idx += 2
                continue
            if ternary_depth > 0:
                ternary_depth -= 1
                idx += 1
                continue
            j = idx - 1
            while j >= 0 and flat[j].isspace():
                j -= 1
            end_id = j + 1
            while j >= 0 and (flat[j].isalnum() or flat[j] == "_"):
                j -= 1
            ident = flat[j + 1:end_id]
            if ident and (ident[0].isalpha() or ident[0] == "_"):
                parts.append(ident + ":")
            idx += 1
            continue
        idx += 1
    return "".join(parts) if parts else None


def _extract_balanced_bracket_body(text: str, start_after_receiver: int, max_len: int = 2400) -> Optional[Tuple[str, int]]:
    """Reads top-level tokens inside `[receiver ...]` until the matching `]`."""
    depth = 1
    paren_depth = 0
    brace_depth = 0
    cur: List[str] = []
    i = start_after_receiver
    limit = min(len(text), start_after_receiver + max_len)
    while i < limit:
        c = text[i]
        if c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
            if depth == 0:
                return "".join(cur), i
        elif depth == 1:
            if c == "(":
                paren_depth += 1
            elif c == ")":
                paren_depth = max(0, paren_depth - 1)
            elif c == "{":
                brace_depth += 1
            elif c == "}":
                brace_depth = max(0, brace_depth - 1)
            elif paren_depth == 0 and brace_depth == 0:
                cur.append(c)
        i += 1
    return None


def _find_matching_brace(text: str, open_pos: int) -> int:
    depth = 0
    for idx in range(open_pos, len(text)):
        ch = text[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return idx
    return len(text) - 1


def _build_objc_var_resolver(
    clean_objc: str,
    header_clean: str,
    known_swift_types: Set[str],
) -> Callable[[str, int], Optional[str]]:
    """Builds a method-scoped Objective-C variable-to-type resolver.

    Tracks:
      1. Class-level ivars / `@property` declarations from the paired `.h` and `@interface` / `@implementation` ivar blocks.
      2. Method-scoped parameter and local variable pointer declarations (`SomeType *varName`), including non-Swift
         types (e.g., `UIBarButtonItem *button`, `AbsoluteTouchHandler *handler`) so local variables shadow other
         methods or ivars accurately without cross-method leakage.
    """
    ptr_decl_re = re.compile(
        r"(?<![A-Za-z0-9_])([A-Z][A-Za-z0-9_]*)\s*(?:<[^>]+>\s*)?\*\s*"
        r"(?:__weak\s+|__strong\s+|__unsafe_unretained\s+|__autoreleasing\s+|_Nullable\s+|_Nonnull\s+|nullable\s+|nonnull\s+)*"
        r"([A-Za-z_][A-Za-z0-9_]*)\b"
    )
    prop_decl_re = re.compile(
        r"@property\s*(?:\([^)]*\))?\s*(?:IBOutlet\s+)?([A-Z][A-Za-z0-9_]*)\s*(?:<[^>]+>\s*)?\*\s*"
        r"(?:_Nullable\s+|_Nonnull\s+|nullable\s+|nonnull\s+)*([A-Za-z_][A-Za-z0-9_]*)\s*;"
    )
    ignored_names = {"self", "super", "nil", "NULL", "YES", "NO", "return", "else", "if", "for", "while", "in"}

    # 1. Class-level ivars & properties (from paired header + @interface/@implementation blocks in .m)
    class_vars: Dict[str, str] = {}

    def _collect_class_level(src: str) -> None:
        for pm in prop_decl_re.finditer(src):
            tname, vname = pm.group(1), pm.group(2)
            if vname not in ignored_names:
                class_vars[vname] = tname
                class_vars.setdefault("_" + vname, tname)
        for im in re.finditer(r"@(?:interface|implementation)\b[^{@;]*\{", src):
            b_end = _find_matching_brace(src, im.end() - 1)
            ivar_block = src[im.end():b_end]
            for vm in ptr_decl_re.finditer(ivar_block):
                tname, vname = vm.group(1), vm.group(2)
                if vname not in ignored_names:
                    class_vars[vname] = tname

    if header_clean:
        _collect_class_level(header_clean)
    _collect_class_level(clean_objc)

    # 2. Method scopes: each `[-+] (RetType)methodSig { body }`
    # Store sorted list of (scope_start, scope_end, [(decl_pos, vname, tname), ...])
    method_scopes: List[Tuple[int, int, List[Tuple[int, str, str]]]] = []
    method_hdr_re = re.compile(r"(?m)^[ \t]*[-+]\s*\([^)]+\)[^{;]*\{")
    for mm in method_hdr_re.finditer(clean_objc):
        sig_start = mm.start()
        body_open = mm.end() - 1
        body_end = _find_matching_brace(clean_objc, body_open)
        decls: List[Tuple[int, str, str]] = []
        # Parameters in method signature: `:(Type *)paramName`
        sig_text = clean_objc[sig_start:body_open]
        for pm in re.finditer(
            r":\s*\(\s*([A-Z][A-Za-z0-9_]*)\s*(?:<[^>]+>\s*)?\*[^)]*\)\s*([A-Za-z_][A-Za-z0-9_]*)\b",
            sig_text,
        ):
            tname, vname = pm.group(1), pm.group(2)
            if vname not in ignored_names:
                decls.append((sig_start, vname, tname))
        # Local declarations inside method body (skip casts `(Type *)expr` by checking preceding char != `(`)
        body_text = clean_objc[body_open:body_end + 1]
        for vm in ptr_decl_re.finditer(body_text):
            abs_pos = body_open + vm.start()
            # Ensure it's not a C-style cast like `(AbsoluteTouchHandler *)touchHandler`
            prev_non_ws = ""
            k = vm.start() - 1
            while k >= 0 and body_text[k].isspace():
                k -= 1
            if k >= 0:
                prev_non_ws = body_text[k]
            # Wait: `for (UIBarButtonItem *button in ...)` HAS `(` before `UIBarButtonItem`, whereas cast `(Foo *)bar` has `)` between `*` and `bar`!
            # Notice `ptr_decl_re` does NOT allow `)` between `*` and `vname`, so casts `(Foo *)bar` ALREADY do NOT match `ptr_decl_re`!
            # Only exclude pointer multiplication / non-decl contexts where preceding char is an identifier or `)` or `]`
            if prev_non_ws in {")", "]", "."}:
                continue
            tname, vname = vm.group(1), vm.group(2)
            if vname not in ignored_names:
                decls.append((abs_pos, vname, tname))
        method_scopes.append((sig_start, body_end, decls))

    def resolve(var_name: str, pos: int) -> Optional[str]:
        # Check enclosing method scope first (nearest declaration preceding `pos`)
        for s_start, s_end, decls in method_scopes:
            if s_start <= pos <= s_end:
                best_type: Optional[str] = None
                for d_pos, d_var, d_type in decls:
                    if d_var == var_name and d_pos <= pos:
                        best_type = d_type
                if best_type is not None:
                    return best_type if best_type in known_swift_types else None
                break
        # Fallback to class-level ivar/property
        ctype = class_vars.get(var_name)
        if ctype is not None:
            return ctype if ctype in known_swift_types else None
        return None

    return resolve


def _extract_objc_call_sites(
    clean_objc: str,
    known_swift_types: Set[str],
    header_clean: str = "",
) -> List[ObjCCallSite]:
    """Structurally extracts `[[Cls alloc] init...]`, `[Cls msg]`, `[typedVar msg]`, and dot-property accesses."""
    calls: List[ObjCCallSite] = []
    if not known_swift_types:
        return calls

    # Filter to types actually mentioned in this file or its paired header (fast path)
    combined_search = clean_objc + "\n" + header_clean
    mentioned_types = {t for t in known_swift_types if t in combined_search}
    if not mentioned_types:
        return calls

    resolve_var = _build_objc_var_resolver(clean_objc, header_clean, mentioned_types)

    # Collect candidate variable names that are EVER typed as a known Swift class anywhere in file/header
    candidate_vars: Set[str] = set()
    type_alt = "|".join(re.escape(t) for t in sorted(mentioned_types, key=len, reverse=True))
    for vm in re.finditer(
        rf"(?<![A-Za-z0-9_])(?:{type_alt})\s*(?:<[^>]+>\s*)?\*\s*"
        rf"(?:__weak\s+|__strong\s+|__unsafe_unretained\s+|_Nullable\s+|_Nonnull\s+|nullable\s+|nonnull\s+)*"
        rf"([A-Za-z_][A-Za-z0-9_]*)\b",
        combined_search,
    ):
        vname = vm.group(1)
        if vname not in {"self", "super", "nil", "NULL", "YES", "NO"}:
            candidate_vars.add(vname)
            candidate_vars.add("_" + vname)
    # Also handle method params `:(SwiftClass *)param`
    for pm in re.finditer(
        rf":\s*\(\s*(?:{type_alt})\s*(?:<[^>]+>\s*)?\*[^)]*\)\s*([A-Za-z_][A-Za-z0-9_]*)\b",
        clean_objc,
    ):
        vname = pm.group(1)
        if vname not in {"self", "super", "nil", "NULL", "YES", "NO"}:
            candidate_vars.add(vname)

    # 2. `[[SwiftClass alloc] init...]`
    alloc_re = re.compile(rf"\[\s*\[\s*({type_alt})\s+alloc\s*\]\s+")
    for m in alloc_re.finditer(clean_objc):
        tname = m.group(1)
        extracted = _extract_balanced_bracket_body(clean_objc, m.end())
        if extracted is None:
            continue
        sel = _parse_selector_from_msg_body(extracted[0])
        if sel:
            calls.append(ObjCCallSite(kind="alloc_init", type_name=tname, selector=sel, offset=m.start()))

    # 3. `[SwiftClass msg...]` (excluding `[SwiftClass alloc]` which is covered above)
    cls_msg_re = re.compile(rf"\[\s*({type_alt})\s+")
    for m in cls_msg_re.finditer(clean_objc):
        tname = m.group(1)
        extracted = _extract_balanced_bracket_body(clean_objc, m.end())
        if extracted is None:
            continue
        sel = _parse_selector_from_msg_body(extracted[0])
        if sel and sel != "alloc":
            calls.append(ObjCCallSite(kind="class_msg", type_name=tname, selector=sel, offset=m.start()))

    # 4. `[typedVar msg...]` (instance calls on method-scoped typed Swift receivers)
    if candidate_vars:
        var_alt = "|".join(re.escape(v) for v in sorted(candidate_vars, key=len, reverse=True))
        inst_msg_re = re.compile(rf"\[\s*(?:self->|self\.)?({var_alt})\s+")
        for m in inst_msg_re.finditer(clean_objc):
            vname = m.group(1)
            tname = resolve_var(vname, m.start())
            if tname is None:
                continue
            extracted = _extract_balanced_bracket_body(clean_objc, m.end())
            if extracted is None:
                continue
            sel = _parse_selector_from_msg_body(extracted[0])
            if sel:
                calls.append(ObjCCallSite(kind="instance_msg", type_name=tname, selector=sel, offset=m.start()))

    # 5. Class dot-property access: `SwiftClass.prop` (excluding `SwiftClass.class`)
    cls_prop_re = re.compile(rf"(?<![A-Za-z0-9_.])({type_alt})\.([A-Za-z_][A-Za-z0-9_]*)\b(?!\s*\()")
    for m in cls_prop_re.finditer(clean_objc):
        tname, prop = m.group(1), m.group(2)
        if prop in {"class", "self", "superclass"}:
            continue
        calls.append(ObjCCallSite(kind="class_prop", type_name=tname, selector=prop, offset=m.start()))

    # 6. Typed instance dot-property read/write: `typedVar.prop` / `typedVar.prop = ...`
    if candidate_vars:
        var_alt = "|".join(re.escape(v) for v in sorted(candidate_vars, key=len, reverse=True))
        inst_prop_re = re.compile(rf"(?<![A-Za-z0-9_.])(?:self->|self\.)?({var_alt})\.([A-Za-z_][A-Za-z0-9_]*)\b")
        for m in inst_prop_re.finditer(clean_objc):
            vname, prop = m.group(1), m.group(2)
            tname = resolve_var(vname, m.start())
            if tname is None:
                continue
            tail = clean_objc[m.end():m.end() + 8].lstrip()
            is_write = tail.startswith("=") and not tail.startswith("==")
            calls.append(
                ObjCCallSite(
                    kind="instance_prop_write" if is_write else "instance_prop_read",
                    type_name=tname,
                    selector=prop,
                    offset=m.start(),
                )
            )

    return calls


def _line_col_at(text: str, pos: int) -> Tuple[int, int]:
    line = text.count("\n", 0, pos) + 1
    last_nl = text.rfind("\n", 0, pos)
    col = pos - last_nl if last_nl != -1 else pos + 1
    return line, col


# ---------------------------------------------------------------------------
# Verification & Diagnostic Generation
# ---------------------------------------------------------------------------

def _diagnose_missing_selector(
    call: ObjCCallSite,
    view: ResolvedSwiftTypeView,
    file_rel: str,
    line: int,
    col: int,
    target_name: str,
    platform: str,
) -> Tuple[Optional[Diagnostic], bool]:
    """Validates a single Objective-C call against `ResolvedSwiftTypeView`.

    Returns `(diagnostic_or_none, is_unverifiable)`.
    """
    sel = call.selector

    if call.kind == "alloc_init":
        if sel in view.exported_inits:
            return None, False
        if sel == "init" and not view.has_designated_init and (view.inherits_nsobject or view.inherits_external_framework_class):
            return None, False

        # Check for preposition rule mismatch (e.g., `initWithInStreamMode:` vs `initInStreamMode:`)
        for exported_sel, rec in view.exported_inits.items():
            if sel.startswith("initWith") and exported_sel == "init" + sel[len("initWith"):]:
                first_arg = rec.params[0].api_name if rec.params else ""
                first_w = camel_case_first_word(first_arg)
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-preposition-selector-mismatch",
                        message=(
                            f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                            f"declares initializer '{sel}'. Swift '{rec.swift_name}' at {rec.file_rel}:{rec.line} "
                            f"exports '{exported_sel}' because first word '{first_w}' is a Swift preposition (omits 'With')."
                        ),
                        hint=f"Add explicit `@objc({sel})` on '{rec.swift_name}' or call '{exported_sel}' in Objective-C.",
                    ),
                    False,
                )
            # Check for default-parameter omission (e.g., `init` when `init(inStreamMode: Bool = false)` is declared)
            if rec.has_default_args and sel == "init":
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-default-arg-not-exported",
                        message=(
                            f"Objective-C calls '[[{view.objc_name} alloc] init]', but Swift '{rec.swift_name}' "
                            f"at {rec.file_rel}:{rec.line} has default arguments (Objective-C only receives full-arity '{exported_sel}')."
                        ),
                        hint=f"Call '{exported_sel}' or declare an explicit `@objc convenience init()`.",
                    ),
                    False,
                )

        # Check unexported initializers (private or non-ObjC-representable parameter types)
        for urec in view.unexported_members:
            if urec.kind == MemberKind.INITIALIZER and (
                urec.selector == sel
                or (sel.startswith("initWith") and urec.selector == "init" + sel[len("initWith"):])
            ):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-unexported-member",
                        message=(
                            f"Initializer '{sel}' on '{view.objc_name}' is not exported to Objective-C "
                            f"({urec.file_rel}:{urec.line}: {urec.certainty_reason})."
                        ),
                    ),
                    False,
                )

        # If class inherits from an external Apple framework class and does NOT hide inherited inits
        if view.inherits_external_framework_class and not view.has_designated_init and sel.startswith("init"):
            return None, True

        known = ", ".join(sorted(view.exported_inits.keys())) or "<none>"
        return (
            Diagnostic(
                file=file_rel,
                line=line,
                column=col,
                severity=Severity.ERROR,
                tool="swift-objc-interop",
                rule_id="objc-swift-unknown-initializer",
                message=(
                    f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                    f"declares initializer selector '{sel}'. Exported initializers: {known}."
                ),
            ),
            False,
        )

    if call.kind == "class_msg":
        if sel in view.exported_class_methods or sel in NSOBJECT_CLASS_SELECTORS:
            return None, False
        if sel == "new" and (not view.has_designated_init or view.declares_zero_arg_init):
            return None, False
        # Calling an instance method or initializer on the class object
        if sel in view.exported_instance_methods or sel in view.exported_inits:
            return (
                Diagnostic(
                    file=file_rel,
                    line=line,
                    column=col,
                    severity=Severity.ERROR,
                    tool="swift-objc-interop",
                    rule_id="objc-swift-instance-called-as-class",
                    message=(
                        f"Selector '{sel}' is an instance member/initializer on '{view.objc_name}', "
                        f"not a class (`static`/`class`) method."
                    ),
                ),
                False,
            )
        # Preposition mismatch on class method
        for exported_sel, rec in view.exported_class_methods.items():
            if "With" in sel and exported_sel == sel.replace("With", "", 1):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-preposition-selector-mismatch",
                        message=(
                            f"Class '{view.objc_name}' does not export '+{sel}'; Swift '{rec.swift_name}' "
                            f"at {rec.file_rel}:{rec.line} exports '+{exported_sel}' (preposition omits 'With')."
                        ),
                        hint=f"Add explicit `@objc({sel})` or call '+{exported_sel}'.",
                    ),
                    False,
                )
        # Unexported class method (e.g. private or non-ObjC param)
        for urec in view.unexported_members:
            if urec.kind in {MemberKind.CLASS_METHOD, MemberKind.CLASS_PROPERTY} and (
                urec.selector == sel or urec.setter_selector == sel
            ):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-unexported-member",
                        message=(
                            f"Class selector '+{sel}' on '{view.objc_name}' is not exported to Objective-C "
                            f"({urec.file_rel}:{urec.line}: {urec.certainty_reason})."
                        ),
                    ),
                    False,
                )
        if view.inherits_external_framework_class:
            return None, True
        return (
            Diagnostic(
                file=file_rel,
                line=line,
                column=col,
                severity=Severity.ERROR,
                tool="swift-objc-interop",
                rule_id="objc-swift-unknown-selector",
                message=(
                    f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                    f"declares class selector '+{sel}'."
                ),
            ),
            False,
        )

    if call.kind == "instance_msg":
        if sel in view.exported_instance_methods or sel in view.exported_inits or sel in NSOBJECT_INSTANCE_SELECTORS:
            return None, False
        # Calling a static/class method on an instance!
        if sel in view.exported_class_methods:
            return (
                Diagnostic(
                    file=file_rel,
                    line=line,
                    column=col,
                    severity=Severity.ERROR,
                    tool="swift-objc-interop",
                    rule_id="objc-swift-class-called-as-instance",
                    message=(
                        f"Selector '{sel}' is a class (`static`/`class`) method on '{view.objc_name}', "
                        f"not an instance method."
                    ),
                ),
                False,
            )
        # Assigning via `setProp:` on a read-only `let` property
        for prop_rec in view.exported_instance_props.values():
            if not prop_rec.is_mutable and sel == synthesize_property_setter(prop_rec.swift_name):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-readonly-property-setter",
                        message=(
                            f"Cannot call setter '-{sel}' on read-only Swift property '{view.objc_name}.{prop_rec.swift_name}' "
                            f"({prop_rec.file_rel}:{prop_rec.line})."
                        ),
                    ),
                    False,
                )
        # Preposition mismatch or parameter count mismatch against a declared instance method with same base name
        call_base = sel.split(":", 1)[0]
        for exported_sel, rec in view.exported_instance_methods.items():
            if "With" in sel and exported_sel == sel.replace("With", "", 1):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-preposition-selector-mismatch",
                        message=(
                            f"Instance of '{view.objc_name}' does not export '-{sel}'; Swift '{rec.swift_name}' "
                            f"at {rec.file_rel}:{rec.line} exports '-{exported_sel}'."
                        ),
                    ),
                    False,
                )
            exp_base = exported_sel.split(":", 1)[0]
            if call_base == exp_base and sel != exported_sel:
                # An `override func` on an external Apple SDK superclass inherits its Objective-C selector
                # from Apple's Clang headers (e.g., `UIResponder.touchesBegan(_:with:)` -> `touchesBegan:withEvent:`).
                if rec.is_override and rec.explicit_selector is None and view.inherits_external_framework_class:
                    continue
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-selector-mismatch",
                        message=(
                            f"Selector '-{sel}' on '{view.objc_name}' does not match exported Swift method '-{exported_sel}' "
                            f"({rec.file_rel}:{rec.line}; note Objective-C does not synthesize Swift default-argument overloads)."
                        ),
                    ),
                    False,
                )
        for urec in view.unexported_members:
            if urec.kind in {MemberKind.INSTANCE_METHOD, MemberKind.INSTANCE_PROPERTY} and (
                urec.selector == sel or urec.setter_selector == sel
            ):
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-unexported-member",
                        message=(
                            f"Instance selector '-{sel}' on '{view.objc_name}' is not exported to Objective-C "
                            f"({urec.file_rel}:{urec.line}: {urec.certainty_reason})."
                        ),
                    ),
                    False,
                )
        if view.inherits_external_framework_class:
            return None, True
        return (
            Diagnostic(
                file=file_rel,
                line=line,
                column=col,
                severity=Severity.ERROR,
                tool="swift-objc-interop",
                rule_id="objc-swift-unknown-selector",
                message=(
                    f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                    f"declares instance selector '-{sel}'."
                ),
            ),
            False,
        )

    if call.kind == "class_prop":
        if sel in view.exported_class_props or sel in view.exported_class_methods or sel in NSOBJECT_CLASS_SELECTORS:
            return None, False
        if view.inherits_external_framework_class:
            return None, True
        return (
            Diagnostic(
                file=file_rel,
                line=line,
                column=col,
                severity=Severity.ERROR,
                tool="swift-objc-interop",
                rule_id="objc-swift-unknown-property",
                message=(
                    f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                    f"declares class property/method '{sel}'."
                ),
            ),
            False,
        )

    if call.kind in {"instance_prop_read", "instance_prop_write"}:
        prop_rec = view.exported_instance_props.get(sel)
        if prop_rec is not None:
            if call.kind == "instance_prop_write" and not prop_rec.is_mutable:
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-readonly-property-setter",
                        message=(
                            f"Assignment to read-only Swift property '{view.objc_name}.{sel}' "
                            f"({prop_rec.file_rel}:{prop_rec.line})."
                        ),
                    ),
                    False,
                )
            return None, False
        if call.kind == "instance_prop_read" and (
            sel in view.exported_instance_methods or sel in NSOBJECT_INSTANCE_SELECTORS
        ):
            return None, False
        if call.kind == "instance_prop_write" and synthesize_property_setter(sel) in view.exported_instance_methods:
            return None, False
        for urec in view.unexported_members:
            if urec.kind == MemberKind.INSTANCE_PROPERTY and urec.swift_name == sel:
                return (
                    Diagnostic(
                        file=file_rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="swift-objc-interop",
                        rule_id="objc-swift-unexported-member",
                        message=(
                            f"Property '{view.objc_name}.{sel}' is not exported to Objective-C "
                            f"({urec.file_rel}:{urec.line}: {urec.certainty_reason})."
                        ),
                    ),
                    False,
                )
        if view.inherits_external_framework_class:
            return None, True
        return (
            Diagnostic(
                file=file_rel,
                line=line,
                column=col,
                severity=Severity.ERROR,
                tool="swift-objc-interop",
                rule_id="objc-swift-unknown-property",
                message=(
                    f"No visible @interface for '{view.objc_name}' (target '{target_name}/{platform}') "
                    f"declares property '{sel}'."
                ),
            ),
            False,
        )

    return None, True


def _target_platform_triple(target: XcodeTargetInfo) -> Tuple[str, str]:
    """Determines (platform_name, swift_target_triple) from target SDKROOT / deployment target."""
    cfg = target.configs[0] if target.configs else BuildConfigSettings(name="Default")
    sdk = cfg.get_str("SDKROOT", "").lower()
    if "appletv" in sdk or "tv" in target.name.lower():
        tv_ver = cfg.get_str("TVOS_DEPLOYMENT_TARGET", "16.0") or "16.0"
        return "tvos", f"arm64-apple-tvos{tv_ver}"
    ios_ver = cfg.get_str("IPHONEOS_DEPLOYMENT_TARGET", "14.0") or "14.0"
    return "ios", f"arm64-apple-ios{ios_ver}"


def _target_active_swift_defines(target: XcodeTargetInfo) -> Tuple[str, ...]:
    """Extracts Release (or first available) SWIFT_ACTIVE_COMPILATION_CONDITIONS for a target."""
    release_cfg = next((c for c in target.configs if c.name.lower() == "release"), None)
    cfg = release_cfg or (target.configs[0] if target.configs else BuildConfigSettings(name="Default"))
    raw_conds = cfg.get_list("SWIFT_ACTIVE_COMPILATION_CONDITIONS")
    defines: Set[str] = set()
    for item in raw_conds:
        for tok in item.split():
            t = tok.strip()
            if t and t != "$(inherited)":
                defines.add(t)
    return tuple(sorted(defines))


def _format_cmd(cmd: Sequence[str]) -> str:
    return " ".join(shlex.quote(part) for part in cmd)


def run_swift_objc_interop_check(
    repo_root: pathlib.Path,
    swiftc_info: ToolInfo,
    project_paths: Optional[Sequence[pathlib.Path]] = None,
    timeout_sec: int = 30,
) -> CheckResult:
    """Runs the structured, Swift-AST-backed, target- & platform-aware Swift <-> ObjC interop check."""
    t0 = time.perf_counter()
    host_info = host_description()
    swift_ver_str = swiftc_info.version or "unknown"

    if not swiftc_info.available or not swiftc_info.path:
        return CheckResult(
            name="swift-objc-interop",
            tool="swift-frontend AST",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="Official Swift toolchain unavailable; cannot extract compiler AST for Swift/ObjC interop.",
            required=True,
            notes=[
                f"Host: {host_info} | Swift: unavailable",
                swiftc_info.notes or "Install official Swift toolchain or configure Xcode / DEVELOPER_DIR.",
            ],
        )

    frontend = _resolve_swift_frontend(swiftc_info.path)
    cache_dir = repo_root / ".local-check-cache" / "swift-ast-index"

    if project_paths is None:
        candidates = [repo_root / "VoidLink.xcodeproj" / "project.pbxproj"]
        pbx_files = [p for p in candidates if p.is_file()]
        if not pbx_files:
            pbx_files = sorted(repo_root.glob("*.xcodeproj/project.pbxproj"))
    else:
        pbx_files = [p for p in project_paths if p.is_file()]

    if not pbx_files:
        return CheckResult(
            name="swift-objc-interop",
            tool=f"swift-frontend AST ({swift_ver_str})",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="No Xcode project.pbxproj found; skipped Swift/ObjC interop check.",
            required=True,
            notes=[f"Host: {host_info} | Swift: {swift_ver_str} | frontend: {frontend}"],
        )

    file_index = _build_file_index(
        [p for p in (repo_root / "VoidLink", repo_root / "VoidLinkPreview", repo_root / "VoidLinkTests") if p.is_dir()]
        or [repo_root]
    )

    all_targets: List[XcodeTargetInfo] = []
    for pbx in pbx_files:
        all_targets.extend(parse_xcode_targets(repo_root, pbx, file_index=file_index))

    # Extract Swift AST once per unique (swift_path, target_triple, platform, active_defines) in parallel
    parse_jobs: Set[Tuple[pathlib.Path, str, str, Tuple[str, ...]]] = set()
    target_meta: List[Tuple[XcodeTargetInfo, str, str, Tuple[str, ...], List[pathlib.Path], List[pathlib.Path]]] = []
    for target in all_targets:
        platform_name, triple = _target_platform_triple(target)
        defines = _target_active_swift_defines(target)
        swift_srcs: List[pathlib.Path] = []
        objc_srcs: List[pathlib.Path] = []
        for entry in target.source_files:
            if not entry.resolved_path or not entry.resolved_path.is_file():
                continue
            ext = entry.resolved_path.suffix.lower()
            if ext == ".swift":
                swift_srcs.append(entry.resolved_path)
                parse_jobs.add((entry.resolved_path, triple, platform_name, defines))
            elif ext in {".m", ".mm"}:
                objc_srcs.append(entry.resolved_path)
        target_meta.append((target, platform_name, triple, defines, swift_srcs, objc_srcs))

    extraction_by_job: Dict[Tuple[pathlib.Path, str, str, Tuple[str, ...]], SwiftASTExtractionResult] = {}
    if parse_jobs:
        job_list = sorted(parse_jobs, key=lambda x: (x[1], x[2], str(x[0]), x[3]))
        with ThreadPoolExecutor(max_workers=6) as pool:
            futs = [
                (
                    key,
                    pool.submit(
                        _dump_and_extract_swift_file,
                        repo_root,
                        key[0],
                        frontend,
                        key[1],
                        key[2],
                        key[3],
                        swift_ver_str,
                        cache_dir,
                        timeout_sec,
                    ),
                )
                for key in job_list
            ]
            for key, fut in futs:
                extraction_by_job[key] = fut.result()

    diags: List[Diagnostic] = []
    seen_diags: Set[Tuple[str, int, str, str]] = set()

    ast_attempted = len(extraction_by_job)
    ast_succeeded = sum(1 for r in extraction_by_job.values() if r.status == ASTExtractionStatus.OK)
    ast_failed_results = [r for r in extraction_by_job.values() if r.status != ASTExtractionStatus.OK]
    ast_parse_failed = sum(
        1
        for r in ast_failed_results
        if r.status in {ASTExtractionStatus.EMPTY_COMPILER_OUTPUT, ASTExtractionStatus.UNPARSEABLE_AST}
    )
    ast_extract_failed = len(ast_failed_results) - ast_parse_failed
    cache_hits = sum(1 for r in extraction_by_job.values() if r.cache_hit)
    cache_invalidations = sum(1 for r in extraction_by_job.values() if r.cache_invalidated)
    cache_misses = ast_attempted - cache_hits
    target_triples = sorted({key[1] for key in parse_jobs} | {m[2] for m in target_meta})
    sample_cmd = next((_format_cmd(r.command) for r in extraction_by_job.values() if r.command), "")

    # Record fail-closed diagnostics for every Swift AST extraction / parsing failure
    for fail in ast_failed_results:
        rule_id = f"swift-ast-{fail.status.value.replace('_', '-')}"
        cmd_str = _format_cmd(fail.command) if fail.command else frontend
        exit_part = f"exit={fail.exit_code}" if fail.exit_code is not None else "exit=N/A"
        stderr_part = f" | stderr: {fail.stderr_excerpt}" if fail.stderr_excerpt else ""
        stdout_part = f" | stdout: {fail.stdout_excerpt}" if (fail.stdout_excerpt and not fail.stderr_excerpt) else ""
        dk = (fail.file_rel, 0, rule_id, fail.target_triple)
        if dk not in seen_diags:
            seen_diags.add(dk)
            diags.append(
                Diagnostic(
                    file=fail.file_rel,
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="swift-objc-interop",
                    rule_id=rule_id,
                    message=(
                        f"{fail.error_message} "
                        f"[triple={fail.target_triple}, {exit_part}, cmd={cmd_str}{stderr_part}{stdout_part}]"
                    ),
                )
            )

    # Determine if toolchain itself is unavailable or unsupported before proceeding
    all_launch_missing = bool(ast_failed_results) and len(ast_failed_results) == ast_attempted and all(
        r.status in {ASTExtractionStatus.COMPILER_NOT_FOUND, ASTExtractionStatus.COMPILER_LAUNCH_FAILED}
        for r in ast_failed_results
    )
    has_unsupported_flag = any(r.status == ASTExtractionStatus.COMPILER_UNSUPPORTED_FLAG for r in ast_failed_results)

    # Build per-target interop index from successfully extracted Swift files (never silently treating failed files as empty)
    index_by_target: Dict[str, SwiftObjCInteropIndex] = {}
    all_repo_swift_types: Dict[str, Set[str]] = {}
    for target, platform_name, triple, defines, swift_srcs, _ in target_meta:
        raw_types: List[ExportedTypeRecord] = []
        for sp in swift_srcs:
            res = extraction_by_job.get((sp, triple, platform_name, defines))
            if res and res.status == ASTExtractionStatus.OK:
                raw_types.extend(res.records)
        idx = SwiftObjCInteropIndex.build(target.name, platform_name, raw_types)
        index_by_target[target.name] = idx
        for objc_name in idx.types_by_objc_name:
            all_repo_swift_types.setdefault(objc_name, set()).add(f"{target.name}/{platform_name}")

    verified_calls = 0
    unverifiable_external_calls = 0
    checked_objc_files: Set[pathlib.Path] = set()
    total_indexed_types = sum(len(idx.types_by_objc_name) for idx in index_by_target.values())

    # Only skip ObjC verification if zero Swift ASTs could be extracted due to total compiler failure
    if not (all_launch_missing or (has_unsupported_flag and ast_succeeded == 0)):
        for target, platform_name, _triple, _defines, _swift_srcs, objc_srcs in target_meta:
            if not objc_srcs:
                continue
            idx = index_by_target[target.name]
            rep_cfg = target.configs[0] if target.configs else BuildConfigSettings(name="Default")
            swift_hdr = _swift_interface_header_name(target, rep_cfg)
            all_known_names = set(idx.types_by_objc_name.keys()) | set(all_repo_swift_types.keys())

            for mf in objc_srcs:
                checked_objc_files.add(mf)
                rel = _rel(repo_root, mf)
                try:
                    raw = mf.read_text(encoding="utf-8", errors="replace")
                except OSError as exc:
                    dk = (rel, 0, "objc-file-read-failed", target.name)
                    if dk not in seen_diags:
                        seen_diags.add(dk)
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=0,
                                column=0,
                                severity=Severity.ERROR,
                                tool="swift-objc-interop",
                                rule_id="objc-file-read-failed",
                                message=f"Failed to read Objective-C file '{rel}': {type(exc).__name__}: {exc}",
                            )
                        )
                    continue

                plat_raw = _filter_objc_for_platform(raw, platform_name)
                clean = strip_c_like_comments_and_strings(plat_raw, keep_strings=False)

                header_clean = ""
                paired_h = mf.with_suffix(".h")
                if paired_h.is_file():
                    try:
                        h_raw = paired_h.read_text(encoding="utf-8", errors="replace")
                        header_clean = strip_c_like_comments_and_strings(
                            _filter_objc_for_platform(h_raw, platform_name),
                            keep_strings=False,
                        )
                    except OSError:
                        pass

                calls = _extract_objc_call_sites(clean, all_known_names, header_clean=header_clean)
                if not calls:
                    continue

                # Verify `#import "<Target>-Swift.h"` when referencing Swift types in this target
                uses_target_swift = any(c.type_name in idx.types_by_objc_name for c in calls)
                if uses_target_swift and swift_hdr and swift_hdr not in raw:
                    dk = (rel, 1, "objc-swift-missing-header", target.name)
                    if dk not in seen_diags:
                        seen_diags.add(dk)
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=1,
                                column=1,
                                severity=Severity.ERROR,
                                tool="swift-objc-interop",
                                rule_id="objc-swift-missing-header",
                                message=f"References Swift type(s) in target '{target.name}' without importing '{swift_hdr}'.",
                                hint=f'Add `#import "{swift_hdr}"` to {rel}.',
                            )
                        )

                for call in calls:
                    line, col = _line_col_at(clean, call.offset)
                    view = idx.types_by_objc_name.get(call.type_name)
                    if view is None:
                        other_where = sorted(all_repo_swift_types.get(call.type_name, set()))
                        if other_where:
                            dk = (rel, line, "objc-swift-symbol-not-in-target", f"{target.name}:{call.type_name}")
                            if dk not in seen_diags:
                                seen_diags.add(dk)
                                diags.append(
                                    Diagnostic(
                                        file=rel,
                                        line=line,
                                        column=col,
                                        severity=Severity.ERROR,
                                        tool="swift-objc-interop",
                                        rule_id="objc-swift-symbol-not-in-target",
                                        message=(
                                            f"Swift type '{call.type_name}' is NOT available in target '{target.name}' ({platform_name}); "
                                            f"it is only exported in: {', '.join(other_where)}."
                                        ),
                                        hint="Check Xcode Target Membership or guard the call with `#if !TARGET_OS_TV`.",
                                    )
                                )
                        continue

                    diag, is_unverifiable = _diagnose_missing_selector(
                        call=call,
                        view=view,
                        file_rel=rel,
                        line=line,
                        col=col,
                        target_name=target.name,
                        platform=platform_name,
                    )
                    if diag is not None:
                        dk = (diag.file, diag.line, diag.rule_id, call.selector)
                        if dk not in seen_diags:
                            seen_diags.add(dk)
                            diags.append(diag)
                    elif is_unverifiable:
                        unverifiable_external_calls += 1
                    else:
                        verified_calls += 1

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)

    if all_launch_missing:
        final_status = CheckStatus.UNAVAILABLE
    elif has_unsupported_flag:
        final_status = CheckStatus.UNSUPPORTED
    elif ast_failed_results or err_count > 0:
        final_status = CheckStatus.FAIL
    else:
        final_status = CheckStatus.PASS

    coverage_note = (
        f"AST extraction: {ast_succeeded}/{ast_attempted} succeeded "
        f"(extract_failed={ast_extract_failed}, parse_failed={ast_parse_failed}); "
        f"cache: hits={cache_hits}, misses={cache_misses}, invalidated={cache_invalidations}."
    )
    env_note = (
        f"Host: {host_info} | Swift: {swift_ver_str} | frontend: {frontend} | "
        f"triples: {', '.join(target_triples) or '<none>'}"
    )
    notes = [
        env_note,
        coverage_note,
        f"External Apple superclass inherited calls ({unverifiable_external_calls}) and dynamic id/performSelector calls are explicitly tracked as unverifiable without Apple SDK.",
    ]
    if final_status != CheckStatus.PASS and sample_cmd:
        notes.append(f"Command: {sample_cmd}")
        if ast_failed_results:
            first_fail = ast_failed_results[0]
            notes.append(
                f"First failure ({first_fail.status.value}, exit={first_fail.exit_code}): "
                f"{first_fail.stderr_excerpt or first_fail.error_message}"
            )

    summary_prefix = ""
    if ast_failed_results:
        summary_prefix = f"INCOMPLETE AST coverage ({ast_succeeded}/{ast_attempted} Swift job(s) succeeded, {len(ast_failed_results)} failed); "

    return CheckResult(
        name="swift-objc-interop",
        tool=f"swift-frontend AST ({swift_ver_str})",
        status=final_status,
        duration_sec=elapsed,
        summary=(
            f"{summary_prefix}"
            f"Indexed {total_indexed_types} target-scoped Swift @objc type(s) across {len(all_targets)} target(s); "
            f"verified {verified_calls} ObjC->Swift call(s) across {len(checked_objc_files)} ObjC file(s) "
            f"({err_count} error(s), {unverifiable_external_calls} external-superclass call(s) unverifiable without Apple SDK)."
        ),
        required=True,
        checked_files=len(checked_objc_files) + ast_attempted,
        diagnostics=diags,
        notes=notes,
    )
