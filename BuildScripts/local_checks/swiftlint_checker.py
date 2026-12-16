"""Optional correctness-focused SwiftLint checker (SwiftSyntax rules, no SourceKit)."""

from __future__ import annotations

import json
import pathlib
import subprocess
import time
from typing import List

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .tool_registry import ToolInfo

CONFIG_REL = pathlib.Path("BuildScripts") / "local_checks" / "swiftlint.local.yml"


def _rel_display(repo_root: pathlib.Path, raw_file: str) -> str:
    try:
        return pathlib.Path(raw_file).resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return raw_file.replace("\\", "/")


def run_swiftlint(
    repo_root: pathlib.Path,
    swift_files: List[pathlib.Path],
    swiftlint_info: ToolInfo,
    timeout_sec: int = 90,
) -> CheckResult:
    t0 = time.perf_counter()
    if not swiftlint_info.available or not swiftlint_info.path:
        return CheckResult(
            name="swiftlint-correctness",
            tool="swiftlint",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="SwiftLint is not installed (optional; install via `python BuildScripts/setup-local-tools.py --tools swiftlint`).",
            required=False,
        )

    cfg = repo_root / CONFIG_REL
    if not cfg.is_file():
        return CheckResult(
            name="swiftlint-correctness",
            tool="swiftlint",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"Missing SwiftLint config: {cfg}",
            required=False,
        )

    if not swift_files:
        return CheckResult(
            name="swiftlint-correctness",
            tool="swiftlint",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="No Swift files in current scope.",
            required=False,
            checked_files=0,
        )

    cmd = [
        swiftlint_info.path,
        "lint",
        "--config",
        str(cfg),
        "--reporter",
        "json",
        "--quiet",
    ] + [str(p) for p in swift_files]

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
            name="swiftlint-correctness",
            tool="swiftlint",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"SwiftLint timed out after {timeout_sec}s.",
            required=False,
            checked_files=len(swift_files),
        )

    diags: List[Diagnostic] = []
    raw_out = (proc.stdout or "").strip()
    if raw_out.startswith("["):
        try:
            items = json.loads(raw_out)
            for item in items:
                sev_str = str(item.get("severity", "Warning")).lower()
                sev = Severity.ERROR if sev_str == "error" else Severity.WARNING
                diags.append(
                    Diagnostic(
                        file=_rel_display(repo_root, str(item.get("file", ""))),
                        line=int(item.get("line") or 0),
                        column=int(item.get("character") or 0),
                        severity=sev,
                        tool="swiftlint",
                        rule_id=str(item.get("rule_id", "swiftlint")),
                        message=str(item.get("reason", "")).strip(),
                    )
                )
        except json.JSONDecodeError:
            pass

    elapsed = time.perf_counter() - t0
    has_err = any(d.severity == Severity.ERROR for d in diags)
    return CheckResult(
        name="swiftlint-correctness",
        tool=swiftlint_info.version or "swiftlint",
        status=CheckStatus.FAIL if has_err else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Linted {len(swift_files)} Swift file(s) with SwiftSyntax-only correctness rules "
            f"({len([d for d in diags if d.severity == Severity.ERROR])} error(s), "
            f"{len([d for d in diags if d.severity == Severity.WARNING])} warning(s))."
        ),
        required=False,
        checked_files=len(swift_files),
        diagnostics=diags,
        notes=[
            "Uses SwiftSyntax-only rules (no SourceKit / Apple SDK analyzer rules)."
        ],
    )
