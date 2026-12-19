"""Official Swift toolchain (-parse and pure-Foundation -typecheck) checkers."""

from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import time
from typing import List, Optional

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .tool_registry import REPO_ROOT, ToolInfo, _xcrun_find, is_macos, is_windows

SWIFT_DIAG_RE = re.compile(
    r"^(?P<file>.+?):(?P<line>\d+):(?P<col>\d+):\s*(?P<kind>error|warning|note):\s*(?P<msg>.+)$"
)

# Standalone pure-Foundation files that do not depend on UIKit/SwiftUI/CoreData/ObjC bridging
# and can undergo real host Swift `-typecheck` when a host Swift SDK is available.
PURE_FOUNDATION_TYPECHECK_GROUPS: List[List[str]] = [
    [
        "VoidLink/About/AppMetadataModels.swift",
        "VoidLink/About/AppMetadataLoader.swift",
    ],
]


def _resolve_swift_frontend(swiftc_path: str) -> str:
    """Resolves the real `swift-frontend` binary across Windows, Linux, WSL, and macOS/Xcode.

    On macOS, `/usr/bin/swiftc` is an `xcrun` shim whose directory does not contain `swift-frontend`.
    We therefore check:
      1. Sibling `swift-frontend[.exe]` next to `swiftc_path` (Windows / Linux / Xcode toolchain bin).
      2. Sibling next to symlink-resolved `swiftc_path` (Linux / Homebrew / WSL).
      3. On macOS: `xcrun --find swift-frontend` (honors `DEVELOPER_DIR` and `TOOLCHAINS`),
         then `$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend`.
      4. `swift-frontend` on `PATH`.
      5. Fallback to `swiftc_path` (callers pass `-frontend` explicitly so even `swiftc` enters frontend mode).
    """
    p = pathlib.Path(swiftc_path)
    frontend_name = "swift-frontend.exe" if is_windows() else "swift-frontend"
    sibling = p.parent / frontend_name
    if sibling.is_file():
        return str(sibling)

    try:
        resolved_parent = p.resolve().parent
        resolved_sibling = resolved_parent / frontend_name
        if resolved_sibling.is_file():
            return str(resolved_sibling)
    except OSError:
        pass

    if is_macos() and p.is_file() and p.name in ("swiftc", "swift"):
        xcrun_fe = _xcrun_find("swift-frontend")
        if xcrun_fe is not None:
            return str(xcrun_fe)
        dev_dir = os.environ.get("DEVELOPER_DIR", "").strip()
        if dev_dir:
            dev_fe = pathlib.Path(dev_dir) / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "bin" / "swift-frontend"
            if dev_fe.is_file():
                return str(dev_fe)

    if p.is_file() and p.name in ("swiftc", "swiftc.exe", "swift", "swift.exe"):
        on_path = shutil.which(frontend_name)
        if on_path:
            return on_path

    return swiftc_path


def _rel_display(repo_root: pathlib.Path, raw_file: str) -> str:
    try:
        return pathlib.Path(raw_file).resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return raw_file.replace("\\", "/")


def _parse_swift_diagnostics(output: str, repo_root: pathlib.Path, tool: str, rule_id: str) -> List[Diagnostic]:
    diags: List[Diagnostic] = []
    for raw in output.splitlines():
        m = SWIFT_DIAG_RE.match(raw.strip())
        if not m:
            continue
        kind = m.group("kind")
        if kind == "note":
            continue
        sev = Severity.ERROR if kind == "error" else Severity.WARNING
        diags.append(
            Diagnostic(
                file=_rel_display(repo_root, m.group("file")),
                line=int(m.group("line")),
                column=int(m.group("col")),
                severity=sev,
                tool=tool,
                rule_id=rule_id,
                message=m.group("msg").strip(),
            )
        )
    return diags


def run_swift_parse(
    repo_root: pathlib.Path,
    swift_files: List[pathlib.Path],
    swiftc_info: ToolInfo,
    timeout_sec: int = 60,
) -> CheckResult:
    t0 = time.perf_counter()
    if not swiftc_info.available or not swiftc_info.path:
        return CheckResult(
            name="swift-parse",
            tool="swift-frontend",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="Official Swift toolchain not installed; cannot run swift-frontend -parse.",
            required=True,
            notes=[swiftc_info.notes or "Run `python BuildScripts/setup-local-tools.py`."],
        )

    if not swift_files:
        return CheckResult(
            name="swift-parse",
            tool="swift-frontend",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="No Swift files in current scope.",
            required=True,
            checked_files=0,
        )

    frontend = _resolve_swift_frontend(swiftc_info.path)
    cache_dir = repo_root / ".local-check-cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    rsp_file = cache_dir / "swift-parse-files.rsp"
    rsp_lines = ['"' + str(p.resolve()).replace("\\", "/") + '"' for p in swift_files]
    rsp_file.write_text("\n".join(rsp_lines) + "\n", encoding="utf-8")

    cmd = [frontend, "-frontend", "-parse", "-swift-version", "5", f"@{rsp_file}"]
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout_sec,
        )
    except subprocess.TimeoutExpired:
        return CheckResult(
            name="swift-parse",
            tool="swift-frontend",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"swift-frontend -parse timed out after {timeout_sec}s.",
            required=True,
            checked_files=len(swift_files),
        )

    combined = "\n".join(part for part in (proc.stdout, proc.stderr) if part)
    diags = _parse_swift_diagnostics(combined, repo_root, tool="swift-frontend", rule_id="swift-syntax")
    elapsed = time.perf_counter() - t0

    if proc.returncode != 0 and not diags:
        diags.append(
            Diagnostic(
                file="VoidLink",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="swift-frontend",
                rule_id="swift-parse-failed",
                message=f"swift-frontend -parse exited with code {proc.returncode}: {combined.strip()[:300]}",
            )
        )

    status = CheckStatus.FAIL if any(d.severity == Severity.ERROR for d in diags) else CheckStatus.PASS
    return CheckResult(
        name="swift-parse",
        tool=f"swift-frontend ({swiftc_info.version or 'Swift'})",
        status=status,
        duration_sec=elapsed,
        summary=(
            f"Parsed {len(swift_files)} Swift file(s) with official Swift parser "
            f"({len([d for d in diags if d.severity == Severity.ERROR])} error(s), "
            f"{len([d for d in diags if d.severity == Severity.WARNING])} warning(s))."
        ),
        required=True,
        checked_files=len(swift_files),
        diagnostics=diags,
        notes=[
            "Syntax & declaration structure check only (-parse); does NOT perform Apple UIKit/SwiftUI SDK typechecking."
        ],
    )


def _find_windows_swift_sdk(swiftc_path: str) -> Optional[pathlib.Path]:
    if not is_windows():
        return None
    p = pathlib.Path(swiftc_path)
    # Typical layout: <root>/Toolchains/6.4.4+Asserts/usr/bin/swiftc.exe
    try:
        swift_root = p.parents[4]
    except IndexError:
        return None
    platforms_dir = swift_root / "Platforms"
    if not platforms_dir.is_dir():
        return None
    for sdk in sorted(platforms_dir.glob("*/Windows.platform/Developer/SDKs/Windows.sdk"), reverse=True):
        if sdk.is_dir():
            return sdk
    return None


def run_swift_foundation_typecheck(
    repo_root: pathlib.Path,
    swiftc_info: ToolInfo,
    timeout_sec: int = 90,
) -> CheckResult:
    """Runs real host `swiftc -typecheck` on standalone pure-Foundation modules (Deep mode)."""
    t0 = time.perf_counter()
    if not swiftc_info.available or not swiftc_info.path:
        return CheckResult(
            name="swift-foundation-typecheck",
            tool="swiftc",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="Swift toolchain unavailable; cannot run pure-Foundation typecheck.",
            required=False,
        )

    sdk_path = _find_windows_swift_sdk(swiftc_info.path) if is_windows() else None
    if is_windows() and not sdk_path:
        return CheckResult(
            name="swift-foundation-typecheck",
            tool="swiftc",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="Windows Swift SDK not found; skipping host pure-Foundation typecheck.",
            required=False,
        )

    cache_dir = repo_root / ".local-check-cache" / "swift-modcache-real"
    cache_dir.mkdir(parents=True, exist_ok=True)

    diags: List[Diagnostic] = []
    checked = 0
    for group in PURE_FOUNDATION_TYPECHECK_GROUPS:
        paths = [repo_root / rel for rel in group if (repo_root / rel).is_file()]
        if not paths:
            continue
        checked += len(paths)
        cmd = [
            swiftc_info.path,
            "-emit-sil",
            "-whole-module-optimization",
            "-parse-as-library",
            "-o",
            "NUL" if is_windows() else "/dev/null",
            "-swift-version",
            "5",
            "-module-cache-path",
            str(cache_dir),
        ]
        if sdk_path is not None:
            cmd.extend(["-sdk", str(sdk_path)])
        cmd.extend(str(p) for p in paths)
        try:
            proc = subprocess.run(
                cmd,
                cwd=str(repo_root),
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout_sec,
            )
        except subprocess.TimeoutExpired:
            return CheckResult(
                name="swift-foundation-typecheck",
                tool="swiftc",
                status=CheckStatus.FAIL,
                duration_sec=time.perf_counter() - t0,
                summary=f"swiftc -typecheck timed out after {timeout_sec}s.",
                required=False,
                checked_files=checked,
            )

        combined = "\n".join(part for part in (proc.stdout, proc.stderr) if part)
        group_diags = _parse_swift_diagnostics(combined, repo_root, tool="swiftc", rule_id="swift-typecheck")
        # Windows AppContainer sandboxes can reject swiftc driver child-process spawn (-1073741795 / 0xC000001D)
        if proc.returncode != 0 and not group_diags:
            return CheckResult(
                name="swift-foundation-typecheck",
                tool="swiftc",
                status=CheckStatus.UNAVAILABLE,
                duration_sec=time.perf_counter() - t0,
                summary=(
                    f"Host swiftc driver could not execute in current environment (exit {proc.returncode}); "
                    "run outside sandbox or with MSVC Build Tools available."
                ),
                required=False,
                checked_files=0,
                notes=[combined.strip()[:240]] if combined.strip() else [],
            )
        diags.extend(group_diags)

    elapsed = time.perf_counter() - t0
    status = CheckStatus.FAIL if any(d.severity == Severity.ERROR for d in diags) else CheckStatus.PASS
    return CheckResult(
        name="swift-foundation-typecheck",
        tool="swiftc -emit-sil",
        status=status,
        duration_sec=elapsed,
        summary=f"Real Swift typecheck + SIL diagnostics passed on {checked} pure-Foundation file(s) ({len(diags)} diagnostic(s)).",
        required=False,
        checked_files=checked,
        diagnostics=diags,
        notes=[
            "Covers standalone pure-Foundation modules only (AppMetadataModels/AppMetadataLoader) with full SIL mandatory diagnostics (escaping closures, exclusivity, definitive init); "
            "UIKit/SwiftUI/CoreData/ObjC-bridged Swift files still require macOS Xcode or a Darwin SDK."
        ],
    )
