"""Optional xcross integration (Deep mode) with strict Apple SDK SLA compliance."""

from __future__ import annotations

import pathlib
import subprocess
import time

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .tool_registry import discover_xcross


def run_xcross_check(repo_root: pathlib.Path, timeout_sec: int = 60) -> CheckResult:
    """Runs read-only `xcross swift doctor` ONLY when xcross and a user-provided Darwin SDK exist."""
    t0 = time.perf_counter()
    xcross_info, darwin_sdk = discover_xcross()

    if not xcross_info.available or not xcross_info.path:
        return CheckResult(
            name="xcross-darwin-semantic",
            tool="xcross",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="xcross not installed (optional; requires legally obtained Xcode.xip Darwin SDK).",
            required=False,
            notes=[
                "Per Apple Xcode SLA, Apple SDKs are not downloaded or bundled automatically.",
                "Even with xcross + Darwin SDK, VoidLink's .xcdatamodeld (Core Data momc), .metal shaders, .storyboard UI, Run Script phases, and VoidLinkTests remain unsupported off macOS.",
            ],
        )

    if not darwin_sdk:
        return CheckResult(
            name="xcross-darwin-semantic",
            tool=xcross_info.version or "xcross",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="xcross is installed, but no Darwin Swift SDK bundle is configured.",
            required=False,
            notes=[
                "Darwin SDK installation (`xcross sdk install <Xcode.xip>`) is strictly user-managed in compliance with Apple licensing.",
            ],
        )

    cmd = [xcross_info.path, "swift", "doctor", "--project", str(repo_root / "VoidLink.xcodeproj"), "--scheme", "VoidLink"]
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
            name="xcross-darwin-semantic",
            tool=xcross_info.version or "xcross",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"xcross swift doctor timed out after {timeout_sec}s.",
            required=False,
        )

    output = "\n".join(part for part in (proc.stdout, proc.stderr) if part).strip()
    diags = []
    if proc.returncode != 0:
        diags.append(
            Diagnostic(
                file="VoidLink.xcodeproj",
                line=0,
                column=0,
                severity=Severity.WARNING,
                tool="xcross",
                rule_id="xcross-swift-doctor",
                message=output[:400] if output else f"xcross swift doctor exited with code {proc.returncode}",
            )
        )

    return CheckResult(
        name="xcross-darwin-semantic",
        tool=xcross_info.version or "xcross",
        status=CheckStatus.PASS if proc.returncode == 0 else CheckStatus.FAIL,
        duration_sec=time.perf_counter() - t0,
        summary=(
            "xcross swift doctor passed against user-configured Darwin SDK."
            if proc.returncode == 0
            else f"xcross swift doctor reported issues (exit {proc.returncode})."
        ),
        required=False,
        diagnostics=diags,
        notes=[
            "xcross still skips VoidLink's .xcdatamodeld (momc), .metal shaders, non-launch storyboards, Run Script phases, and XCTest targets."
        ],
    )
