"""Target-aware Objective-C++ compatibility, transitive header graph, and extern "C" linkage analyzer.

Parses Xcode project.pbxproj targets, build configurations, per-file COMPILER_FLAGS,
prefix headers, Swift bridging/generated interface headers, and Modules/C++ Modules settings.
Builds a cycle-safe recursive #import/#include graph for every Objective-C++ compilation unit
and validates:
  1. Direct or transitive `@import` usage when C++ modules (`-fcxx-modules`) are disabled.
  2. Cross-language `extern "C"` linkage for free C-style functions in headers shared between
     C/Objective-C (.c/.m) and C++/Objective-C++ (.cpp/.mm).
  3. Declaration-to-implementation parity for cross-language `extern "C"` bridge headers.
"""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
import os
import pathlib
import re
import shlex
import time
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .project_checker import strip_c_like_comments_and_strings


@dataclass
class BuildFileEntry:
    file_ref_id: str
    path: str
    resolved_path: Optional[pathlib.Path]
    file_type: str
    compiler_flags: str


@dataclass
class BuildConfigSettings:
    name: str
    values: Dict[str, object] = field(default_factory=dict)

    def get_str(self, key: str, default: str = "") -> str:
        val = self.values.get(key)
        if isinstance(val, str):
            return val
        if isinstance(val, list):
            return " ".join(str(x) for x in val)
        return default

    def get_list(self, key: str) -> List[str]:
        val = self.values.get(key)
        if isinstance(val, list):
            return [str(x) for x in val]
        if isinstance(val, str) and val.strip():
            try:
                return shlex.split(val)
            except ValueError:
                return val.split()
        return []


@dataclass
class XcodeTargetInfo:
    project_rel: str
    project_dir: pathlib.Path
    name: str
    configs: List[BuildConfigSettings]
    source_files: List[BuildFileEntry]

    @property
    def objcpp_units(self) -> List[BuildFileEntry]:
        units: List[BuildFileEntry] = []
        for entry in self.source_files:
            if _is_objcpp_unit(entry):
                units.append(entry)
        return units

    @property
    def cpp_or_objcpp_units(self) -> List[BuildFileEntry]:
        units: List[BuildFileEntry] = []
        for entry in self.source_files:
            if _is_objcpp_unit(entry) or _is_cpp_unit(entry):
                units.append(entry)
        return units

    @property
    def c_or_objc_units(self) -> List[BuildFileEntry]:
        units: List[BuildFileEntry] = []
        for entry in self.source_files:
            if not _is_objcpp_unit(entry) and not _is_cpp_unit(entry):
                ext = pathlib.Path(entry.path).suffix.lower()
                if ext in {".c", ".m"} or entry.file_type in {"sourcecode.c.c", "sourcecode.c.objc"}:
                    units.append(entry)
        return units


def _rel(repo_root: pathlib.Path, path: pathlib.Path) -> str:
    try:
        return path.resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return path.as_posix()


def _line_col_at(text: str, pos: int) -> Tuple[int, int]:
    line = text.count("\n", 0, pos) + 1
    last_nl = text.rfind("\n", 0, pos)
    col = pos - last_nl if last_nl != -1 else pos + 1
    return line, col


def _unquote(raw: str) -> str:
    s = raw.strip()
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        s = s[1:-1]
    return s.replace('\\"', '"')


def _is_objcpp_unit(entry: BuildFileEntry) -> bool:
    flags = entry.compiler_flags
    if re.search(r"(?:^|\s)-x\s+objective-c\+\+(?:\s|$)", flags):
        return True
    if entry.file_type == "sourcecode.cpp.objcpp":
        return True
    return pathlib.Path(entry.path).suffix.lower() == ".mm"


def _is_cpp_unit(entry: BuildFileEntry) -> bool:
    flags = entry.compiler_flags
    if re.search(r"(?:^|\s)-x\s+c\+\+(?:\s|$)", flags):
        return True
    if entry.file_type == "sourcecode.cpp.cpp":
        return True
    return pathlib.Path(entry.path).suffix.lower() in {".cpp", ".cc", ".cxx"}


def _parse_build_settings_block(raw_block: str) -> Dict[str, object]:
    """Parses key = value; and key = ( ... ); entries inside an XCBuildConfiguration buildSettings block."""
    settings: Dict[str, object] = {}
    i = 0
    n = len(raw_block)
    while i < n:
        # Skip whitespace and comments
        while i < n and raw_block[i] in " \t\r\n":
            i += 1
        if i >= n:
            break
        if raw_block.startswith("/*", i):
            end_c = raw_block.find("*/", i + 2)
            if end_c == -1:
                break
            i = end_c + 2
            continue

        # Parse key (possibly quoted, e.g. "HEADER_SEARCH_PATHS[sdk=iphonesimulator*]")
        if raw_block[i] == '"':
            end_q = raw_block.find('"', i + 1)
            if end_q == -1:
                break
            key = raw_block[i + 1:end_q]
            i = end_q + 1
        else:
            km = re.match(r"[A-Za-z0-9_.\[\]=*-]+", raw_block[i:])
            if not km:
                i += 1
                continue
            key = km.group(0)
            i += len(key)

        while i < n and raw_block[i] in " \t\r\n":
            i += 1
        if i >= n or raw_block[i] != "=":
            semi = raw_block.find(";", i)
            i = semi + 1 if semi != -1 else n
            continue
        i += 1
        while i < n and raw_block[i] in " \t\r\n":
            i += 1
        if i >= n:
            break

        if raw_block[i] == "(":
            end_p = raw_block.find(");", i + 1)
            if end_p == -1:
                break
            inner = raw_block[i + 1:end_p]
            items: List[str] = []
            for item_m in re.finditer(r'"((?:[^"\\]|\\.)*)"|([^,\s]+)', inner):
                val = item_m.group(1) if item_m.group(1) is not None else item_m.group(2)
                if val:
                    items.append(val.replace('\\"', '"'))
            settings[key] = items
            i = end_p + 2
        else:
            semi = raw_block.find(";", i)
            if semi == -1:
                break
            settings[key] = _unquote(raw_block[i:semi])
            i = semi + 1
    return settings


def _merge_settings(project_cfg: Dict[str, object], target_cfg: Dict[str, object]) -> Dict[str, object]:
    merged: Dict[str, object] = dict(project_cfg)
    for k, v in target_cfg.items():
        if isinstance(v, list):
            expanded: List[str] = []
            for item in v:
                if item in {"$(inherited)", "${inherited}"}:
                    prev = merged.get(k)
                    if isinstance(prev, list):
                        expanded.extend(str(x) for x in prev)
                    elif isinstance(prev, str) and prev:
                        expanded.append(prev)
                else:
                    expanded.append(str(item))
            merged[k] = expanded
        elif isinstance(v, str) and ("$(inherited)" in v or "${inherited}" in v):
            prev = merged.get(k)
            prev_str = " ".join(prev) if isinstance(prev, list) else (str(prev) if prev else "")
            merged[k] = v.replace("$(inherited)", prev_str).replace("${inherited}", prev_str).strip()
        else:
            merged[k] = v
    return merged


def _build_file_index(search_roots: Sequence[pathlib.Path]) -> Dict[str, List[pathlib.Path]]:
    idx: Dict[str, List[pathlib.Path]] = {}
    skip_dirs = {".git", ".local-tools", ".local-check-cache", "build", "DerivedData", "__pycache__", ".build"}
    valid_exts = {".h", ".hpp", ".hh", ".pch", ".m", ".mm", ".c", ".cpp", ".cc", ".cxx", ".swift"}
    seen_roots: Set[pathlib.Path] = set()
    for base in search_roots:
        if not base.is_dir():
            continue
        rbase = base.resolve()
        if rbase in seen_roots:
            continue
        seen_roots.add(rbase)
        for dirpath, dirnames, filenames in os.walk(rbase):
            dirnames[:] = [d for d in dirnames if d not in skip_dirs and not d.endswith(".xcassets")]
            dp = pathlib.Path(dirpath)
            for fn in filenames:
                ext = pathlib.Path(fn).suffix.lower()
                if ext in valid_exts:
                    idx.setdefault(fn, []).append((dp / fn).resolve())
    return idx


def _resolve_pbx_group_paths(pbx_text: str) -> Dict[str, str]:
    """Resolves PBXGroup parent->child path chains so relative PBXFileReference paths map to real repo paths."""
    group_children: Dict[str, List[str]] = {}
    group_path: Dict[str, str] = {}
    parent_of: Dict[str, str] = {}

    sec_m = re.search(r"/\* Begin PBXGroup section \*/(.*?)/\* End PBXGroup section \*/", pbx_text, re.S)
    if sec_m:
        sec = sec_m.group(1)
        for m in re.finditer(
            r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?\s*=\s*\{\s*isa = PBXGroup;(.*?)\n\t\t\};",
            sec,
            re.S,
        ):
            gid, body = m.group(1), m.group(2)
            pm = re.search(r'(?m)^\s*path\s*=\s*("[^"]*"|[^;\n]+);', body)
            if pm:
                group_path[gid] = _unquote(pm.group(1))
            cm = re.search(r"children\s*=\s*\((.*?)\);", body, re.S)
            if cm:
                children = re.findall(r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?,", cm.group(1))
                group_children[gid] = children
                for ch in children:
                    parent_of[ch] = gid

    # Compute full group prefix for each node id
    resolved_dir: Dict[str, str] = {}
    for child_id in set(parent_of.keys()) | set(group_children.keys()):
        parts: List[str] = []
        cur = parent_of.get(child_id)
        seen: Set[str] = set()
        while cur and cur not in seen:
            seen.add(cur)
            gp = group_path.get(cur)
            if gp:
                parts.append(gp)
            cur = parent_of.get(cur)
        parts.reverse()
        resolved_dir[child_id] = "/".join(parts)
    return resolved_dir


def parse_xcode_targets(
    repo_root: pathlib.Path,
    pbx_path: pathlib.Path,
    file_index: Optional[Dict[str, List[pathlib.Path]]] = None,
) -> List[XcodeTargetInfo]:
    """Parses all PBXNativeTarget definitions, configurations, and source files in an Xcode pbxproj."""
    if not pbx_path.is_file():
        return []
    text = pbx_path.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")
    project_dir = pbx_path.parent.parent
    project_rel = _rel(repo_root, pbx_path)
    group_dirs = _resolve_pbx_group_paths(text)
    if file_index is None:
        file_index = _build_file_index([project_dir, repo_root])

    # 1. File references
    file_refs: Dict[str, Tuple[str, str, Optional[pathlib.Path]]] = {}
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*\s*([^*]*?)\s*\*/)?\s*=\s*\{isa = PBXFileReference;(.*?)\};",
        text,
        re.S,
    ):
        fid, comment, body = m.group(1), (m.group(2) or "").strip(), m.group(3)
        ft_m = re.search(r"(?:explicitFileType|lastKnownFileType)\s*=\s*([^;]+);", body)
        pm = re.search(r'path\s*=\s*("[^"]*"|[^;]+);', body)
        st_m = re.search(r'sourceTree\s*=\s*("[^"]*"|[^;]+);', body)
        ft = _unquote(ft_m.group(1)) if ft_m else ""
        raw_path = _unquote(pm.group(1)) if pm else comment
        source_tree = _unquote(st_m.group(1)) if st_m else "<group>"

        resolved: Optional[pathlib.Path] = None
        candidates: List[pathlib.Path] = []
        if source_tree in {"SOURCE_ROOT", "$(SRCROOT)", "<project>"}:
            candidates.append(project_dir / raw_path)
        else:
            gdir = group_dirs.get(fid, "")
            if gdir:
                candidates.append(project_dir / gdir / raw_path)
            candidates.append(project_dir / raw_path)
            candidates.append(repo_root / raw_path)
        for cand in candidates:
            if cand.is_file():
                resolved = cand.resolve()
                break
        if resolved is None:
            base_matches = file_index.get(pathlib.Path(raw_path).name, [])
            if len(base_matches) == 1:
                resolved = base_matches[0].resolve()
            elif base_matches:
                # Prefer path matching suffix
                norm_raw = raw_path.replace("\\", "/")
                for bm in base_matches:
                    if bm.as_posix().endswith(norm_raw):
                        resolved = bm.resolve()
                        break
        file_refs[fid] = (raw_path, ft, resolved)

    # 2. Build files (with per-file COMPILER_FLAGS)
    build_files: Dict[str, Tuple[Optional[str], str]] = {}
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?\s*=\s*\{isa = PBXBuildFile;(.*?)\};",
        text,
        re.S,
    ):
        bid, body = m.group(1), m.group(2)
        fr_m = re.search(r"fileRef\s*=\s*([A-Fa-f0-9]+)", body)
        cf_m = re.search(r'COMPILER_FLAGS\s*=\s*("[^"]*"|[^;]+);', body)
        build_files[bid] = (
            fr_m.group(1) if fr_m else None,
            _unquote(cf_m.group(1)) if cf_m else "",
        )

    # 3. Sources build phases
    sources_phases: Dict[str, List[str]] = {}
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?\s*=\s*\{\s*isa = PBXSourcesBuildPhase;(.*?)\n\t\t\};",
        text,
        re.S,
    ):
        pid, body = m.group(1), m.group(2)
        fm = re.search(r"files\s*=\s*\((.*?)\);", body, re.S)
        ids = re.findall(r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?,", fm.group(1)) if fm else []
        sources_phases[pid] = ids

    # 4. Build configurations & configuration lists
    configs: Dict[str, BuildConfigSettings] = {}
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*\s*([^*]*?)\s*\*/)?\s*=\s*\{\s*isa = XCBuildConfiguration;(.*?)\n\t\t\};",
        text,
        re.S,
    ):
        cid, comment, body = m.group(1), (m.group(2) or "").strip(), m.group(3)
        nm = re.search(r'(?m)^\s*name\s*=\s*("[^"]*"|[^;\n]+);', body)
        cname = _unquote(nm.group(1)) if nm else comment
        bs_m = re.search(r"buildSettings\s*=\s*\{(.*?)\n\t\t\t\};", body, re.S)
        parsed = _parse_build_settings_block(bs_m.group(1)) if bs_m else {}
        configs[cid] = BuildConfigSettings(name=cname, values=parsed)

    cfg_lists: Dict[str, List[str]] = {}
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?\s*=\s*\{\s*isa = XCConfigurationList;(.*?)\n\t\t\};",
        text,
        re.S,
    ):
        clid, body = m.group(1), m.group(2)
        bm = re.search(r"buildConfigurations\s*=\s*\((.*?)\);", body, re.S)
        cids = re.findall(r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?,", bm.group(1)) if bm else []
        cfg_lists[clid] = cids

    # Project-level default configurations keyed by config name (Debug/Release/etc.)
    project_cfg_by_name: Dict[str, Dict[str, object]] = {}
    proj_m = re.search(r"isa = PBXProject;.*?buildConfigurationList\s*=\s*([A-Fa-f0-9]+)", text, re.S)
    if proj_m:
        for cid in cfg_lists.get(proj_m.group(1), []):
            cfg = configs.get(cid)
            if cfg:
                project_cfg_by_name[cfg.name] = cfg.values

    # 5. Native targets
    targets: List[XcodeTargetInfo] = []
    nt_sec_m = re.search(r"/\* Begin PBXNativeTarget section \*/(.*?)/\* End PBXNativeTarget section \*/", text, re.S)
    nt_section = nt_sec_m.group(1) if nt_sec_m else text
    for m in re.finditer(
        r"([A-Fa-f0-9]+)\s*(?:/\*\s*([^*]*?)\s*\*/)?\s*=\s*\{\s*isa = PBXNativeTarget;(.*?)\n\t\t\};",
        nt_section,
        re.S,
    ):
        _, comment, body = m.group(1), (m.group(2) or "").strip(), m.group(3)
        nm = re.search(r'(?m)^\s*name\s*=\s*("[^"]*"|[^;\n]+);', body)
        tname = _unquote(nm.group(1)) if nm else comment
        cl_m = re.search(r"buildConfigurationList\s*=\s*([A-Fa-f0-9]+)", body)
        bp_m = re.search(r"buildPhases\s*=\s*\((.*?)\);", body, re.S)
        phase_ids = re.findall(r"([A-Fa-f0-9]+)\s*(?:/\*[^*]*\*/)?,", bp_m.group(1)) if bp_m else []

        target_configs: List[BuildConfigSettings] = []
        if cl_m:
            for cid in cfg_lists.get(cl_m.group(1), []):
                tcfg = configs.get(cid)
                if not tcfg:
                    continue
                merged = _merge_settings(project_cfg_by_name.get(tcfg.name, {}), tcfg.values)
                target_configs.append(BuildConfigSettings(name=tcfg.name, values=merged))
        if not target_configs:
            target_configs.append(BuildConfigSettings(name="Default", values=project_cfg_by_name.get("Release", {})))

        entries: List[BuildFileEntry] = []
        for pid in phase_ids:
            if pid not in sources_phases:
                continue
            for bid in sources_phases[pid]:
                fr_id, cflags = build_files.get(bid, (None, ""))
                if not fr_id or fr_id not in file_refs:
                    continue
                raw_path, ft, resolved = file_refs[fr_id]
                entries.append(
                    BuildFileEntry(
                        file_ref_id=fr_id,
                        path=raw_path,
                        resolved_path=resolved,
                        file_type=ft,
                        compiler_flags=cflags,
                    )
                )

        targets.append(
            XcodeTargetInfo(
                project_rel=project_rel,
                project_dir=project_dir,
                name=tname,
                configs=target_configs,
                source_files=entries,
            )
        )
    return targets


def _tokenize_flags(raw: str) -> List[str]:
    if not raw.strip():
        return []
    try:
        return shlex.split(raw)
    except ValueError:
        return raw.split()


def is_cxx_modules_enabled(cfg: BuildConfigSettings, file_compiler_flags: str) -> bool:
    """Determines whether Objective-C++ `@import` is legitimately enabled for a given config + file.

    Clang requires BOTH general modules (`CLANG_ENABLE_MODULES = YES` or `-fmodules`) AND
    C++ modules (`-fcxx-modules` or `-fmodules-ts`, without a later `-fno-cxx-modules` or `-fno-modules`).
    """
    modules_on = cfg.get_str("CLANG_ENABLE_MODULES", "").upper() == "YES"
    cxx_modules_on = False

    # Flag evaluation order: OTHER_CFLAGS -> OTHER_CPLUSPLUSFLAGS -> per-file COMPILER_FLAGS
    all_flags: List[str] = []
    all_flags.extend(cfg.get_list("OTHER_CFLAGS"))
    all_flags.extend(cfg.get_list("OTHER_CPLUSPLUSFLAGS"))
    all_flags.extend(_tokenize_flags(file_compiler_flags))

    for flag in all_flags:
        if flag == "-fmodules":
            modules_on = True
        elif flag == "-fno-modules":
            modules_on = False
            cxx_modules_on = False
        elif flag in {"-fcxx-modules", "-fmodules-ts"}:
            cxx_modules_on = True
        elif flag == "-fno-cxx-modules":
            cxx_modules_on = False

    return modules_on and cxx_modules_on


def _resolve_header_search_dirs(target: XcodeTargetInfo, cfg: BuildConfigSettings) -> List[pathlib.Path]:
    dirs: List[pathlib.Path] = []
    for raw in cfg.get_list("HEADER_SEARCH_PATHS"):
        cleaned = raw.replace("$(PROJECT_DIR)", str(target.project_dir)).replace("${PROJECT_DIR}", str(target.project_dir))
        cleaned = cleaned.replace("$(SRCROOT)", str(target.project_dir)).replace("${SRCROOT}", str(target.project_dir))
        if "$(" in cleaned or "${" in cleaned:
            continue
        p = pathlib.Path(cleaned)
        if not p.is_absolute():
            p = target.project_dir / p
        if p.is_dir():
            dirs.append(p.resolve())
    return dirs


def _swift_interface_header_name(target: XcodeTargetInfo, cfg: BuildConfigSettings) -> Optional[str]:
    explicit = cfg.get_str("SWIFT_OBJC_INTERFACE_HEADER_NAME", "").strip()
    if explicit:
        return explicit
    # If target has Swift sources and no explicit empty override, Xcode generates <ModuleName>-Swift.h
    has_swift = any(
        pathlib.Path(e.path).suffix.lower() == ".swift" or e.file_type == "sourcecode.swift"
        for e in target.source_files
    )
    if not has_swift:
        return None
    if "SWIFT_OBJC_INTERFACE_HEADER_NAME" in cfg.values and explicit == "":
        return None
    module_name = cfg.get_str("PRODUCT_MODULE_NAME", "").strip() or re.sub(r"[^A-Za-z0-9_]", "_", target.name)
    return f"{module_name}-Swift.h"


def _bridging_header_path(target: XcodeTargetInfo, cfg: BuildConfigSettings) -> Optional[pathlib.Path]:
    raw = cfg.get_str("SWIFT_OBJC_BRIDGING_HEADER", "").strip()
    if not raw:
        return None
    cleaned = raw.replace("$(SRCROOT)", str(target.project_dir)).replace("$(PROJECT_DIR)", str(target.project_dir))
    p = pathlib.Path(cleaned)
    if not p.is_absolute():
        p = target.project_dir / p
    return p.resolve() if p.is_file() else None


def _prefix_header_path(target: XcodeTargetInfo, cfg: BuildConfigSettings) -> Optional[pathlib.Path]:
    raw = cfg.get_str("GCC_PREFIX_HEADER", "").strip()
    if not raw:
        return None
    cleaned = raw.replace("$(SRCROOT)", str(target.project_dir)).replace("$(PROJECT_DIR)", str(target.project_dir))
    p = pathlib.Path(cleaned)
    if not p.is_absolute():
        p = target.project_dir / p
    return p.resolve() if p.is_file() else None


@dataclass
class HeaderParseCacheEntry:
    includes: List[Tuple[str, bool, int]]  # (raw_target, is_quoted, line_no)
    at_imports: List[Tuple[str, int, int]]  # (module_name, line_no, col_no)


_FAST_COMMENT_RE = re.compile(r'/\*.*?\*/|//[^\n]*', re.S)
_FAST_STRING_AND_COMMENT_RE = re.compile(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\\n])*"', re.S)


def _strip_comments_fast(text: str) -> str:
    return _FAST_COMMENT_RE.sub(lambda m: "\n" * m.group(0).count("\n"), text)


def _strip_comments_and_strings_fast(text: str) -> str:
    return _FAST_STRING_AND_COMMENT_RE.sub(lambda m: "\n" * m.group(0).count("\n"), text)


def _parse_header_directives(path: pathlib.Path, cache: Dict[pathlib.Path, HeaderParseCacheEntry]) -> HeaderParseCacheEntry:
    resolved = path.resolve()
    cached = cache.get(resolved)
    if cached is not None:
        return cached
    try:
        raw = resolved.read_text(encoding="utf-8", errors="replace")
    except OSError:
        entry = HeaderParseCacheEntry(includes=[], at_imports=[])
        cache[resolved] = entry
        return entry

    clean = _strip_comments_fast(raw)

    includes: List[Tuple[str, bool, int]] = []
    for m in re.finditer(r'(?m)^[ \t]*#\s*(?:import|include)\s*(?:"([^"]+)"|<([^>]+)>)', clean):
        line, _ = _line_col_at(clean, m.start())
        if m.group(1) is not None:
            includes.append((m.group(1).strip(), True, line))
        elif m.group(2) is not None:
            includes.append((m.group(2).strip(), False, line))

    # Only scan for `@import` if the substring appears in the file (fast path skips 99% of files)
    at_imports: List[Tuple[str, int, int]] = []
    if "@import" in clean:
        no_str = _strip_comments_and_strings_fast(raw)
        for m in re.finditer(r"(?m)^[ \t]*@import\s+([A-Za-z_][A-Za-z0-9_.]*)\s*;", no_str):
            line, col = _line_col_at(no_str, m.start())
            at_imports.append((m.group(1), line, col))

    entry = HeaderParseCacheEntry(includes=includes, at_imports=at_imports)
    cache[resolved] = entry
    return entry


def _resolve_include_target(
    cur_file: pathlib.Path,
    inc_target: str,
    is_quoted: bool,
    search_dirs: Sequence[pathlib.Path],
    header_index: Dict[str, List[pathlib.Path]],
    swift_iface_name: Optional[str],
    bridging_header: Optional[pathlib.Path],
) -> Tuple[Optional[pathlib.Path], Optional[str]]:
    """Resolves an `#import`/`#include` target to a local workspace file.

    Returns (resolved_path, synthetic_label) where synthetic_label is set when traversing
    via a generated `<Module>-Swift.h` -> bridging header edge.
    """
    inc_norm = inc_target.replace("\\", "/")
    base_name = pathlib.Path(inc_norm).name

    # Generated Swift Objective-C compatibility header (e.g., VoidLink-Swift.h)
    if swift_iface_name and (inc_norm == swift_iface_name or base_name == swift_iface_name):
        if bridging_header and bridging_header.is_file():
            return bridging_header, swift_iface_name
        return None, None

    # 1. Quoted relative to current file directory
    if is_quoted:
        rel_cand = cur_file.parent / inc_norm
        if rel_cand.is_file():
            return rel_cand.resolve(), None

    # 2. Search paths from target HEADER_SEARCH_PATHS
    for sdir in search_dirs:
        cand = sdir / inc_norm
        if cand.is_file():
            return cand.resolve(), None

    # 3. Xcode header map basename resolution (only for flat quoted `#import "Foo.h"`)
    if is_quoted and "/" not in inc_norm:
        matches = header_index.get(base_name, [])
        if matches:
            cur_parts = cur_file.parts
            for m in matches:
                if len(m.parts) > 1 and len(cur_parts) > 1 and m.parts[:-1] == cur_parts[:-1]:
                    return m, None
            return matches[0], None

    return None, None


def _trace_at_imports_from_unit(
    repo_root: pathlib.Path,
    unit_path: pathlib.Path,
    target: XcodeTargetInfo,
    cfg: BuildConfigSettings,
    search_dirs: Sequence[pathlib.Path],
    header_index: Dict[str, List[pathlib.Path]],
    parse_cache: Dict[pathlib.Path, HeaderParseCacheEntry],
    resolve_cache: Optional[Dict[Tuple[pathlib.Path, str, bool, Optional[str], Optional[pathlib.Path]], Tuple[Optional[pathlib.Path], Optional[str]]]] = None,
) -> Tuple[Set[pathlib.Path], List[Tuple[pathlib.Path, str, int, int, List[str]]]]:
    """BFS over all direct & transitive headers reachable from `unit_path` (including PCH & Swift interface header).

    Returns:
      - visited_files: all resolved workspace files reached (cycle-safe)
      - findings: list of (offending_file, module_name, line, col, include_chain_labels)
    """
    swift_iface = _swift_interface_header_name(target, cfg)
    bridging = _bridging_header_path(target, cfg)
    pch = _prefix_header_path(target, cfg)

    visited: Set[pathlib.Path] = set()
    findings: List[Tuple[pathlib.Path, str, int, int, List[str]]] = []
    reported_files: Set[pathlib.Path] = set()

    # Queue items: (file_path, chain_labels)
    queue: deque[Tuple[pathlib.Path, List[str]]] = deque()
    root_resolved = unit_path.resolve()
    root_label = _rel(repo_root, root_resolved)
    queue.append((root_resolved, [root_label]))
    visited.add(root_resolved)

    if pch and pch.is_file() and pch != root_resolved:
        pch_label = f"{_rel(repo_root, pch)} [PCH]"
        queue.append((pch, [root_label, pch_label]))
        visited.add(pch)

    while queue:
        cur_file, chain = queue.popleft()
        parsed = _parse_header_directives(cur_file, parse_cache)

        if parsed.at_imports and cur_file not in reported_files:
            reported_files.add(cur_file)
            mod_name, line, col = parsed.at_imports[0]
            findings.append((cur_file, mod_name, line, col, chain))

        for inc_target, is_quoted, _inc_line in parsed.includes:
            rc_key = (cur_file.parent, inc_target, is_quoted, swift_iface, bridging)
            if resolve_cache is not None and rc_key in resolve_cache:
                next_file, via_synthetic = resolve_cache[rc_key]
            else:
                next_file, via_synthetic = _resolve_include_target(
                    cur_file=cur_file,
                    inc_target=inc_target,
                    is_quoted=is_quoted,
                    search_dirs=search_dirs,
                    header_index=header_index,
                    swift_iface_name=swift_iface,
                    bridging_header=bridging,
                )
                if resolve_cache is not None:
                    resolve_cache[rc_key] = (next_file, via_synthetic)
            if next_file is None or next_file in visited:
                continue
            visited.add(next_file)
            next_chain = list(chain)
            if via_synthetic:
                next_chain.append(f"{via_synthetic} [generated]")
            next_chain.append(_rel(repo_root, next_file))
            queue.append((next_file, next_chain))

    return visited, findings


# ---------------------------------------------------------------------------
# Cross-language `extern "C"` linkage & declaration/implementation parity
# ---------------------------------------------------------------------------

FREE_C_FUNC_DECL_RE = re.compile(
    r"(?m)^[ \t]*(?:extern\s+)?(?:const\s+)?"
    r"(?:void|bool|BOOL|int|int8_t|int16_t|int32_t|int64_t|uint8_t|uint16_t|uint32_t|uint64_t|size_t|ssize_t|float|double|char\s*\*|NSString\s*\*)"
    r"\s*(?:\*\s*(?:_Nonnull|_Nullable|_Null_unspecified)?\s*)?"
    r"([A-Za-z_][A-Za-z0-9_]*)\s*\(([^;{}]*)\)\s*(?:[A-Z0-9_]+\([^)]*\)\s*)*;"
)


EXTERN_C_OPEN_RE = re.compile(r'\bextern\s+"C"\s*\{')


def _is_inside_extern_c(clean_text: str, pos: int) -> bool:
    """Tracks `extern "C" { ... }` brace nesting accurately up to `pos` in O(pos) time."""
    brace_depth = 0
    extern_c_depths: List[int] = []
    i = 0
    while i < pos:
        ch = clean_text[i]
        if ch == "e":
            m = EXTERN_C_OPEN_RE.match(clean_text, i, pos)
            if m:
                brace_depth += 1
                extern_c_depths.append(brace_depth)
                i = m.end()
                continue
        elif ch == "{":
            brace_depth += 1
        elif ch == "}":
            if extern_c_depths and extern_c_depths[-1] == brace_depth:
                extern_c_depths.pop()
            brace_depth = max(0, brace_depth - 1)
        i += 1
    return bool(extern_c_depths)


def _strip_objc_interfaces_preserving_offsets(text: str) -> str:
    """Replaces `@interface...@end` and `@protocol...@end` bodies with spaces so offsets/lines stay exact."""
    chars = list(text)
    for m in re.finditer(r"@(?:interface|protocol)\b.*?@end", text, re.S):
        for idx in range(m.start(), m.end()):
            if chars[idx] != "\n":
                chars[idx] = " "
    return "".join(chars)


def _count_c_params(params_raw: str) -> Optional[int]:
    s = params_raw.strip()
    if not s or s == "void":
        return 0
    # Split top-level commas; treat `...` variadic tail separately by returning None for variadic min-count check
    parts: List[str] = []
    depth = 0
    cur: List[str] = []
    for ch in s:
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
    return len(parts)


def _check_header_extern_c_and_impl_parity(
    repo_root: pathlib.Path,
    header_path: pathlib.Path,
    reached_from_cpp: bool,
    reached_from_c_objc: bool,
    all_impl_files: Sequence[pathlib.Path],
) -> List[Diagnostic]:
    diags: List[Diagnostic] = []
    rel = _rel(repo_root, header_path)
    try:
        raw = header_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return diags

    clean = _strip_comments_fast(raw)
    clean_no_iface = _strip_objc_interfaces_preserving_offsets(clean)

    # Skip pure C++ headers (namespaces, templates, classes, or `IMGUI_IMPL_API` C++-only APIs)
    if re.search(r"\b(?:namespace|template\s*<|class\s+[A-Za-z_])\b", clean_no_iface):
        return diags

    companion_mm = header_path.with_suffix(".mm")
    companion_m = header_path.with_suffix(".m")
    companion_c = header_path.with_suffix(".c")
    companion_cpp = header_path.with_suffix(".cpp")

    # Cross-language exposure exists when:
    # - Header is reachable from BOTH C/ObjC and C++/ObjC++, OR
    # - Header declares `extern "C"` and has an implementation companion, OR
    # - Header has a C++/ObjC++ implementation (.mm/.cpp) while imported by C/ObjC (.c/.m)
    is_cross_lang = (
        (reached_from_cpp and reached_from_c_objc)
        or ('extern "C"' in raw and (companion_mm.is_file() or companion_m.is_file() or companion_c.is_file() or companion_cpp.is_file()))
        or (companion_mm.is_file() and reached_from_c_objc)
    )
    if not is_cross_lang:
        return diags

    declared_funcs: List[Tuple[str, int, int, int]] = []  # (name, param_count, line, col)
    for m in FREE_C_FUNC_DECL_RE.finditer(clean_no_iface):
        fname = m.group(1)
        params_raw = m.group(2)
        if fname in {"if", "for", "while", "switch", "return", "sizeof", "typeof"}:
            continue
        # Skip inline / static inline helper declarations
        line_start = clean_no_iface.rfind("\n", 0, m.start()) + 1
        decl_prefix = clean_no_iface[line_start:m.start()]
        if re.search(r"\bstatic\b|\binline\b", decl_prefix):
            continue

        line, col = _line_col_at(clean_no_iface, m.start())
        pcount = _count_c_params(params_raw) or 0
        declared_funcs.append((fname, pcount, line, col))

        if not _is_inside_extern_c(clean, m.start()):
            diags.append(
                Diagnostic(
                    file=rel,
                    line=line,
                    column=col,
                    severity=Severity.ERROR,
                    tool="objcpp-analyzer",
                    rule_id="cross-lang-missing-extern-c",
                    message=(
                        f"Free C-style function '{fname}' in cross-language header '{rel}' is declared outside "
                        f"`extern \"C\"`, risking C++ symbol name-mangling mismatch across .m/.c and .mm/.cpp units."
                    ),
                    hint='Wrap cross-language C/ObjC function declarations in `#ifdef __cplusplus extern "C" { #endif ... #ifdef __cplusplus } #endif`.',
                )
            )

    # Declaration-to-implementation parity check for companion implementation file (.m / .mm / .c / .cpp)
    # Only verify first-party headers (never third-party) that explicitly declare `extern "C"` bridge APIs.
    if 'extern "C"' in raw and not any(part in {"third_party", "moonlight-common", "libs"} for part in header_path.parts):
        impl_candidates = [p for p in (companion_m, companion_mm, companion_c, companion_cpp) if p.is_file()]
        if impl_candidates and declared_funcs:
            impl_texts = [
                _strip_comments_and_strings_fast(p.read_text(encoding="utf-8", errors="replace"))
                for p in impl_candidates
            ]
            combined_impl = "\n".join(impl_texts)
            impl_names = ", ".join(p.name for p in impl_candidates)
            for fname, decl_pcount, line, col in declared_funcs:
                def_m = re.search(
                    rf"(?m)^[^\n;{{}}]*\b{re.escape(fname)}\s*\(([^)]*)\)\s*\{{",
                    combined_impl,
                )
                if not def_m:
                    # Also allow fallback search across all workspace impl files in case implemented elsewhere
                    found_elsewhere = any(
                        fname in p.read_text(encoding="utf-8", errors="replace")
                        and re.search(
                            rf"\b{re.escape(fname)}\s*\([^)]*\)\s*\{{",
                            _strip_comments_and_strings_fast(p.read_text(encoding="utf-8", errors="replace")),
                        )
                        for p in all_impl_files
                        if p.is_file() and p not in impl_candidates
                    )
                    if not found_elsewhere:
                        diags.append(
                            Diagnostic(
                                file=rel,
                                line=line,
                                column=col,
                                severity=Severity.ERROR,
                                tool="objcpp-analyzer",
                                rule_id="cross-lang-missing-impl",
                                message=f"Declared extern \"C\" function '{fname}' has no matching definition in {impl_names} (or workspace implementation files).",
                                hint=f"Implement '{fname}' or remove the stale declaration from {rel}.",
                            )
                        )
                    continue
                def_pcount = _count_c_params(def_m.group(1)) or 0
                if def_pcount != decl_pcount:
                    diags.append(
                        Diagnostic(
                            file=rel,
                            line=line,
                            column=col,
                            severity=Severity.ERROR,
                            tool="objcpp-analyzer",
                            rule_id="cross-lang-param-count-mismatch",
                            message=(
                                f"Function '{fname}' declared with {decl_pcount} parameter(s) in {rel} "
                                f"but defined with {def_pcount} parameter(s) in {impl_names}."
                            ),
                        )
                    )

    return diags


def run_objcpp_compatibility_check(
    repo_root: pathlib.Path,
    project_paths: Optional[Sequence[pathlib.Path]] = None,
) -> CheckResult:
    """Runs target-aware Objective-C++ `@import` graph analysis & cross-language `extern "C"` checks."""
    t0 = time.perf_counter()
    diags: List[Diagnostic] = []

    if project_paths is None:
        candidates = [
            repo_root / "VoidLink.xcodeproj" / "project.pbxproj",
            repo_root / "moonlight-common" / "moonlight-common.xcodeproj" / "project.pbxproj",
        ]
        pbx_files = [p for p in candidates if p.is_file()]
        if not pbx_files:
            pbx_files = sorted(repo_root.glob("*.xcodeproj/project.pbxproj"))
    else:
        pbx_files = [p for p in project_paths if p.is_file()]

    if not pbx_files:
        return CheckResult(
            name="objcpp-compatibility",
            tool="objcpp-analyzer",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="No Xcode project.pbxproj found; skipped Objective-C++ compatibility analysis.",
            required=True,
        )

    header_index = _build_file_index(
        [p for p in (repo_root / "VoidLink", repo_root / "third_party", repo_root / "moonlight-common", repo_root / "libs") if p.is_dir()]
        or [repo_root]
    )
    parse_cache: Dict[pathlib.Path, HeaderParseCacheEntry] = {}
    resolve_cache: Dict[Tuple[pathlib.Path, str, bool, Optional[str], Optional[pathlib.Path]], Tuple[Optional[pathlib.Path], Optional[str]]] = {}

    total_targets = 0
    total_objcpp_units = 0
    unique_objcpp_paths: Set[pathlib.Path] = set()
    headers_from_cpp: Set[pathlib.Path] = set()
    headers_from_c_objc: Set[pathlib.Path] = set()
    all_impl_files: Set[pathlib.Path] = set()

    # Deduplicate `@import` diagnostics across identical (unit, target, offending_file, line)
    seen_at_import_keys: Set[Tuple[str, str, str, int]] = set()

    for pbx_path in pbx_files:
        targets = parse_xcode_targets(repo_root, pbx_path, file_index=header_index)
        for target in targets:
            total_targets += 1
            for entry in target.source_files:
                if entry.resolved_path and entry.resolved_path.is_file():
                    if entry.resolved_path.suffix.lower() in {".c", ".m", ".mm", ".cpp", ".cc", ".cxx"}:
                        all_impl_files.add(entry.resolved_path)

            objcpp_units = target.objcpp_units
            cpp_units = [e for e in target.cpp_or_objcpp_units if e.resolved_path and e.resolved_path.is_file()]
            c_objc_units = [e for e in target.c_or_objc_units if e.resolved_path and e.resolved_path.is_file()]

            # Track headers reachable from C/ObjC vs C++/ObjC++ units using a single shared BFS
            # per language group (O(V+E) instead of repeating full traversal per .m file).
            rep_cfg = target.configs[0] if target.configs else BuildConfigSettings(name="Default")
            rep_search_dirs = _resolve_header_search_dirs(target, rep_cfg)
            rep_swift_iface = _swift_interface_header_name(target, rep_cfg)
            rep_bridging = _bridging_header_path(target, rep_cfg)
            rep_pch = _prefix_header_path(target, rep_cfg)

            def _collect_reachable_headers(roots: Sequence[pathlib.Path]) -> Set[pathlib.Path]:
                seen: Set[pathlib.Path] = set()
                q: deque[pathlib.Path] = deque()
                for r in roots:
                    rr = r.resolve()
                    if rr not in seen:
                        seen.add(rr)
                        q.append(rr)
                if roots and rep_pch and rep_pch.is_file() and rep_pch not in seen:
                    seen.add(rep_pch)
                    q.append(rep_pch)
                while q:
                    cur = q.popleft()
                    parsed = _parse_header_directives(cur, parse_cache)
                    for inc_target, is_quoted, _ in parsed.includes:
                        rc_key = (cur.parent, inc_target, is_quoted, rep_swift_iface, rep_bridging)
                        if rc_key in resolve_cache:
                            nf, _ = resolve_cache[rc_key]
                        else:
                            nf, syn = _resolve_include_target(
                                cur_file=cur,
                                inc_target=inc_target,
                                is_quoted=is_quoted,
                                search_dirs=rep_search_dirs,
                                header_index=header_index,
                                swift_iface_name=rep_swift_iface,
                                bridging_header=rep_bridging,
                            )
                            resolve_cache[rc_key] = (nf, syn)
                        if nf is not None and nf not in seen:
                            seen.add(nf)
                            q.append(nf)
                return {p for p in seen if p.suffix.lower() in {".h", ".hpp", ".hh"}}

            headers_from_c_objc.update(_collect_reachable_headers([e.resolved_path for e in c_objc_units if e.resolved_path]))
            headers_from_cpp.update(_collect_reachable_headers([e.resolved_path for e in cpp_units if e.resolved_path]))

            # Check EVERY Objective-C++ compilation unit across EVERY Build Configuration of the target
            for unit in objcpp_units:
                if not unit.resolved_path or not unit.resolved_path.is_file():
                    continue
                total_objcpp_units += 1
                unique_objcpp_paths.add(unit.resolved_path)
                unit_rel = _rel(repo_root, unit.resolved_path)

                for cfg in target.configs:
                    if is_cxx_modules_enabled(cfg, unit.compiler_flags):
                        # Target/config/file explicitly enables `-fcxx-modules` with modules ON -> `@import` is legal.
                        continue

                    search_dirs = _resolve_header_search_dirs(target, cfg)
                    _, findings = _trace_at_imports_from_unit(
                        repo_root,
                        unit.resolved_path,
                        target,
                        cfg,
                        search_dirs,
                        header_index,
                        parse_cache,
                        resolve_cache,
                    )
                    for offending_file, mod_name, line, col, chain in findings:
                        off_rel = _rel(repo_root, offending_file)
                        dedup_key = (unit_rel, target.name, off_rel, line)
                        if dedup_key in seen_at_import_keys:
                            continue
                        seen_at_import_keys.add(dedup_key)
                        is_direct = offending_file == unit.resolved_path
                        chain_str = " -> ".join(chain)
                        diags.append(
                            Diagnostic(
                                file=unit_rel if is_direct else off_rel,
                                line=line,
                                column=col,
                                severity=Severity.ERROR,
                                tool="objcpp-analyzer",
                                rule_id="objcpp-at-import-without-cxx-modules",
                                message=(
                                    f"Objective-C++ unit '{unit_rel}' (target '{target.name}', config '{cfg.name}') "
                                    f"{'directly' if is_direct else 'transitively'} uses '@import {mod_name};' "
                                    f"while C++ modules (-fcxx-modules) are disabled. Include chain: {chain_str}."
                                ),
                                hint=(
                                    "Replace `@import` with `#import <Module/Header.h>`, break the transitive include "
                                    "(e.g. convert non-C++ Swift-bridging files from .mm to .m), or enable `-fcxx-modules` if appropriate."
                                ),
                            )
                        )

    # Cross-language extern "C" and declaration/implementation parity checks across workspace headers
    candidate_headers: Set[pathlib.Path] = set(headers_from_cpp & headers_from_c_objc)
    for h_list in header_index.values():
        for h in h_list:
            if h.suffix.lower() != ".h":
                continue
            if any(part in {"third_party", "moonlight-common", "libs"} for part in h.parts):
                continue
            try:
                raw_h = h.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            if 'extern "C"' in raw_h or h.with_suffix(".mm").is_file():
                candidate_headers.add(h.resolve())

    for hdr in sorted(candidate_headers):
        diags.extend(
            _check_header_extern_c_and_impl_parity(
                repo_root=repo_root,
                header_path=hdr,
                reached_from_cpp=(hdr in headers_from_cpp),
                reached_from_c_objc=(hdr in headers_from_c_objc),
                all_impl_files=sorted(all_impl_files),
            )
        )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    warn_count = sum(1 for d in diags if d.severity == Severity.WARNING)
    return CheckResult(
        name="objcpp-compatibility",
        tool="objcpp-analyzer",
        status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Audited {total_targets} Xcode target(s), {len(unique_objcpp_paths)} unique ObjC++ unit(s) "
            f"({total_objcpp_units} target build entry(ies)), and {len(candidate_headers)} cross-language header(s) "
            f"({err_count} error(s), {warn_count} warning(s))."
        ),
        required=True,
        checked_files=len(unique_objcpp_paths) + len(candidate_headers),
        diagnostics=diags,
        notes=[
            "Traces PCH, direct/indirect #import/#include, and <Module>-Swift.h -> Bridging-Header graphs per Target/Config/COMPILER_FLAGS.",
            "Respects legitimate -fmodules + -fcxx-modules configurations; verifies cross-language extern \"C\" linkage and C-ABI declaration/definition parity.",
        ],
    )
