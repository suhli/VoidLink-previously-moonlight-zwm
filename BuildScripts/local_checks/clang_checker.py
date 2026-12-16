"""LLVM/Clang -fsyntax-only checker for SDK-free C/C++ headers and sources."""

from __future__ import annotations

import pathlib
import re
import subprocess
import time
from typing import List, Tuple

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .tool_registry import ToolInfo

CLANG_DIAG_RE = re.compile(
    r"^(?P<file>.+?):(?P<line>\d+):(?P<col>\d+):\s*(?P<kind>fatal error|error|warning):\s*(?P<msg>.+)$"
)


def _rel_display(repo_root: pathlib.Path, raw_file: str) -> str:
    try:
        return pathlib.Path(raw_file).resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return raw_file.replace("\\", "/")


def _sdk_free_c_targets(repo_root: pathlib.Path) -> List[Tuple[pathlib.Path, List[str]]]:
    """Returns SDK-free C/C++ headers and source files that Clang can compile-check cleanly."""
    targets: List[Tuple[pathlib.Path, List[str]]] = []

    bridge_h = repo_root / "VoidLink" / "Diagnostics" / "Bridge" / "NativeLogBridge.h"
    if bridge_h.is_file():
        # Verify both C11 and C++17 ABI cleanliness of the native logging bridge header.
        targets.append((bridge_h, ["-x", "c", "-std=c11", "-Wall", "-Wextra", "-Wno-pragma-once-outside-header"]))
        targets.append((bridge_h, ["-x", "c++", "-std=c++17", "-Wall", "-Wextra", "-Wno-pragma-once-outside-header"]))

    limelight_h = repo_root / "moonlight-common" / "moonlight-common-c" / "src" / "Limelight.h"
    opus_inc = repo_root / "libs" / "opus" / "include"
    opus_nested_inc = opus_inc / "opus"
    if limelight_h.is_file():
        flags = ["-x", "c", "-std=c11", "-Wno-pragma-once-outside-header"]
        if opus_nested_inc.is_dir():
            flags.append(f"-I{opus_nested_inc}")
        if opus_inc.is_dir():
            flags.append(f"-I{opus_inc}")
        targets.append((limelight_h, flags))

    haptics_inc = repo_root / "third_party" / "moonlight-audio-haptics" / "include"
    haptics_src = repo_root / "third_party" / "moonlight-audio-haptics" / "src"
    if haptics_inc.is_dir():
        for h in sorted((haptics_inc / "moonlight_haptics").glob("*.h")):
            targets.append((h, ["-x", "c", "-std=c11", "-Wno-pragma-once-outside-header", f"-I{haptics_inc}"]))
    if haptics_src.is_dir() and haptics_inc.is_dir():
        for c_file in sorted(haptics_src.glob("*.c")):
            targets.append((c_file, ["-x", "c", "-std=c11", f"-I{haptics_inc}", f"-I{haptics_src}"]))

    return targets


def run_clang_syntax_check(
    repo_root: pathlib.Path,
    clang_info: ToolInfo,
    timeout_sec: int = 60,
) -> Tuple[CheckResult, CheckResult]:
    """Runs real Clang -fsyntax-only on SDK-free C/C++ targets and reports Apple-SDK ObjC boundary explicitly."""
    t0 = time.perf_counter()
    objc_files = [
        p for p in sorted((repo_root / "VoidLink").rglob("*"))
        if p.is_file() and p.suffix.lower() in {".m", ".mm"} and "ThirdParty" not in p.parts
    ]

    objc_boundary = CheckResult(
        name="objc-apple-sdk-compile",
        tool="clang",
        status=CheckStatus.UNSUPPORTED,
        duration_sec=0.0,
        summary=(
            f"Full Objective-C/ObjC++ compilation ({len(objc_files)} file(s)) requires Apple iOS SDK "
            "(UIKit/Foundation/Metal/CoreData/AVFoundation) and is verified on macOS CI."
        ),
        required=False,
        checked_files=0,
        notes=[
            "Non-SDK Objective-C symbol, enum, bridging-header, and selector consistency are still enforced by project checks."
        ],
    )

    if not clang_info.available or not clang_info.path:
        return (
            CheckResult(
                name="clang-c-syntax",
                tool="clang",
                status=CheckStatus.UNAVAILABLE,
                duration_sec=time.perf_counter() - t0,
                summary="Clang is not installed; cannot run C/C++ -fsyntax-only checks.",
                required=True,
                notes=[clang_info.notes or "Install LLVM/Clang or Swift Toolchain."],
            ),
            objc_boundary,
        )

    targets = _sdk_free_c_targets(repo_root)
    if not targets:
        return (
            CheckResult(
                name="clang-c-syntax",
                tool="clang",
                status=CheckStatus.SKIPPED,
                duration_sec=time.perf_counter() - t0,
                summary="No SDK-free C/C++ targets discovered.",
                required=True,
            ),
            objc_boundary,
        )

    diags: List[Diagnostic] = []
    for path, extra_flags in targets:
        cmd = [clang_info.path, "-fsyntax-only"] + extra_flags + [str(path)]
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
            diags.append(
                Diagnostic(
                    file=_rel_display(repo_root, str(path)),
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="clang",
                    rule_id="clang-timeout",
                    message=f"clang -fsyntax-only timed out after {timeout_sec}s.",
                )
            )
            continue

        output = "\n".join(part for part in (proc.stdout, proc.stderr) if part)
        parsed_any = False
        for raw in output.splitlines():
            m = CLANG_DIAG_RE.match(raw.strip())
            if not m:
                continue
            parsed_any = True
            kind = m.group("kind")
            sev = Severity.ERROR if "error" in kind else Severity.WARNING
            diags.append(
                Diagnostic(
                    file=_rel_display(repo_root, m.group("file")),
                    line=int(m.group("line")),
                    column=int(m.group("col")),
                    severity=sev,
                    tool="clang",
                    rule_id="clang-syntax",
                    message=m.group("msg").strip(),
                )
            )
        if proc.returncode != 0 and not parsed_any:
            diags.append(
                Diagnostic(
                    file=_rel_display(repo_root, str(path)),
                    line=0,
                    column=0,
                    severity=Severity.ERROR,
                    tool="clang",
                    rule_id="clang-syntax-failed",
                    message=f"clang exited with code {proc.returncode}: {output.strip()[:260]}",
                )
            )

    elapsed = time.perf_counter() - t0
    err_count = sum(1 for d in diags if d.severity == Severity.ERROR)
    warn_count = sum(1 for d in diags if d.severity == Severity.WARNING)
    return (
        CheckResult(
            name="clang-c-syntax",
            tool=clang_info.version or "clang",
            status=CheckStatus.FAIL if err_count > 0 else CheckStatus.PASS,
            duration_sec=elapsed,
            summary=f"Checked {len(targets)} SDK-free C/C++ translation unit(s) ({err_count} error(s), {warn_count} warning(s)).",
            required=True,
            checked_files=len(targets),
            diagnostics=diags,
            notes=[
                "Verifies C11/C++17 syntax, typedefs, enums, and header self-containment for NativeLogBridge.h, Limelight.h, and moonlight-audio-haptics."
            ],
        ),
        objc_boundary,
    )
