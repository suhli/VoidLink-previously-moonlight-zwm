"""Git incremental scope resolution with automatic escalation for global/cross-file edits."""

from __future__ import annotations

from dataclasses import dataclass, field
import pathlib
import subprocess
from typing import List, Set

# Changes to any of these paths/suffixes can affect the entire project's symbol resolution
# or build graph, so incremental mode automatically escalates to a full scan.
GLOBAL_ESCALATION_EXACT = {
    "VoidLink/VoidLink-Bridging-Header.h",
    "VoidLink/Limelight-Prefix.pch",
    "VoidLink/Utility/Logger.h",
    "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
    "VoidLink/Diagnostics/Bridge/DiagnosticsObjCBridge.swift",
    "VoidLink/Diagnostics/Core/LogCoreTypes.swift",
    "VoidLink/TemporaryHost.h",
    "VoidLink/Stream/StreamConfiguration.h",
    "VoidLink.xcodeproj/project.pbxproj",
    "VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    "VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme",
    "BuildScripts/app-metadata-static.json",
    "BuildScripts/check-logging-policy.py",
}

GLOBAL_ESCALATION_SUFFIXES = (
    ".h",
    ".pch",
    ".modulemap",
    ".pbxproj",
    ".xcscheme",
    ".xcdatamodel",
    ".xcconfig",
)

SOURCE_SUFFIXES = {".swift", ".m", ".mm", ".c", ".cpp", ".cc", ".cxx", ".h", ".hpp"}
FIRST_PARTY_PREFIXES = ("VoidLink/", "VoidLinkTests/")
EXCLUDED_PREFIXES = ("VoidLink/ThirdParty/",)


@dataclass
class ChangedScope:
    is_incremental: bool
    escalated_to_full: bool = False
    escalation_reasons: List[str] = field(default_factory=list)
    changed_files: List[str] = field(default_factory=list)
    deleted_files: List[str] = field(default_factory=list)
    untracked_files: List[str] = field(default_factory=list)
    target_swift_files: List[pathlib.Path] = field(default_factory=list)
    target_objc_c_files: List[pathlib.Path] = field(default_factory=list)

    @property
    def description(self) -> str:
        if not self.is_incremental:
            return "Full first-party repository scope (VoidLink/ + VoidLinkTests/)"
        if self.escalated_to_full:
            reasons = "; ".join(self.escalation_reasons[:3])
            return f"Changed mode escalated to FULL scope ({reasons})"
        total = len(self.changed_files) + len(self.deleted_files)
        return (
            f"Incremental changed scope ({total} modified/untracked/deleted path(s); "
            f"{len(self.target_swift_files)} Swift, {len(self.target_objc_c_files)} C/C++/ObjC)"
        )


def is_first_party_source(rel_posix: str) -> bool:
    if not any(rel_posix.startswith(p) for p in FIRST_PARTY_PREFIXES):
        return False
    if any(rel_posix.startswith(p) for p in EXCLUDED_PREFIXES):
        return False
    return pathlib.Path(rel_posix).suffix.lower() in SOURCE_SUFFIXES


def collect_all_first_party_sources(repo_root: pathlib.Path) -> tuple[List[pathlib.Path], List[pathlib.Path]]:
    swift_files: List[pathlib.Path] = []
    objc_c_files: List[pathlib.Path] = []
    for base_rel in ("VoidLink", "VoidLinkTests"):
        base = repo_root / base_rel
        if not base.is_dir():
            continue
        for p in sorted(base.rglob("*")):
            if not p.is_file():
                continue
            rel = p.relative_to(repo_root).as_posix()
            if any(rel.startswith(ex) for ex in EXCLUDED_PREFIXES):
                continue
            ext = p.suffix.lower()
            if ext == ".swift":
                swift_files.append(p)
            elif ext in {".m", ".mm", ".c", ".cpp", ".cc", ".cxx", ".h", ".hpp"}:
                objc_c_files.append(p)
    return swift_files, objc_c_files


def _git_lines(repo_root: pathlib.Path, args: List[str]) -> List[str]:
    proc = subprocess.run(
        ["git"] + args,
        cwd=str(repo_root),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=15,
    )
    if proc.returncode != 0:
        return []
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def resolve_scope(repo_root: pathlib.Path, incremental: bool) -> ChangedScope:
    all_swift, all_objc_c = collect_all_first_party_sources(repo_root)
    if not incremental:
        return ChangedScope(
            is_incremental=False,
            target_swift_files=all_swift,
            target_objc_c_files=all_objc_c,
        )

    changed_set: Set[str] = set()
    deleted_set: Set[str] = set()
    untracked_set: Set[str] = set()

    # Porcelain v1 handles staged, unstaged, renamed, deleted, and untracked files cleanly.
    status_lines = _git_lines(repo_root, ["status", "--porcelain=v1", "-uall"])
    for raw in status_lines:
        if len(raw) < 4:
            continue
        xy = raw[:2]
        path_part = raw[3:].strip()
        if " -> " in path_part:
            old_p, new_p = path_part.split(" -> ", 1)
            old_p = old_p.strip('"')
            new_p = new_p.strip('"')
            deleted_set.add(old_p)
            changed_set.add(new_p)
            continue
        rel = path_part.strip('"')
        if xy == "??":
            untracked_set.add(rel)
            changed_set.add(rel)
        elif "D" in xy:
            deleted_set.add(rel)
        else:
            changed_set.add(rel)

    escalation_reasons: List[str] = []

    if deleted_set:
        escalation_reasons.append(f"deleted/renamed file(s): {', '.join(sorted(deleted_set)[:3])}")
    for rel in sorted(changed_set):
        if rel in GLOBAL_ESCALATION_EXACT:
            escalation_reasons.append(f"global/bridging file modified: {rel}")
        elif rel.endswith(GLOBAL_ESCALATION_SUFFIXES):
            escalation_reasons.append(f"header/project config modified: {rel}")
        elif rel.startswith("BuildScripts/local_checks/") or rel.startswith("BuildScripts/check-local"):
            escalation_reasons.append(f"checker infrastructure modified: {rel}")
        elif rel in untracked_set and is_first_party_source(rel):
            # New source files need full Xcode Target Membership & cross-file checks
            escalation_reasons.append(f"new source file added: {rel}")

    if escalation_reasons:
        return ChangedScope(
            is_incremental=True,
            escalated_to_full=True,
            escalation_reasons=escalation_reasons,
            changed_files=sorted(changed_set),
            deleted_files=sorted(deleted_set),
            untracked_files=sorted(untracked_set),
            target_swift_files=all_swift,
            target_objc_c_files=all_objc_c,
        )

    # Non-escalated incremental scope: check modified first-party Swift/ObjC/C files
    # plus same-directory sibling Swift files for view/init cross-file checks.
    selected_swift: Set[pathlib.Path] = set()
    selected_objc_c: Set[pathlib.Path] = set()
    for rel in sorted(changed_set):
        full = repo_root / rel
        if not full.is_file():
            continue
        ext = full.suffix.lower()
        if ext == ".swift" and is_first_party_source(rel):
            selected_swift.add(full)
            # Include sibling Swift files in same folder to catch cross-file init/visibility breaks
            for sib in full.parent.glob("*.swift"):
                sib_rel = sib.relative_to(repo_root).as_posix()
                if is_first_party_source(sib_rel):
                    selected_swift.add(sib)
        elif ext in {".m", ".mm", ".c", ".cpp", ".cc", ".cxx", ".h", ".hpp"} and is_first_party_source(rel):
            selected_objc_c.add(full)

    return ChangedScope(
        is_incremental=True,
        escalated_to_full=False,
        changed_files=sorted(changed_set),
        deleted_files=sorted(deleted_set),
        untracked_files=sorted(untracked_set),
        target_swift_files=sorted(selected_swift),
        target_objc_c_files=sorted(selected_objc_c),
    )
