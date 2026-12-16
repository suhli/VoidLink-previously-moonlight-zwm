"""ast-grep AST rule runner for Swift, C, and C++ first-party sources."""

from __future__ import annotations

import json
import pathlib
import subprocess
import time
from typing import List, Optional

from .diagnostics import CheckResult, CheckStatus, Diagnostic, Severity
from .tool_registry import ToolInfo

CONFIG_REL = pathlib.Path("BuildScripts") / "local_checks" / "sgconfig.yml"


def _rel_display(repo_root: pathlib.Path, raw_file: str) -> str:
    try:
        return pathlib.Path(raw_file).resolve().relative_to(repo_root.resolve()).as_posix()
    except Exception:
        return raw_file.replace("\\", "/")


def run_ast_grep(
    repo_root: pathlib.Path,
    target_paths: List[pathlib.Path],
    ast_grep_info: ToolInfo,
    config_path: Optional[pathlib.Path] = None,
    timeout_sec: int = 60,
) -> CheckResult:
    t0 = time.perf_counter()
    if not ast_grep_info.available or not ast_grep_info.path:
        return CheckResult(
            name="ast-grep-rules",
            tool="ast-grep",
            status=CheckStatus.UNAVAILABLE,
            duration_sec=time.perf_counter() - t0,
            summary="ast-grep is not installed; cannot execute AST rules.",
            required=True,
            notes=[ast_grep_info.notes or "Run `python BuildScripts/setup-local-tools.py`."],
        )

    cfg = config_path or (repo_root / CONFIG_REL)
    if not cfg.is_file():
        return CheckResult(
            name="ast-grep-rules",
            tool="ast-grep",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"Missing ast-grep config: {cfg}",
            required=True,
        )

    # Filter out ThirdParty and non-existent paths; ast-grep supports Swift, C, C++ (not Objective-C .m/.mm).
    eligible = [
        p for p in target_paths
        if p.is_file()
        and p.suffix.lower() in {".swift", ".c", ".cc", ".cpp", ".cxx", ".h", ".hpp"}
        and "ThirdParty" not in p.parts
    ]
    if not eligible:
        return CheckResult(
            name="ast-grep-rules",
            tool="ast-grep",
            status=CheckStatus.SKIPPED,
            duration_sec=time.perf_counter() - t0,
            summary="No Swift/C/C++ files in scope for ast-grep.",
            required=True,
            checked_files=0,
        )

    cmd = [ast_grep_info.path, "scan", "-c", str(cfg), "--json=stream"] + [str(p) for p in eligible]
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
            name="ast-grep-rules",
            tool="ast-grep",
            status=CheckStatus.FAIL,
            duration_sec=time.perf_counter() - t0,
            summary=f"ast-grep scan timed out after {timeout_sec}s.",
            required=True,
            checked_files=len(eligible),
        )

    diags: List[Diagnostic] = []
    for line in (proc.stdout or "").splitlines():
        line = line.strip()
        if not line or not line.startswith("{"):
            continue
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        sev_raw = str(item.get("severity", "warning")).lower()
        sev = Severity.ERROR if sev_raw == "error" else (Severity.WARNING if sev_raw == "warning" else Severity.INFO)
        start = item.get("range", {}).get("start", {})
        diags.append(
            Diagnostic(
                file=_rel_display(repo_root, str(item.get("file", ""))),
                line=int(start.get("line", 0)) + 1,
                column=int(start.get("column", 0)) + 1,
                severity=sev,
                tool="ast-grep",
                rule_id=str(item.get("ruleId", "ast-grep")),
                message=str(item.get("message", "")).strip(),
                hint=item.get("note"),
            )
        )

    elapsed = time.perf_counter() - t0
    if proc.returncode not in (0, 1) and not diags:
        diags.append(
            Diagnostic(
                file=str(cfg),
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="ast-grep",
                rule_id="ast-grep-runtime-error",
                message=(proc.stderr or f"ast-grep exited with code {proc.returncode}").strip()[:300],
            )
        )

    has_err = any(d.severity == Severity.ERROR for d in diags)
    return CheckResult(
        name="ast-grep-rules",
        tool=ast_grep_info.version or "ast-grep",
        status=CheckStatus.FAIL if has_err else CheckStatus.PASS,
        duration_sec=elapsed,
        summary=(
            f"Scanned {len(eligible)} Swift/C/C++ file(s) with AST rules "
            f"({len([d for d in diags if d.severity == Severity.ERROR])} error(s), "
            f"{len([d for d in diags if d.severity == Severity.WARNING])} warning(s))."
        ),
        required=True,
        checked_files=len(eligible),
        diagnostics=diags,
        notes=[
            "ast-grep 0.51.x supports Swift/C/C++ ASTs; Objective-C (.m/.mm) is checked separately by project & Clang analyzers."
        ],
    )
