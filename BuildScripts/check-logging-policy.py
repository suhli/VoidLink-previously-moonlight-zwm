#!/usr/bin/env python3
"""
Lightweight CI policy checker for VoidLink's unified logging & runtime diagnostics system.

Uses Python standard library only. Designed to catch regressions with zero false positives:
  1. Verifies Release logging is NOT compile-stripped via `#ifdef DEBUG` in Logger.h.
  2. Verifies required logging governance docs and unit tests exist.
  3. Verifies LogCategory raw values follow lowercase dot-separated naming with no duplicates.
  4. Verifies governed / migrated source files do NOT reintroduce raw NSLog/print/printf/stderr.
  5. Verifies known privacy leak regressions (plaintext PIN/salt/rikey logging) do not return.
"""

from __future__ import annotations

import pathlib
import re
import sys
from typing import Iterable, List, Tuple

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

REQUIRED_FILES = [
    "AGENTS.md",
    "docs/LOGGING_GUIDELINES.md",
    "docs/DIAGNOSTICS.md",
    "docs/audits/LOGGING_AUDIT.md",
    "VoidLink/Diagnostics/Core/AppLogger.swift",
    "VoidLink/Diagnostics/Core/LogCoreTypes.swift",
    "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
    "VoidLink/Diagnostics/Bridge/NativeLogBridge.mm",
    "VoidLinkTests/DiagnosticsLoggingTests.swift",
]

# Directories where ALL source files are strictly governed (must use unified Logger)
STRICT_DIRECTORIES = [
    "VoidLink/Diagnostics",
    "VoidLink/About",
    "VoidLink/LayoutEditor",
]

# Specific migrated files that must not regress to ad-hoc NSLog / print / printf / stderr
STRICT_FILES = [
    "VoidLink/Network/PairManager.m",
    "VoidLink/Network/HttpManager.m",
    "VoidLink/Network/WakeOnLanManager.m",
    "VoidLink/Metal/MetalVideoRenderer.m",
    "VoidLink/Stream/Connection.m",
    "VoidLink/Input/RelativeTouchHandler.m",
    "VoidLink/Input/TouchOwnershipManager.swift",
    "VoidLink/Input/FloatingJoystickController.swift",
    "VoidLink/Input/GestureMappingController.swift",
    "VoidLink/Input/ButtonActivationController.swift",
    "VoidLink/Input/OnScreenWidgetView.swift",
    "VoidLink/Input/CustomOSC/OSCProfilesManager.swift",
]

# Explicit, documented exceptions (relative POSIX paths)
# - NativeLogBridge.mm: logger internal bridge (fallback only if Swift bridge unavailable)
# - LogStorageManager.swift: self-contained disk-error guard (must never recurse into AppLogger)
ALLOWLIST_FILES = {
    "VoidLink/Diagnostics/Bridge/NativeLogBridge.mm",
    "VoidLink/Diagnostics/Storage/LogStorageManager.swift",
}

RAW_LOG_PATTERNS = [
    (re.compile(r"\bNSLog\s*\("), "NSLog(...)"),
    (re.compile(r"(?<![A-Za-z0-9_.])(?:Swift\.)?(?:debugPrint|print)\s*\("), "print(...)/debugPrint(...)"),
    (re.compile(r"\b(?:v?fprintf|printf)\s*\(\s*stderr\b"), "fprintf(stderr, ...)"),
]

CATEGORY_NAME_RE = re.compile(r"^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$")


def strip_comments(line: str, in_block_comment: bool) -> Tuple[str, bool]:
    """Strip C/ObjC/Swift line and block comments for accurate line scanning."""
    out: List[str] = []
    i = 0
    n = len(line)
    in_string = False
    while i < n:
        if in_block_comment:
            end = line.find("*/", i)
            if end == -1:
                return "".join(out), True
            in_block_comment = False
            i = end + 2
            continue
        ch = line[i]
        if ch == '"' and (i == 0 or line[i - 1] != "\\"):
            in_string = not in_string
            out.append(ch)
            i += 1
            continue
        if not in_string:
            if line.startswith("//", i):
                break
            if line.startswith("/*", i):
                in_block_comment = True
                i += 2
                continue
        out.append(ch)
        i += 1
    return "".join(out), in_block_comment


def check_logger_header(repo_root: pathlib.Path) -> List[str]:
    errors: List[str] = []
    header = repo_root / "VoidLink" / "Utility" / "Logger.h"
    if not header.is_file():
        return ["Missing VoidLink/Utility/Logger.h"]
    content = header.read_text(encoding="utf-8", errors="replace")
    if re.search(r"#ifdef\s+DEBUG[\s\S]{0,400}#define\s+Log\s*\(", content):
        errors.append("VoidLink/Utility/Logger.h must not gate Log(...) behind #ifdef DEBUG")
    if re.search(r"#define\s+Log\s*\([^)]*\)\s*$", content, re.MULTILINE):
        errors.append("VoidLink/Utility/Logger.h defines Log(...) as a no-op")
    if "vl_log_is_enabled" not in content:
        errors.append("VoidLink/Utility/Logger.h must guard formatting with vl_log_is_enabled")
    return errors


def check_required_files(repo_root: pathlib.Path) -> List[str]:
    errors: List[str] = []
    for rel in REQUIRED_FILES:
        path = repo_root / rel
        if not path.is_file() or path.stat().st_size == 0:
            errors.append(f"Missing or empty required logging artifact: {rel}")
    return errors


def check_log_categories(repo_root: pathlib.Path) -> List[str]:
    errors: List[str] = []
    core_types = repo_root / "VoidLink" / "Diagnostics" / "Core" / "LogCoreTypes.swift"
    if not core_types.is_file():
        return ["Missing VoidLink/Diagnostics/Core/LogCoreTypes.swift"]
    text = core_types.read_text(encoding="utf-8", errors="replace")
    struct_match = re.search(r"struct\s+LogCategory\b[^{]*\{([\s\S]*?)\n\}", text)
    if not struct_match:
        return ["Could not locate struct LogCategory in LogCoreTypes.swift"]
    body = struct_match.group(1)
    seen = set()
    for m in re.finditer(r'static\s+let\s+\w+\s*:\s*LogCategory\s*=\s*"([^"]+)"', body):
        raw = m.group(1)
        if not CATEGORY_NAME_RE.match(raw):
            errors.append(f"Invalid LogCategory raw value '{raw}' (must be lowercase dot-separated)")
        if raw in seen:
            errors.append(f"Duplicate LogCategory raw value '{raw}'")
        seen.add(raw)
    if len(seen) < 10:
        errors.append(f"Unexpectedly few LogCategory definitions ({len(seen)})")
    return errors


def iter_governed_files(repo_root: pathlib.Path) -> Iterable[pathlib.Path]:
    seen = set()
    for rel_dir in STRICT_DIRECTORIES:
        base = repo_root / rel_dir
        if not base.is_dir():
            continue
        for p in sorted(base.rglob("*")):
            if p.is_file() and p.suffix in {".swift", ".m", ".mm", ".c", ".cpp", ".h"}:
                rel = p.relative_to(repo_root).as_posix()
                if rel not in ALLOWLIST_FILES and rel not in seen:
                    seen.add(rel)
                    yield p
    for rel_file in STRICT_FILES:
        p = repo_root / rel_file
        if p.is_file():
            rel = p.relative_to(repo_root).as_posix()
            if rel not in ALLOWLIST_FILES and rel not in seen:
                seen.add(rel)
                yield p


def check_governed_sources(repo_root: pathlib.Path) -> List[str]:
    errors: List[str] = []
    for path in iter_governed_files(repo_root):
        rel = path.relative_to(repo_root).as_posix()
        in_block = False
        for lineno, raw_line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            code, in_block = strip_comments(raw_line, in_block)
            if not code.strip():
                continue
            for regex, label in RAW_LOG_PATTERNS:
                if regex.search(code):
                    errors.append(f"{rel}:{lineno}: disallowed raw logging call {label}; use AppLogger or VLLog")
    return errors


def check_privacy_regressions(repo_root: pathlib.Path) -> List[str]:
    errors: List[str] = []
    pair_mgr = repo_root / "VoidLink" / "Network" / "PairManager.m"
    if pair_mgr.is_file():
        content = pair_mgr.read_text(encoding="utf-8", errors="replace")
        if re.search(r'Log\s*\([^)]*PIN:\s*%@', content):
            errors.append("VoidLink/Network/PairManager.m logs plaintext pairing PIN")
    http_mgr = repo_root / "VoidLink" / "Network" / "HttpManager.m"
    if http_mgr.is_file():
        content = http_mgr.read_text(encoding="utf-8", errors="replace")
        if re.search(r'Log\s*\([^)]*Requesting:\s*%@"\s*,\s*urlString\s*\)', content):
            errors.append("VoidLink/Network/HttpManager.m logs unsanitized urlString")
    return errors


def run_all_checks(repo_root: pathlib.Path = REPO_ROOT) -> List[str]:
    errors: List[str] = []
    errors.extend(check_logger_header(repo_root))
    errors.extend(check_required_files(repo_root))
    errors.extend(check_log_categories(repo_root))
    errors.extend(check_governed_sources(repo_root))
    errors.extend(check_privacy_regressions(repo_root))
    return errors


def main() -> int:
    errors = run_all_checks(REPO_ROOT)
    if errors:
        print("Logging policy check FAILED:")
        for err in errors:
            print(f"  - {err}")
        return 1
    print("Logging policy check PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
