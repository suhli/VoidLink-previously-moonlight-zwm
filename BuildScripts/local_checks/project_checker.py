"""Project-level cross-language, SwiftUI, Objective-C, bridging, and Xcode integrity checks."""

from __future__ import annotations

import json
import pathlib
import plistlib
import re
import time
import xml.etree.ElementTree as ET
from typing import Dict, List, Optional, Set, Tuple

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity


# ---------------------------------------------------------------------------
# Comment & string literal stripping helpers
# ---------------------------------------------------------------------------

def strip_c_like_comments_and_strings(text: str, keep_strings: bool = False) -> str:
    """Strips // and /* */ comments (preserving line count); optionally masks string contents."""
    out: List[str] = []
    i = 0
    n = len(text)
    in_block = False
    in_line = False
    in_str = False
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line:
            if ch == "\n":
                in_line = False
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue
        if in_block:
            if ch == "*" and nxt == "/":
                in_block = False
                out.append("  ")
                i += 2
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
            continue
        if in_str:
            if ch == "\\" and i + 1 < n:
                out.append(ch + nxt if keep_strings else (" \n" if nxt == "\n" else "  "))
                i += 2
                continue
            if ch == '"':
                in_str = False
                out.append('"')
            else:
                out.append(ch if (keep_strings or ch == "\n") else " ")
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line = True
            out.append("  ")
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block = True
            out.append("  ")
            i += 2
            continue
        if ch == '"':
            in_str = True
            out.append('"')
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _line_col_at(text: str, offset: int) -> Tuple[int, int]:
    line = text.count("\n", 0, offset) + 1
    last_nl = text.rfind("\n", 0, offset)
    col = offset - last_nl
    return line, col


def _extract_brace_block(text: str, open_brace_idx: int) -> Optional[int]:
    """Given index of '{', returns index of matching '}' on comment/string-stripped text."""
    depth = 0
    for i in range(open_brace_idx, len(text)):
        c = text[i]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i
    return None


def _rel(repo_root: pathlib.Path, path: pathlib.Path) -> str:
    try:
        return path.resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return path.as_posix()


# ---------------------------------------------------------------------------
# 1. Objective-C / C Enum, Macro & Native Bridge Function Consistency
# ---------------------------------------------------------------------------

def _parse_native_log_bridge_symbols(repo_root: pathlib.Path) -> Tuple[Set[str], Set[str]]:
    """Extracts VLLogLevelC enum constants and vl_log_* C function names from NativeLogBridge.h & Logger.h."""
    enum_consts: Set[str] = set()
    c_funcs: Set[str] = set()

    bridge_h = repo_root / "VoidLink" / "Diagnostics" / "Bridge" / "NativeLogBridge.h"
    if bridge_h.is_file():
        clean = strip_c_like_comments_and_strings(bridge_h.read_text(encoding="utf-8", errors="replace"))
        for m in re.finditer(r"\b(VL_LOG_[A-Z0-9_]+)\s*=", clean):
            enum_consts.add(m.group(1))
        for m in re.finditer(r"\b(vl_log_[a-z0-9_]+)\s*\(", clean):
            c_funcs.add(m.group(1))

    logger_h = repo_root / "VoidLink" / "Utility" / "Logger.h"
    if logger_h.is_file():
        clean = strip_c_like_comments_and_strings(logger_h.read_text(encoding="utf-8", errors="replace"))
        for m in re.finditer(r"\b(vl_[a-z0-9_]+)\s*\(", clean):
            c_funcs.add(m.group(1))

    return enum_consts, c_funcs


def check_objc_enums_and_macros(
    repo_root: pathlib.Path,
    objc_c_files: List[pathlib.Path],
) -> CheckResult:
    t0 = time.perf_counter()
    diags: List[Diagnostic] = []
    valid_vl_enums, valid_vl_funcs = _parse_native_log_bridge_symbols(repo_root)

    if not valid_vl_enums:
        return CheckResult(
            name="objc-symbols-and-macros",
            tool="project-analyzer",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="NativeLogBridge.h not found; skipped C/ObjC logging symbol verification.",
            required=True,
        )

    for path in objc_c_files:
        if not path.is_file():
            continue
        rel = _rel(repo_root, path)
        raw = path.read_text(encoding="utf-8", errors="replace")
        clean = strip_c_like_comments_and_strings(raw)

        # 1) Check all VL_LOG_* tokens against NativeLogBridge.h enum declarations
        for m in re.finditer(r"\b(VL_LOG_[A-Z0-9_]+)\b", clean):
            tok = m.group(1)
            if tok not in valid_vl_enums:
                line, col = _line_col_at(clean, m.start())
                diags.append(
                    Diagnostic(
                        file=rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="objc-undefined-vl-log-enum",
                        message=f"Undefined logging level constant '{tok}'.",
                        hint=f"Use one of: {', '.join(sorted(valid_vl_enums))}.",
                    )
                )

        # 2) Check all vl_log_* function invocations against NativeLogBridge.h declarations
        #    (skip NativeLogBridge.{h,m,mm} itself where internal static helpers may be defined)
        if not rel.endswith(("NativeLogBridge.h", "NativeLogBridge.m", "NativeLogBridge.mm")):
            for m in re.finditer(r"\b(vl_log_[a-z0-9_]+)\s*\(", clean):
                fn = m.group(1)
                if fn not in valid_vl_funcs:
                    line, col = _line_col_at(clean, m.start())
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="objc-undefined-vl-log-func",
                            message=f"Calls undeclared C bridge function '{fn}(...)'.",
                            hint="Check NativeLogBridge.h declarations.",
                        )
                    )

        # 3) Basic macro arity guard for VLLog / VLLogRateLimited / VLLogOnce
        if path.suffix.lower() in {".m", ".mm"}:
            for macro, min_args in (("VLLog", 4), ("VLLogOnce", 4), ("VLLogRateLimited", 6)):
                for m in re.finditer(rf"\b{macro}\s*\(", clean):
                    start_paren = m.end() - 1
                    # Count top-level commas inside macro invocation
                    depth = 0
                    commas = 0
                    end_idx = None
                    for idx in range(start_paren, min(len(clean), start_paren + 2000)):
                        c = clean[idx]
                        if c == "(":
                            depth += 1
                        elif c == ")":
                            depth -= 1
                            if depth == 0:
                                end_idx = idx
                                break
                        elif c == "," and depth == 1:
                            commas += 1
                    if end_idx is not None and (commas + 1) < min_args:
                        line, col = _line_col_at(clean, m.start())
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=line,
                                column=col,
                                severity=Severity.ERROR,
                                tool="project-analyzer",
                                rule_id="objc-vllog-arity",
                                message=f"Macro '{macro}(...)' passed {commas + 1} argument(s), expected at least {min_args}.",
                            )
                        )

        # 4) Verify quoted subpath `#import "dir/file.h"` / `#include "dir/file.h"` in first-party headers
        #    resolves relative to that header's directory (Xcode hmaps index basenames, not arbitrary subpaths).
        if path.suffix.lower() in {".h", ".hpp"} and not rel.endswith("VoidLink-Bridging-Header.h"):
            for m in re.finditer(r'(?m)^[ \t]*#\s*(?:import|include)\s+"([^"/]+/[^"]+)"', raw):
                inc_rel = m.group(1)
                if inc_rel.startswith(("openssl/", "OpenSSL/", "libav", "SDL", "opus/", "moonlight_haptics/")):
                    continue
                if not (path.parent / inc_rel).is_file():
                    line, col = _line_col_at(raw, m.start())
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="objc-header-subpath-not-found",
                            message=f"Header subpath '#import \"{inc_rel}\"' does not exist relative to {path.parent.relative_to(repo_root).as_posix()}/.",
                            hint="Use a valid relative path (e.g. '../...') or basename indexed by Xcode header maps.",
                        )
                    )

        # 5) Verify C-style functions declared inside `#ifdef __OBJC__` of C/ObjC++ bridge headers
        #    (headers that declare `extern "C"` and have a companion `.mm` implementation) are also `extern "C"`
        #    so Objective-C++ does not C++-mangle symbols referenced by pure `.m` callers.
        if path.suffix.lower() == ".h" and 'extern "C"' in raw and path.with_suffix(".mm").is_file():
            objc_m = re.search(r"(?m)^[ \t]*#\s*ifdef\s+__OBJC__\b(.*)", raw, re.S)
            if objc_m:
                objc_block = objc_m.group(1)
                objc_funcs = re.findall(
                    r"(?m)^[ \t]*(?:void|int32_t|int64_t|uint64_t|bool|BOOL|NSString\s*\*)\s+([a-z][A-Za-z0-9_]+)\s*\(",
                    objc_block,
                )
                if objc_funcs and 'extern "C"' not in objc_block:
                    line, col = _line_col_at(raw, objc_m.start())
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="objc-extern-c-for-mm",
                            message=(
                                f"C-style function(s) {', '.join(objc_funcs[:3])} inside #ifdef __OBJC__ "
                                f"lack extern \"C\" linkage despite Objective-C++ companion {path.with_suffix('.mm').name}."
                            ),
                            hint='Wrap the #ifdef __OBJC__ function declarations in `#ifdef __cplusplus extern "C" { #endif ... #ifdef __cplusplus } #endif`.',
                        )
                    )

        # 6) Objective-C++ (.mm) files must NOT `#import "VoidLink-Swift.h"` when C++ modules
        #    are disabled, because bridged Objective-C headers (e.g. VideoDecoderRenderer.h,
        #    HapticContext.h, VoidController.h) use `@import` which fails under Objective-C++.
        if path.suffix.lower() == ".mm":
            m_swift = re.search(r'(?m)^[ \t]*#\s*(?:import|include)\s+"VoidLink-Swift\.h"', raw)
            if m_swift:
                line, col = _line_col_at(raw, m_swift.start())
                diags.append(
                    Diagnostic(
                        file=rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="objcpp-imports-swift-header",
                        message="Objective-C++ (.mm) file imports 'VoidLink-Swift.h', which transitively pulls '@import' directives and fails when C++ modules (-fcxx-modules) are disabled.",
                        hint="Convert the Swift-bridging implementation to pure Objective-C (.m) or isolate C++ code in a separate .mm file that does not import VoidLink-Swift.h.",
                    )
                )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    return CheckResult(
        name="objc-symbols-and-macros",
        tool="project-analyzer",
        status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=f"Checked {len(objc_c_files)} C/C++/ObjC file(s) against NativeLogBridge.h & Logger.h ({err_count} error(s)).",
        required=True,
        checked_files=len(objc_c_files),
        diagnostics=diags,
    )


# ---------------------------------------------------------------------------
# 2. Swift <-> Objective-C Bridging & Cross-Language Selector Consistency
# ---------------------------------------------------------------------------

def _build_header_index(repo_root: pathlib.Path) -> Dict[str, List[pathlib.Path]]:
    idx: Dict[str, List[pathlib.Path]] = {}
    for base in (
        repo_root / "VoidLink",
        repo_root / "moonlight-common",
        repo_root / "third_party",
        repo_root / "libs",
    ):
        if not base.is_dir():
            continue
        for h in base.rglob("*.h"):
            idx.setdefault(h.name, []).append(h)
    return idx


def _parse_swift_objc_class_selectors(swift_text: str, class_name: str) -> Set[str]:
    """Extracts exported ObjC selectors for a Swift @objcMembers class (static & instance methods + inits)."""
    selectors: Set[str] = set()
    clean = strip_c_like_comments_and_strings(swift_text, keep_strings=True)
    cls_m = re.search(rf"\bclass\s+{re.escape(class_name)}\b[^{{]*\{{", clean)
    if not cls_m:
        return selectors
    end_idx = _extract_brace_block(clean, cls_m.end() - 1)
    if end_idx is None:
        return selectors
    body = clean[cls_m.end():end_idx]

    # Parse `func` declarations and `init` declarations at class body level
    decl_re = re.compile(
        r"(?:@objc\s*\(\s*([^)]+)\s*\)\s*)?"
        r"(?:(?:@discardableResult|@objc|public|internal|open|private|fileprivate|final|override|static|class|convenience|required)\s+)*"
        r"(func\s+([A-Za-z_][A-Za-z0-9_]*)|init\??)\s*\(([^)]*)\)",
        re.S,
    )
    for m in decl_re.finditer(body):
        full_prefix = m.group(0)
        if re.search(r"\bprivate\b", full_prefix):
            continue
        explicit_objc = m.group(1)
        if explicit_objc:
            selectors.add(explicit_objc.strip())
            continue

        is_init = m.group(2).startswith("init")
        func_name = m.group(3) or "init"
        params_raw = m.group(4).strip()

        if not params_raw:
            selectors.add(func_name)
            continue

        # Split parameter list at top-level commas
        params: List[str] = []
        depth = 0
        cur: List[str] = []
        for ch in params_raw:
            if ch in "([<":
                depth += 1
            elif ch in ")]>":
                depth = max(0, depth - 1)
            if ch == "," and depth == 0:
                params.append("".join(cur).strip())
                cur = []
            else:
                cur.append(ch)
        if cur:
            params.append("".join(cur).strip())

        labels: List[str] = []
        for p in params:
            if ":" not in p:
                continue
            lhs = p.split(":", 1)[0].strip()
            parts = lhs.split()
            if not parts:
                continue
            ext_label = parts[0]
            labels.append(ext_label)

        if not labels:
            selectors.add(func_name)
            continue

        # Swift-to-ObjC selector synthesis rule
        first = labels[0]
        rest = "".join(f"{lbl}:" for lbl in labels[1:])
        if is_init:
            if first == "_":
                selectors.add("init:" + rest)
            else:
                cap = first[0].upper() + first[1:]
                selectors.add(f"initWith{cap}:" + rest)
        else:
            if first == "_":
                selectors.add(f"{func_name}:" + rest)
            else:
                cap = first[0].upper() + first[1:]
                selectors.add(f"{func_name}With{cap}:" + rest)
    return selectors


def _extract_objc_message_selectors(clean_objc: str, receiver: str) -> List[Tuple[str, int]]:
    """Extracts selector names sent to `[Receiver ...]` along with character offsets."""
    results: List[Tuple[str, int]] = []
    pattern = re.compile(rf"\[\s*{re.escape(receiver)}\s+")
    for m in pattern.finditer(clean_objc):
        start = m.end()
        # Scan balanced brackets until matching ']'
        depth = 1
        paren_depth = 0
        brace_depth = 0
        tokens: List[str] = []
        cur: List[str] = []
        end_idx = None
        i = start
        limit = min(len(clean_objc), start + 1200)
        while i < limit:
            c = clean_objc[i]
            if c == "[":
                depth += 1
            elif c == "]":
                depth -= 1
                if depth == 0:
                    end_idx = i
                    break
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
        if end_idx is None:
            continue
        flat = "".join(cur).strip()
        if not flat:
            continue
        if ":" not in flat:
            sel = flat.split()[0]
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", sel):
                results.append((sel, m.start()))
        else:
            # Extract top-level ObjC keyword parts while ignoring C ternary `? a : b` colons.
            parts: List[str] = []
            ternary_depth = 0
            idx = 0
            n = len(flat)
            while idx < n:
                ch = flat[idx]
                if ch == "?":
                    if idx + 1 < n and flat[idx + 1] == ":":
                        # GNU Elvis operator `?:` does not introduce a separate ternary colon
                        idx += 2
                        continue
                    ternary_depth += 1
                    idx += 1
                    continue
                if ch == ":":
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
            if parts:
                results.append(("".join(parts), m.start()))
    return results


def check_swift_objc_bridge(
    repo_root: pathlib.Path,
    swift_files: List[pathlib.Path],
    objc_c_files: List[pathlib.Path],
) -> CheckResult:
    t0 = time.perf_counter()
    diags: List[Diagnostic] = []

    bridging_header = repo_root / "VoidLink" / "VoidLink-Bridging-Header.h"
    header_index = _build_header_index(repo_root)
    bridged_enum_names: Set[str] = set()

    # Discover Core Data entities whose `+CoreDataClass.h` / `+CoreDataProperties.h` headers are generated by momc
    coredata_generated_headers: Set[str] = set()
    for cd_contents in (repo_root / "VoidLink").rglob("*.xcdatamodel/contents"):
        try:
            cd_txt = cd_contents.read_text(encoding="utf-8", errors="replace")
            for em in re.finditer(r'<entity\b[^>]*\brepresentedClassName="([^"]+)"', cd_txt):
                cls = em.group(1).lstrip(".")
                coredata_generated_headers.add(f"{cls}+CoreDataClass.h")
                coredata_generated_headers.add(f"{cls}+CoreDataProperties.h")
            for em in re.finditer(r'<entity\b[^>]*\bname="([^"]+)"', cd_txt):
                cls = em.group(1)
                coredata_generated_headers.add(f"{cls}+CoreDataClass.h")
                coredata_generated_headers.add(f"{cls}+CoreDataProperties.h")
        except Exception:
            pass

    # 1) Verify every #import / #include in VoidLink-Bridging-Header.h resolves to a real header
    if bridging_header.is_file():
        bh_raw = bridging_header.read_text(encoding="utf-8", errors="replace")
        bh_clean = strip_c_like_comments_and_strings(bh_raw, keep_strings=True)
        for m in re.finditer(r'^\s*#(?:import|include)\s+"([^"]+)"', bh_clean, re.M):
            inc = m.group(1)
            inc_name = pathlib.Path(inc).name
            if inc_name in coredata_generated_headers:
                continue
            rel_cand = bridging_header.parent / inc
            resolved: Optional[pathlib.Path] = None
            if rel_cand.is_file():
                resolved = rel_cand
            else:
                hits = header_index.get(inc_name, [])
                if hits:
                    resolved = hits[0]
            if resolved is None:
                line, col = _line_col_at(bh_clean, m.start())
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, bridging_header),
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="bridging-header-missing-file",
                        message=f"Bridging header imports missing local header '{inc}'.",
                    )
                )
            else:
                # Extract top-level C/ObjC enum names that can collide with SwiftUI property wrappers
                hdr_clean = strip_c_like_comments_and_strings(resolved.read_text(encoding="utf-8", errors="replace"))
                for em in re.finditer(r"typedef\s+enum\b[^{]*\{[^}]*\}\s*([A-Za-z_][A-Za-z0-9_]*)\s*;", hdr_clean):
                    bridged_enum_names.add(em.group(1))
                for em in re.finditer(r"typedef\s+NS_(?:CLOSED_)?ENUM\s*\([^,]+,\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)", hdr_clean):
                    bridged_enum_names.add(em.group(1))
    else:
        diags.append(
            Diagnostic(
                file="VoidLink/VoidLink-Bridging-Header.h",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="bridging-header-missing",
                message="Missing VoidLink/VoidLink-Bridging-Header.h.",
            )
        )

    # 2) Verify Swift files don't collide with bridged C/ObjC enum names on SwiftUI property wrappers (e.g. State)
    if "State" in bridged_enum_names:
        for sf in swift_files:
            if not sf.is_file():
                continue
            rel = _rel(repo_root, sf)
            if rel.startswith("VoidLinkTests/"):
                continue
            clean = strip_c_like_comments_and_strings(sf.read_text(encoding="utf-8", errors="replace"))
            for m in re.finditer(r"(?<![A-Za-z0-9_.])@State\b", clean):
                line, col = _line_col_at(clean, m.start())
                diags.append(
                    Diagnostic(
                        file=rel,
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="swift-objc-state-collision",
                        message="Unqualified '@State' collides with Objective-C enum 'State' imported via VoidLink-Bridging-Header.h.",
                        hint="Use '@SwiftUI.State' instead.",
                    )
                )

    # 3) Verify C bridge calls from Swift exist in NativeLogBridge.h
    _, valid_vl_funcs = _parse_native_log_bridge_symbols(repo_root)
    for sf in swift_files:
        if not sf.is_file():
            continue
        clean = strip_c_like_comments_and_strings(sf.read_text(encoding="utf-8", errors="replace"))
        for m in re.finditer(r"\b(vl_log_[a-z0-9_]+)\s*\(", clean):
            fn = m.group(1)
            if fn not in valid_vl_funcs:
                line, col = _line_col_at(clean, m.start())
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, sf),
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="swift-undeclared-c-bridge",
                        message=f"Swift calls undeclared C bridge function '{fn}'.",
                        hint="Declare it in VoidLink/Diagnostics/Bridge/NativeLogBridge.h.",
                    )
                )

    # 4) Verify ObjC -> Swift bridge selectors & VoidLink-Swift.h imports for Diagnostics bridge classes
    bridge_swift = repo_root / "VoidLink" / "Diagnostics" / "Bridge" / "DiagnosticsObjCBridge.swift"
    diag_vc_swift = repo_root / "VoidLink" / "Diagnostics" / "UI" / "DiagnosticsViewController.swift"
    exported_bridge_selectors: Set[str] = set()
    if bridge_swift.is_file():
        exported_bridge_selectors = _parse_swift_objc_class_selectors(
            bridge_swift.read_text(encoding="utf-8", errors="replace"),
            "VLDiagnosticsBridge",
        )
    exported_vc_selectors: Set[str] = set()
    if diag_vc_swift.is_file():
        exported_vc_selectors = _parse_swift_objc_class_selectors(
            diag_vc_swift.read_text(encoding="utf-8", errors="replace"),
            "DiagnosticsViewController",
        )

    for mf in objc_c_files:
        if not mf.is_file() or mf.suffix.lower() not in {".m", ".mm"}:
            continue
        rel = _rel(repo_root, mf)
        raw = mf.read_text(encoding="utf-8", errors="replace")
        clean = strip_c_like_comments_and_strings(raw)
        uses_diag_swift = bool(re.search(r"\b(VLDiagnosticsBridge|DiagnosticsViewController)\b", clean))
        if uses_diag_swift and "VoidLink-Swift.h" not in raw:
            diags.append(
                Diagnostic(
                    file=rel,
                    line=1,
                    column=1,
                    severity=Severity.ERROR,
                    tool="project-analyzer",
                    rule_id="objc-missing-swift-header",
                    message="References Swift @objc diagnostics class without '#import \"VoidLink-Swift.h\"'.",
                    hint='Add `#import "VoidLink-Swift.h"` to this file.',
                )
            )
        if exported_bridge_selectors and "VLDiagnosticsBridge" in clean:
            for sel, pos in _extract_objc_message_selectors(clean, "VLDiagnosticsBridge"):
                if sel not in exported_bridge_selectors:
                    line, col = _line_col_at(clean, pos)
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="objc-unknown-swift-selector",
                            message=f"Unknown selector '[{ 'VLDiagnosticsBridge' } {sel}]'; not exported by DiagnosticsObjCBridge.swift.",
                            hint=f"Available selectors: {', '.join(sorted(exported_bridge_selectors)[:8])}...",
                        )
                    )
        if exported_vc_selectors and "DiagnosticsViewController" in clean:
            for m in re.finditer(r"\[\s*\[\s*DiagnosticsViewController\s+alloc\s*\]\s+([A-Za-z_][A-Za-z0-9_]*:?)", clean):
                sel_token = m.group(1)
                if sel_token not in exported_vc_selectors and sel_token != "init":
                    line, col = _line_col_at(clean, m.start())
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="objc-unknown-swift-init",
                            message=f"Unknown initializer '{sel_token}' on DiagnosticsViewController.",
                        )
                    )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    return CheckResult(
        name="swift-objc-bridge",
        tool="project-analyzer",
        status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Verified bridging header, {len(bridged_enum_names)} bridged enum(s), and Swift<->ObjC selectors "
            f"({err_count} error(s))."
        ),
        required=True,
        checked_files=len(swift_files) + len(objc_c_files),
        diagnostics=diags,
    )


# ---------------------------------------------------------------------------
# 3. SwiftUI Initializer Access, Framework Imports & API Availability
# ---------------------------------------------------------------------------

def _deployment_target_ios(repo_root: pathlib.Path) -> Tuple[int, int]:
    pbx = repo_root / "VoidLink.xcodeproj" / "project.pbxproj"
    if not pbx.is_file():
        return (14, 0)
    txt = pbx.read_text(encoding="utf-8", errors="replace")
    # VoidLink main app target uses 14.0 (ignore older extension targets if any)
    targets = [tuple(int(x) for x in m.group(1).split(".")[:2]) for m in re.finditer(r"IPHONEOS_DEPLOYMENT_TARGET\s*=\s*(\d+\.\d+)\s*;", txt)]
    if (14, 0) in targets:
        return (14, 0)
    return min(targets) if targets else (14, 0)


FRAMEWORK_REQUIRED_SYMBOLS: Dict[str, List[str]] = {
    "Security": [
        "SecRandomCopyBytes", "kSecRandomDefault", "errSecSuccess",
        "SecItemAdd", "SecItemCopyMatching", "SecItemDelete", "SecItemUpdate",
    ],
    "CommonCrypto": [
        "CCHmac", "CCHmacAlgorithm", "kCCHmacAlgSHA256",
        "CC_SHA256", "CC_SHA256_DIGEST_LENGTH", "CCCrypt",
    ],
}


def check_swiftui_and_imports(
    repo_root: pathlib.Path,
    swift_files: List[pathlib.Path],
    all_swift_files: Optional[List[pathlib.Path]] = None,
) -> CheckResult:
    t0 = time.perf_counter()
    diags: List[Diagnostic] = []
    corpus = all_swift_files if all_swift_files is not None else swift_files

    # Pre-read comment/string-stripped text for cross-file SwiftUI init analysis
    stripped_map: Dict[pathlib.Path, str] = {}
    for sf in corpus:
        if sf.is_file():
            stripped_map[sf] = strip_c_like_comments_and_strings(sf.read_text(encoding="utf-8", errors="replace"))

    # A) Detect non-private SwiftUI View structs that have private stored properties and NO explicit init
    #    and are instantiated from ANOTHER file -> guaranteed Swift 'inaccessible due to private protection level' error!
    private_init_views: Dict[str, Tuple[pathlib.Path, int]] = {}
    for sf in corpus:
        clean = stripped_map.get(sf)
        if not clean:
            continue
        rel = _rel(repo_root, sf)
        if rel.startswith("VoidLinkTests/"):
            continue
        # Find non-private SwiftUI `struct Foo: View { ... }`
        for m in re.finditer(
            r"(?m)^[ \t]*(?:(private|fileprivate|internal|public|open)\s+)?struct\s+([A-Za-z_][A-Za-z0-9_]*)(?:<[^>]+>)?\s*:[^{]*\bView\b[^{]*\{",
            clean,
        ):
            vis = m.group(1) or "internal"
            name = m.group(2)
            if vis in {"private", "fileprivate"}:
                continue
            end_idx = _extract_brace_block(clean, m.end() - 1)
            if end_idx is None:
                continue
            body = clean[m.end():end_idx]

            # Inspect only top-level declarations inside struct body (depth == 0)
            top_lines: List[str] = []
            depth = 0
            for raw_line in body.splitlines():
                if depth == 0:
                    top_lines.append(raw_line)
                depth += raw_line.count("{") - raw_line.count("}")
            top_body = "\n".join(top_lines)

            has_explicit_init = bool(re.search(r"\binit\s*[?(]", top_body))
            if not has_explicit_init:
                # Also check same-file `extension Name { ... init( ... }`
                for ext_m in re.finditer(rf"(?m)^[ \t]*extension\s+{re.escape(name)}\b[^{{]*\{{", clean):
                    ext_end = _extract_brace_block(clean, ext_m.end() - 1)
                    if ext_end is not None and re.search(r"\binit\s*[?(]", clean[ext_m.end():ext_end]):
                        has_explicit_init = True
                        break
            if has_explicit_init:
                continue

            # Swift memberwise init visibility rule:
            # - ANY stored `private var` (including `@SwiftUI.State private var`, `@Environment(...) private var`,
            #   `@StateObject private var`, etc.) makes the synthesized memberwise init `private`.
            # - A `private let` WITHOUT a default value (`=`) also makes it `private`.
            # - A `private let` WITH a default value (`private let foo = ...`) is EXCLUDED from the memberwise init!
            has_private_stored = False
            for tl in top_lines:
                s = tl.strip()
                if not s or re.search(r"\bstatic\b", s):
                    continue
                if re.search(r"\bprivate\s+var\s+[A-Za-z_][A-Za-z0-9_]*", s):
                    if "{" in s and "=" not in s.split("{", 1)[0]:
                        continue
                    has_private_stored = True
                    break
                if re.search(r"\bprivate\s+let\s+[A-Za-z_][A-Za-z0-9_]*", s):
                    if "=" not in s:
                        has_private_stored = True
                        break
            if has_private_stored:
                line, _ = _line_col_at(clean, m.start())
                private_init_views[name] = (sf, line)

    # Check if any file OTHER than the declaring file instantiates `ViewName(`
    target_set = set(swift_files)
    for view_name, (decl_path, decl_line) in private_init_views.items():
        call_re = re.compile(rf"(?<![A-Za-z0-9_.]){re.escape(view_name)}\s*\(")
        for sf, clean in stripped_map.items():
            if sf == decl_path:
                continue
            if sf not in target_set and decl_path not in target_set:
                continue
            for cm in call_re.finditer(clean):
                line, col = _line_col_at(clean, cm.start())
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, sf),
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="swiftui-private-memberwise-init",
                        message=(
                            f"'{view_name}' initializer is inaccessible due to 'private' protection level "
                            f"(declared at {_rel(repo_root, decl_path)}:{decl_line} with private stored property and no explicit init)."
                        ),
                        hint=f"Add an explicit `init(...)` to '{view_name}'.",
                    )
                )

    # B) Missing framework imports (deterministic fallback alongside ast-grep)
    for sf in swift_files:
        clean = stripped_map.get(sf)
        if not clean:
            continue
        rel = _rel(repo_root, sf)
        imports = set(re.findall(r"^\s*import\s+([A-Za-z0-9_.]+)", clean, re.M))
        for fw, symbols in FRAMEWORK_REQUIRED_SYMBOLS.items():
            if fw in imports:
                continue
            for sym in symbols:
                m = re.search(rf"\b{re.escape(sym)}\b", clean)
                if m:
                    line, col = _line_col_at(clean, m.start())
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="swift-missing-framework-import",
                            message=f"Uses '{sym}' without 'import {fw}' in {rel}.",
                            hint=f"Add `import {fw}` at the top of the file.",
                        )
                    )
                    break

        # Also check UIKit / CoreGraphics explicit imports in VoidLinkTests/*.swift
        # (VoidLink app target inherits UIKit/CoreGraphics via VoidLink-Bridging-Header.h,
        # whereas VoidLinkTests has no bridging header and XCTest only guarantees Foundation).
        if rel.startswith("VoidLinkTests/"):
            if not (imports & {"UIKit", "SwiftUI"}):
                for sym in ("UIEdgeInsets", "UIViewController", "UIView", "UIColor", "UIImage"):
                    m = re.search(rf"(?<![A-Za-z0-9_.]){sym}\b", clean)
                    if m:
                        line, col = _line_col_at(clean, m.start())
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=line,
                                column=col,
                                severity=Severity.ERROR,
                                tool="project-analyzer",
                                rule_id="swift-missing-framework-import",
                                message=f"Uses '{sym}' without 'import UIKit' in {rel}.",
                                hint="Add `import UIKit` at the top of the file.",
                            )
                        )
                        break
            if not (imports & {"CoreGraphics", "UIKit", "SwiftUI", "QuartzCore", "AVFoundation", "SpriteKit"}):
                for sym in ("CGRect", "CGPoint", "CGSize", "CGFloat", "CGAffineTransform"):
                    m = re.search(rf"(?<![A-Za-z0-9_.]){sym}\b", clean)
                    if m:
                        line, col = _line_col_at(clean, m.start())
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=line,
                                column=col,
                                severity=Severity.ERROR,
                                tool="project-analyzer",
                                rule_id="swift-missing-framework-import",
                                message=f"Uses '{sym}' without 'import CoreGraphics' (or UIKit/SwiftUI) in {rel}.",
                                hint="Add `import CoreGraphics` (or `import UIKit`) at the top of the file.",
                            )
                        )
                        break

    # B2) Non-escaping closure parameter captured by an escaping closure
    #     (e.g., passing a closure capturing a non-escaping parameter to an Optional `((...) -> ...)?`
    #     or `@escaping` closure parameter of a helper function, or to `DispatchQueue.*.async`).
    def _extract_balanced_parens(text: str, open_idx: int) -> Optional[int]:
        if open_idx >= len(text) or text[open_idx] != "(":
            return None
        depth = 0
        for i in range(open_idx, len(text)):
            c = text[i]
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i
        return None

    func_head_re = re.compile(
        r"(?m)^[ \t]*(?:(?:@\w+(?:\([^)]*\))?\s+)*)"
        r"(?:(?:public|internal|private|fileprivate|open|final|override|static|class|nonisolated)\s+)*"
        r"func\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>]+>)?\s*\("
    )
    for sf in swift_files:
        clean = stripped_map.get(sf)
        if not clean:
            continue
        rel = _rel(repo_root, sf)

        # Collect same-file functions whose LAST parameter is an Optional or @escaping closure
        # (so trailing-closure calls to those functions are escaping contexts).
        escaping_callees: Set[str] = set()
        func_spans: List[Tuple[str, str, int, int]] = []
        for fm in func_head_re.finditer(clean):
            fname = fm.group(1)
            open_p = fm.end() - 1
            close_p = _extract_balanced_parens(clean, open_p)
            if close_p is None:
                continue
            params_str = clean[open_p + 1:close_p]
            # Find opening `{` of function body after parameter list (skip return type / throws / where)
            brace_idx = clean.find("{", close_p + 1)
            if brace_idx == -1:
                continue
            # Ensure no `;` or new declaration before `{` (e.g., protocol requirement)
            between = clean[close_p + 1:brace_idx]
            if "\n\n" in between or re.search(r"\b(?:func|var|let|struct|class|enum|protocol)\b", between):
                continue
            body_end = _extract_brace_block(clean, brace_idx)
            if body_end is None:
                continue
            func_spans.append((fname, params_str, brace_idx + 1, body_end))

            # Split params at top-level commas to inspect last parameter
            parts: List[str] = []
            depth = 0
            cur: List[str] = []
            for ch in params_str:
                if ch in "([<":
                    depth += 1
                elif ch in ")]>":
                    depth = max(0, depth - 1)
                if ch == "," and depth == 0:
                    parts.append("".join(cur).strip())
                    cur = []
                else:
                    cur.append(ch)
            if cur:
                parts.append("".join(cur).strip())
            if parts:
                last_p = parts[-1]
                if "->" in last_p and (
                    "@escaping" in last_p
                    or re.search(r"\)\s*\?(?:\s*=\s*nil)?\s*$", last_p)
                ):
                    escaping_callees.add(fname)

        for fname, params_str, body_start, body_end in func_spans:
            if "->" not in params_str:
                continue
            # Extract non-escaping closure parameter internal names
            parts = []
            depth = 0
            cur = []
            for ch in params_str:
                if ch in "([<":
                    depth += 1
                elif ch in ")]>":
                    depth = max(0, depth - 1)
                if ch == "," and depth == 0:
                    parts.append("".join(cur).strip())
                    cur = []
                else:
                    cur.append(ch)
            if cur:
                parts.append("".join(cur).strip())

            non_escaping_params: List[str] = []
            for p in parts:
                if ":" not in p or "->" not in p:
                    continue
                lhs, rhs = p.split(":", 1)
                rhs_s = rhs.strip()
                # Skip @escaping, @autoclosure, and Optional closures ((...) -> ...)? which are implicitly escaping
                if "@escaping" in rhs_s or "@autoclosure" in rhs_s:
                    continue
                if re.search(r"\)\s*\?(?:\s*=\s*nil)?\s*$", rhs_s):
                    continue
                lhs_tokens = lhs.strip().split()
                if not lhs_tokens:
                    continue
                param_name = lhs_tokens[-1]
                if param_name != "_":
                    non_escaping_params.append(param_name)

            if not non_escaping_params:
                continue

            body = clean[body_start:body_end]
            # Check escaping calls inside body: same-file escaping callees or `.async {`
            esc_patterns: List[Tuple[str, re.Pattern[str]]] = [
                ("DispatchQueue.async", re.compile(r"\.async(?:After)?\s*(?:\([^)]*\))?\s*\{")),
            ]
            for callee in escaping_callees:
                esc_patterns.append(
                    (callee, re.compile(rf"(?<![A-Za-z0-9_.]){re.escape(callee)}\s*\([^)]*\)\s*\{{"))
                )

            reported_pairs: Set[Tuple[int, str]] = set()
            for callee_label, pat in esc_patterns:
                for cm in pat.finditer(body):
                    c_end = _extract_brace_block(body, cm.end() - 1)
                    if c_end is None:
                        continue
                    closure_body = body[cm.end():c_end]
                    for p_name in non_escaping_params:
                        if re.search(rf"(?<![A-Za-z0-9_.]){re.escape(p_name)}\s*\(", closure_body):
                            abs_pos = body_start + cm.start()
                            line, col = _line_col_at(clean, abs_pos)
                            if (line, p_name) in reported_pairs:
                                continue
                            reported_pairs.add((line, p_name))
                            diags.append(
                                Diagnostic(
                                    file=rel,
                                    line=line,
                                    column=col,
                                    severity=Severity.ERROR,
                                    tool="project-analyzer",
                                    rule_id="swift-non-escaping-closure-capture",
                                    message=(
                                        f"Escaping closure passed to '{callee_label}' captures non-escaping parameter "
                                        f"'{p_name}' of '{fname}'."
                                    ),
                                    hint=(
                                        f"If '{callee_label}' executes synchronously, replace its Optional/@escaping closure "
                                        f"parameter with a non-escaping closure parameter; otherwise mark '{p_name}' @escaping."
                                    ),
                                )
                            )

    # C) Advisory API availability vs deployment target (iOS 14.0)
    dep_major, _ = _deployment_target_ios(repo_root)
    if dep_major < 16:
        higher_apis = [
            ("NavigationStack", 16),
            ("requestGeometryUpdate", 16),
        ]
        for sf in swift_files:
            clean = stripped_map.get(sf)
            if not clean:
                continue
            rel = _rel(repo_root, sf)
            if rel.startswith("VoidLinkTests/"):
                continue
            for api, req_ver in higher_apis:
                for m in re.finditer(rf"\b{api}\b", clean):
                    # Look backward up to 1600 chars for `#available(iOS 16` / `@available(iOS 16` / `#available(iOS 17`
                    ctx = clean[max(0, m.start() - 1600):m.start()]
                    if not re.search(r"[#@]available\s*\([^)]*iOS\s+(?:1[6-9]|2\d)", ctx):
                        line, col = _line_col_at(clean, m.start())
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=line,
                                column=col,
                                severity=Severity.WARNING,
                                tool="project-analyzer",
                                rule_id="swift-api-availability",
                                message=f"'{api}' requires iOS {req_ver}.0+ (deployment target is iOS {dep_major}.0); verify an #available/@available guard exists.",
                            )
                        )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    warn_count = sum(1 for d in diags if d.severity == Severity.WARNING)
    return CheckResult(
        name="swiftui-and-imports",
        tool="project-analyzer",
        status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Checked {len(swift_files)} Swift file(s) for cross-file SwiftUI init access, imports & availability "
            f"({err_count} error(s), {warn_count} warning(s))."
        ),
        required=True,
        checked_files=len(swift_files),
        diagnostics=diags,
    )


# ---------------------------------------------------------------------------
# 4. Xcode Project, Scheme, SwiftPM, Resources & Fork Policy Consistency
# ---------------------------------------------------------------------------

def check_xcode_project_and_resources(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.perf_counter()
    diags: List[Diagnostic] = []

    pbx_path = repo_root / "VoidLink.xcodeproj" / "project.pbxproj"
    if not pbx_path.is_file():
        diags.append(
            Diagnostic(
                file="VoidLink.xcodeproj/project.pbxproj",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="pbxproj-missing",
                message="Missing VoidLink.xcodeproj/project.pbxproj.",
            )
        )
        return CheckResult(
            name="xcode-project-integrity",
            tool="project-analyzer",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary="Missing project.pbxproj.",
            required=True,
            diagnostics=diags,
        )

    pbx = pbx_path.read_text(encoding="utf-8", errors="replace")

    # 1) Brace & paren balance
    if pbx.count("{") != pbx.count("}") or pbx.count("(") != pbx.count(")"):
        diags.append(
            Diagnostic(
                file="VoidLink.xcodeproj/project.pbxproj",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="pbxproj-unbalanced",
                message=(
                    f"Unbalanced delimiters in project.pbxproj: "
                    f"{{={pbx.count('{')} vs }}={pbx.count('}')}, (={pbx.count('(')} vs )={pbx.count(')')}."
                ),
            )
        )

    # 2) Verify all VoidLinkTests/*.swift are registered in project.pbxproj
    tests_dir = repo_root / "VoidLinkTests"
    if tests_dir.is_dir():
        for tf in sorted(tests_dir.glob("*.swift")):
            if tf.name not in pbx:
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, tf),
                        line=0,
                        column=0,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="xcode-test-target-membership",
                        message=f"Test file '{tf.name}' is not registered in VoidLink.xcodeproj/project.pbxproj.",
                        hint="Add the file to the VoidLinkTests target.",
                    )
                )

    # 3) Verify key fork-owned first-party Swift/ObjC files under VoidLink/{About,Diagnostics,LayoutEditor} are in pbxproj
    for owned_dir in ("VoidLink/About", "VoidLink/Diagnostics", "VoidLink/LayoutEditor"):
        base = repo_root / owned_dir
        if not base.is_dir():
            continue
        for src in sorted(base.rglob("*")):
            if src.is_file() and src.suffix.lower() in {".swift", ".m", ".mm", ".c"}:
                if src.name not in pbx:
                    diags.append(
                        Diagnostic(
                            file=_rel(repo_root, src),
                            line=0,
                            column=0,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="xcode-target-membership",
                            message=f"Source file '{_rel(repo_root, src)}' is missing from VoidLink.xcodeproj/project.pbxproj.",
                            hint="Register the file in PBXFileReference, PBXGroup, PBXBuildFile, and PBXSourcesBuildPhase.",
                        )
                    )

    # 4) Detect duplicate source files inside a PBXSourcesBuildPhase (advisory warning)
    for phase_m in re.finditer(r"isa\s*=\s*PBXSourcesBuildPhase;[\s\S]*?files\s*=\s*\(([\s\S]*?)\);", pbx):
        seen_names: Dict[str, int] = {}
        for entry_m in re.finditer(r"/\*\s*([^\s*]+)\s+in\s+Sources\s*\*/", phase_m.group(1)):
            fname = entry_m.group(1)
            seen_names[fname] = seen_names.get(fname, 0) + 1
        for fname, cnt in sorted(seen_names.items()):
            if cnt > 1:
                diags.append(
                    Diagnostic(
                        file="VoidLink.xcodeproj/project.pbxproj",
                        line=0,
                        column=0,
                        severity=Severity.WARNING,
                        tool="project-analyzer",
                        rule_id="pbxproj-duplicate-compile-source",
                        message=f"Duplicate build file '{fname}' appears {cnt} times in a Compile Sources build phase.",
                    )
                )

    # 5) Verify shared scheme VoidLink.xcscheme XML & <Testables>
    scheme_path = repo_root / "VoidLink.xcodeproj" / "xcshareddata" / "xcschemes" / "VoidLink.xcscheme"
    if not scheme_path.is_file():
        diags.append(
            Diagnostic(
                file="VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="xcscheme-missing",
                message="Missing shared scheme VoidLink.xcscheme.",
            )
        )
    else:
        try:
            tree = ET.parse(scheme_path)
            root = tree.getroot()
            testables = root.findall(".//TestableReference/BuildableReference")
            if not any(b.attrib.get("BlueprintName") == "VoidLinkTests" for b in testables):
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, scheme_path),
                        line=0,
                        column=0,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="xcscheme-missing-tests",
                        message="VoidLink.xcscheme <Testables> does not reference VoidLinkTests.",
                    )
                )
        except ET.ParseError as exc:
            diags.append(
                Diagnostic(
                    file=_rel(repo_root, scheme_path),
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="project-analyzer",
                    rule_id="xcscheme-invalid-xml",
                    message=f"Invalid XML in VoidLink.xcscheme: {exc}",
                )
            )

    # 6) Verify Package.resolved JSON & consistency with pbxproj XCRemoteSwiftPackageReference
    pkg_resolved = (
        repo_root / "VoidLink.xcodeproj" / "project.xcworkspace" / "xcshareddata" / "swiftpm" / "Package.resolved"
    )
    if pkg_resolved.is_file():
        try:
            data = json.loads(pkg_resolved.read_text(encoding="utf-8"))
            pins = data.get("pins", [])
            pin_locs = {p.get("location", "").rstrip("/").removesuffix(".git").lower() for p in pins}
            for ref_m in re.finditer(r'repositoryURL\s*=\s*"([^"]+)"', pbx):
                norm_url = ref_m.group(1).rstrip("/").removesuffix(".git").lower()
                if norm_url not in pin_locs:
                    diags.append(
                        Diagnostic(
                            file=_rel(repo_root, pkg_resolved),
                            line=0,
                            column=0,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="swiftpm-lock-mismatch",
                            message=f"SwiftPM reference '{ref_m.group(1)}' in project.pbxproj is not pinned in Package.resolved.",
                        )
                    )
        except Exception as exc:
            diags.append(
                Diagnostic(
                    file=_rel(repo_root, pkg_resolved),
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="project-analyzer",
                    rule_id="swiftpm-invalid-json",
                    message=f"Invalid Package.resolved JSON: {exc}",
                )
            )

    # 7) Validate all .xcstrings JSON files
    for xc in sorted((repo_root / "VoidLink").rglob("*.xcstrings")):
        try:
            json.loads(xc.read_text(encoding="utf-8"))
        except Exception as exc:
            diags.append(
                Diagnostic(
                    file=_rel(repo_root, xc),
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="project-analyzer",
                    rule_id="xcstrings-invalid-json",
                    message=f"Invalid .xcstrings JSON: {exc}",
                )
            )

    # 8) Validate Info.plist & Entitlements plist XML
    for plist_path in sorted((repo_root / "VoidLink").rglob("*")):
        if not plist_path.is_file() or "ThirdParty" in plist_path.parts:
            continue
        if plist_path.suffix.lower() in {".plist", ".entitlements"}:
            try:
                with plist_path.open("rb") as fh:
                    plistlib.load(fh)
            except Exception as exc:
                diags.append(
                    Diagnostic(
                        file=_rel(repo_root, plist_path),
                        line=0,
                        column=0,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="plist-invalid",
                        message=f"Invalid plist/entitlements file: {exc}",
                    )
                )

    # 9) Fork anti-regression: EasyTier absence, upstream publisher/ICP absence, Core Data virtualIP compatibility
    if (repo_root / "Integrations" / "EasyTier").exists() or "easytier" in pbx.lower():
        diags.append(
            Diagnostic(
                file="VoidLink.xcodeproj/project.pbxproj",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="policy-easytier-regression",
                message="EasyTier directory or Xcode project reference detected (must remain removed in this fork).",
            )
        )

    cd_model = repo_root / "VoidLink" / "Limelight.xcdatamodeld" / "VoidLink v1.0.xcdatamodel" / "contents"
    if cd_model.is_file() and 'name="virtualIP"' not in cd_model.read_text(encoding="utf-8", errors="replace"):
        diags.append(
            Diagnostic(
                file=_rel(repo_root, cd_model),
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="coredata-virtualip-removed",
                message="Core Data model lost historical optional 'virtualIP' attribute needed for migration compatibility.",
            )
        )

    data_mgr = repo_root / "VoidLink" / "Database" / "DataManager.swift"
    if data_mgr.is_file() and "virtualIPAttribute" not in data_mgr.read_text(encoding="utf-8", errors="replace"):
        diags.append(
            Diagnostic(
                file=_rel(repo_root, data_mgr),
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="project-analyzer",
                rule_id="coredata-migration-removed",
                message="DataManager.swift lost 'virtualIPAttribute' Core Data migration compatibility logic.",
            )
        )

    forbidden_publisher = ["闽ICP备17012590号", "福州创图信息技术有限公司"]
    for check_p in [
        repo_root / "VoidLink" / "AboutView.swift",
        repo_root / "VoidLink" / "Localization" / "Localizable.xcstrings",
    ]:
        if check_p.is_file():
            content = check_p.read_text(encoding="utf-8", errors="replace")
            for token in forbidden_publisher:
                if token in content:
                    diags.append(
                        Diagnostic(
                            file=_rel(repo_root, check_p),
                            line=0,
                            column=0,
                            severity=Severity.ERROR,
                            tool="project-analyzer",
                            rule_id="policy-upstream-publisher-leak",
                            message=f"Forbidden upstream publisher/ICP string '{token}' reappeared in runtime app resource.",
                        )
                    )

    # 7) Native dependency build script OpenSSL Configure argument safety
    deps_script = repo_root / "BuildScripts" / "build-ios-deps.sh"
    if deps_script.is_file():
        script_text = deps_script.read_text(encoding="utf-8", errors="replace")
        # OpenSSL Configure does NOT shift the next argument after `-arch`; passing `-arch "${TARGET_ARCH}"`
        # as two separate tokens causes `target already defined (offending arg: arm64)`.
        for m in re.finditer(r"\./Configure\b.*?(?=\n\s*(?:make|fi|else|\)))", script_text, re.S):
            block = m.group(0)
            if re.search(r"(?<!\")-arch\s+\"?\$\{?TARGET_ARCH\}?\"?", block):
                line, col = _line_col_at(script_text, m.start())
                diags.append(
                    Diagnostic(
                        file="BuildScripts/build-ios-deps.sh",
                        line=line,
                        column=col,
                        severity=Severity.ERROR,
                        tool="project-analyzer",
                        rule_id="build-openssl-configure-split-arch",
                        message="OpenSSL ./Configure receives '-arch' and architecture as two separate arguments (triggers 'target already defined').",
                        hint="Use OpenSSL 3.3.2's dedicated 'iossimulator-arm64-xcrun' target or pass '\"-arch arm64\"' as a single quoted argument.",
                    )
                )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    warn_count = sum(1 for d in diags if d.severity == Severity.WARNING)
    return CheckResult(
        name="xcode-project-integrity",
        tool="project-analyzer",
        status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Verified pbxproj, scheme, SwiftPM lock, xcstrings, plists, Core Data compat & fork policies "
            f"({err_count} error(s), {warn_count} warning(s))."
        ),
        required=True,
        diagnostics=diags,
    )
