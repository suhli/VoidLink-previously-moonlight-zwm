"""Unified diagnostic, check status, and reporting models for local validation."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from enum import Enum
import json
from typing import Any, Dict, List, Optional


class Severity(str, Enum):
    ERROR = "ERROR"
    WARNING = "WARNING"
    INFO = "INFO"


class CheckStatus(str, Enum):
    PASS = "PASS"
    FAIL = "FAIL"
    SKIPPED = "SKIPPED"
    UNAVAILABLE = "UNAVAILABLE"
    UNSUPPORTED = "UNSUPPORTED"


@dataclass
class Diagnostic:
    file: str
    line: int
    column: int
    severity: Severity
    tool: str
    rule_id: str
    message: str
    hint: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "file": self.file,
            "line": self.line,
            "column": self.column,
            "severity": self.severity.value,
            "tool": self.tool,
            "rule_id": self.rule_id,
            "message": self.message,
            "hint": self.hint,
        }

    def format_text(self) -> str:
        loc = f"{self.file}:{self.line}:{self.column}" if self.line > 0 else self.file
        base = f"[{self.severity.value}] {loc} ({self.tool}/{self.rule_id}): {self.message}"
        if self.hint:
            return f"{base}\n    hint: {self.hint}"
        return base


@dataclass
class CheckResult:
    name: str
    tool: str
    status: CheckStatus
    duration_sec: float
    summary: str
    required: bool = True
    scope: str = "all"
    checked_files: int = 0
    diagnostics: List[Diagnostic] = field(default_factory=list)
    notes: List[str] = field(default_factory=list)

    @property
    def error_count(self) -> int:
        return sum(1 for d in self.diagnostics if d.severity == Severity.ERROR)

    @property
    def warning_count(self) -> int:
        return sum(1 for d in self.diagnostics if d.severity == Severity.WARNING)

    @property
    def info_count(self) -> int:
        return sum(1 for d in self.diagnostics if d.severity == Severity.INFO)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "name": self.name,
            "tool": self.tool,
            "status": self.status.value,
            "required": self.required,
            "duration_sec": round(self.duration_sec, 3),
            "scope": self.scope,
            "checked_files": self.checked_files,
            "summary": self.summary,
            "error_count": self.error_count,
            "warning_count": self.warning_count,
            "info_count": self.info_count,
            "notes": self.notes,
            "diagnostics": [d.to_dict() for d in self.diagnostics],
        }


@dataclass
class ValidationReport:
    mode: str
    host_os: str
    scope_description: str
    total_duration_sec: float
    results: List[CheckResult]
    exit_code: int
    environment_incomplete: bool = False
    unsupported_areas: List[str] = field(default_factory=list)

    @property
    def total_errors(self) -> int:
        return sum(r.error_count for r in self.results)

    @property
    def total_warnings(self) -> int:
        return sum(r.warning_count for r in self.results)

    def counts_by_status(self) -> Dict[str, int]:
        counts = {s.value: 0 for s in CheckStatus}
        for r in self.results:
            counts[r.status.value] += 1
        return counts

    def to_json(self) -> str:
        payload = {
            "mode": self.mode,
            "host_os": self.host_os,
            "scope_description": self.scope_description,
            "total_duration_sec": round(self.total_duration_sec, 3),
            "exit_code": self.exit_code,
            "environment_incomplete": self.environment_incomplete,
            "status_counts": self.counts_by_status(),
            "total_errors": self.total_errors,
            "total_warnings": self.total_warnings,
            "unsupported_areas": self.unsupported_areas,
            "results": [r.to_dict() for r in self.results],
        }
        return json.dumps(payload, indent=2, ensure_ascii=False)

    def format_text(self, max_diagnostics_per_check: int = 50) -> str:
        lines: List[str] = []
        lines.append(f"=== VoidLink Local Validation ({self.mode}) ===")
        lines.append(f"Host: {self.host_os}")
        lines.append(f"Scope: {self.scope_description}")
        lines.append("")

        for r in self.results:
            req_tag = "" if r.required else " [optional]"
            lines.append(
                f"  [{r.status.value:<11}] {r.name:<30} ({r.tool}, {r.duration_sec:.2f}s){req_tag} — {r.summary}"
            )
            for note in r.notes:
                lines.append(f"      note: {note}")

        all_diags = [
            (r.name, d)
            for r in self.results
            for d in r.diagnostics
        ]
        if all_diags:
            lines.append("")
            lines.append("=== Diagnostics ===")
            for r in self.results:
                if not r.diagnostics:
                    continue
                shown = r.diagnostics[:max_diagnostics_per_check]
                for d in shown:
                    lines.append(d.format_text())
                omitted = len(r.diagnostics) - len(shown)
                if omitted > 0:
                    lines.append(
                        f"  ... ({omitted} more diagnostic(s) omitted from {r.name}; use --json or --verbose for full list)"
                    )

        counts = self.counts_by_status()
        lines.append("")
        lines.append("=== Summary ===")
        lines.append(
            "Checks: "
            + ", ".join(f"{k}={v}" for k, v in counts.items() if v > 0 or k in ("PASS", "FAIL"))
        )
        lines.append(
            f"Diagnostics: {self.total_errors} error(s), {self.total_warnings} warning(s) | Total time: {self.total_duration_sec:.2f}s"
        )
        if self.environment_incomplete:
            lines.append(
                "Environment status: INCOMPLETE (one or more required local tools are missing; run `python BuildScripts/setup-local-tools.py`)."
            )
        if self.unsupported_areas:
            lines.append("Still requires macOS/Xcode:")
            for area in self.unsupported_areas:
                lines.append(f"  - {area}")
        lines.append(f"Exit code: {self.exit_code}")
        return "\n".join(lines)
