"""Tool discovery, pinned version manifest, and Windows/WSL runtime bridging."""

from __future__ import annotations

from dataclasses import dataclass
import os
import pathlib
import platform
import re
import shutil
import subprocess
from typing import Dict, List, Optional, Tuple

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
LOCAL_TOOLS_DIR = REPO_ROOT / ".local-tools"

# Pinned official tool versions for reproducible local checks.
PINNED_VERSIONS: Dict[str, str] = {
    "swift": "6.4.4",
    "ast-grep": "0.51.3",
    "swiftlint": "0.65.1",
}


@dataclass
class ToolInfo:
    name: str
    available: bool
    path: Optional[str] = None
    version: Optional[str] = None
    runtime: str = "native"  # "native" or "wsl:<distro>"
    required: bool = True
    notes: Optional[str] = None

    def to_dict(self) -> Dict[str, object]:
        return {
            "name": self.name,
            "available": self.available,
            "path": self.path,
            "version": self.version,
            "runtime": self.runtime,
            "required": self.required,
            "notes": self.notes,
        }


def is_windows() -> bool:
    return platform.system().lower() == "windows"


def is_macos() -> bool:
    return platform.system().lower() == "darwin"


def host_description() -> str:
    return f"{platform.system()} {platform.release()} ({platform.machine()})"


def windows_to_wsl_path(path: pathlib.Path) -> str:
    resolved = str(path.resolve())
    if len(resolved) >= 2 and resolved[1] == ":":
        drive = resolved[0].lower()
        rest = resolved[2:].replace("\\", "/")
        return f"/mnt/{drive}{rest}"
    return resolved.replace("\\", "/")


def _run_version(cmd: List[str], timeout: int = 10) -> Tuple[bool, str]:
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )
        out = (proc.stdout or proc.stderr or "").strip()
        first_line = out.splitlines()[0].strip() if out else ""
        return proc.returncode == 0, first_line
    except Exception:
        return False, ""


def _xcrun_find(tool_name: str, timeout: int = 10) -> Optional[pathlib.Path]:
    """Resolves a developer tool via `xcrun --find` on macOS (honors DEVELOPER_DIR and TOOLCHAINS)."""
    if not is_macos():
        return None
    xcrun = shutil.which("xcrun") or "/usr/bin/xcrun"
    if not pathlib.Path(xcrun).is_file():
        return None
    try:
        proc = subprocess.run(
            [xcrun, "--find", tool_name],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )
        if proc.returncode == 0:
            found = pathlib.Path(proc.stdout.strip())
            if found.is_file():
                return found
    except Exception:
        pass
    return None


def _candidate_swift_bins() -> List[pathlib.Path]:
    candidates: List[pathlib.Path] = []
    if is_windows():
        local_app = os.environ.get("LOCALAPPDATA", "")
        if local_app:
            tc_root = pathlib.Path(local_app) / "Programs" / "Swift" / "Toolchains"
            if tc_root.is_dir():
                for child in sorted(tc_root.iterdir(), reverse=True):
                    exe = child / "usr" / "bin" / "swiftc.exe"
                    if exe.is_file():
                        candidates.append(exe)
        for base in [
            pathlib.Path("C:/Library/Developer/Toolchains"),
            pathlib.Path("C:/Program Files/Swift/Toolchains"),
        ]:
            if base.is_dir():
                for child in sorted(base.iterdir(), reverse=True):
                    exe = child / "usr" / "bin" / "swiftc.exe"
                    if exe.is_file():
                        candidates.append(exe)
    elif is_macos():
        # Prefer the real toolchain binary inside DEVELOPER_DIR / active Xcode over the `/usr/bin/swiftc` shim
        xcrun_swiftc = _xcrun_find("swiftc")
        if xcrun_swiftc is not None:
            candidates.append(xcrun_swiftc)
        dev_dir = os.environ.get("DEVELOPER_DIR", "").strip()
        if dev_dir:
            dev_swiftc = pathlib.Path(dev_dir) / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "bin" / "swiftc"
            if dev_swiftc.is_file():
                candidates.append(dev_swiftc)
    on_path = shutil.which("swiftc")
    if on_path:
        candidates.append(pathlib.Path(on_path))

    # Deduplicate while preserving priority order
    seen: set[str] = set()
    unique: List[pathlib.Path] = []
    for c in candidates:
        key = str(c).lower() if is_windows() else str(c)
        if key not in seen:
            seen.add(key)
            unique.append(c)
    return unique


def discover_swiftc() -> ToolInfo:
    for cand in _candidate_swift_bins():
        ok, ver = _run_version([str(cand), "--version"])
        if ok:
            return ToolInfo(
                name="swiftc",
                available=True,
                path=str(cand),
                version=ver,
                runtime="native",
                required=True,
            )
    return ToolInfo(
        name="swiftc",
        available=False,
        required=True,
        notes="Install Swift 6.4.4 via `python BuildScripts/setup-local-tools.py` or `winget install Swift.Toolchain --version 6.4.4 --scope user`.",
    )


def discover_clang() -> ToolInfo:
    candidates: List[pathlib.Path] = []
    # Prefer the newest clang bundled alongside Swift 6.4.4 toolchain first
    swift_info = discover_swiftc()
    if swift_info.available and swift_info.path:
        sibling = pathlib.Path(swift_info.path).parent / ("clang.exe" if is_windows() else "clang")
        if sibling.is_file():
            candidates.append(sibling)
    if is_windows():
        llvm_clang = pathlib.Path("C:/Program Files/LLVM/bin/clang.exe")
        if llvm_clang.is_file():
            candidates.append(llvm_clang)
    on_path = shutil.which("clang")
    if on_path:
        candidates.append(pathlib.Path(on_path))

    seen = set()
    for cand in candidates:
        key = str(cand).lower()
        if key in seen:
            continue
        seen.add(key)
        ok, ver = _run_version([str(cand), "--version"])
        if ok:
            return ToolInfo(
                name="clang",
                available=True,
                path=str(cand),
                version=ver,
                runtime="native",
                required=True,
            )
    return ToolInfo(
        name="clang",
        available=False,
        required=True,
        notes="Install LLVM/Clang or Swift Toolchain (`python BuildScripts/setup-local-tools.py`).",
    )


def discover_ast_grep() -> ToolInfo:
    exe_name = "ast-grep.exe" if is_windows() else "ast-grep"
    candidates: List[pathlib.Path] = [
        LOCAL_TOOLS_DIR / "ast-grep" / exe_name,
        LOCAL_TOOLS_DIR / "npm" / "node_modules" / "@ast-grep" / "cli-win32-x64-msvc" / "ast-grep.exe",
    ]
    for cmd_name in ("ast-grep", "sg"):
        found = shutil.which(cmd_name)
        if found:
            candidates.append(pathlib.Path(found))

    for cand in candidates:
        if not cand.is_file():
            continue
        ok, ver = _run_version([str(cand), "--version"])
        if ok and "ast-grep" in ver.lower():
            return ToolInfo(
                name="ast-grep",
                available=True,
                path=str(cand),
                version=ver,
                runtime="native",
                required=True,
            )
    return ToolInfo(
        name="ast-grep",
        available=False,
        required=True,
        notes="Install ast-grep via `python BuildScripts/setup-local-tools.py`.",
    )


def discover_swiftlint() -> ToolInfo:
    exe_name = "swiftlint.exe" if is_windows() else "swiftlint"
    candidates: List[pathlib.Path] = [
        LOCAL_TOOLS_DIR / "swiftlint" / exe_name,
    ]
    found = shutil.which("swiftlint")
    if found:
        candidates.append(pathlib.Path(found))

    for cand in candidates:
        if not cand.is_file():
            continue
        ok, ver = _run_version([str(cand), "version"])
        if ok and re.search(r"\d+\.\d+", ver):
            return ToolInfo(
                name="swiftlint",
                available=True,
                path=str(cand),
                version=f"SwiftLint {ver}",
                runtime="native",
                required=False,
            )
    return ToolInfo(
        name="swiftlint",
        available=False,
        required=False,
        notes="Optional SwiftSyntax linter; install via `python BuildScripts/setup-local-tools.py --tools swiftlint`.",
    )


def discover_xcross() -> Tuple[ToolInfo, Optional[pathlib.Path]]:
    exe_name = "xcross.exe" if is_windows() else "xcross"
    candidates: List[pathlib.Path] = []
    found = shutil.which("xcross")
    if found:
        candidates.append(pathlib.Path(found))
    home = pathlib.Path.home()
    candidates.extend([
        home / ".xcross" / "bin" / exe_name,
        LOCAL_TOOLS_DIR / "xcross" / exe_name,
    ])

    sdk_candidates: List[pathlib.Path] = []
    if is_windows():
        appdata = os.environ.get("APPDATA", "")
        if appdata:
            sdk_candidates.append(pathlib.Path(appdata) / "xcross" / "swift-sdks" / "xcross-darwin.artifactbundle")
    else:
        xdg = os.environ.get("XDG_CONFIG_HOME", str(home / ".config"))
        sdk_candidates.append(pathlib.Path(xdg) / "xcross" / "swift-sdks" / "xcross-darwin.artifactbundle")

    darwin_sdk = next((p for p in sdk_candidates if p.is_dir()), None)

    for cand in candidates:
        if not cand.is_file():
            continue
        ok, ver = _run_version([str(cand), "--version"])
        if ok:
            note = (
                f"Darwin SDK detected at {darwin_sdk}"
                if darwin_sdk
                else "xcross installed, but no Darwin SDK bundle configured (requires legally obtained Xcode.xip per Apple SLA)."
            )
            return (
                ToolInfo(
                    name="xcross",
                    available=True,
                    path=str(cand),
                    version=ver,
                    runtime="native",
                    required=False,
                    notes=note,
                ),
                darwin_sdk,
            )
    return (
        ToolInfo(
            name="xcross",
            available=False,
            required=False,
            notes=(
                "Optional cross-platform iOS compiler (https://github.com/arxdeus/xcross). "
                "Requires a legally obtained Xcode.xip Darwin SDK (Apple SLA restricts SDK usage to Apple hardware) "
                "and still skips VoidLink's .xcdatamodeld (Core Data momc), .metal shaders, and .storyboard compilation."
            ),
        ),
        darwin_sdk,
    )


def discover_wsl_status() -> Dict[str, object]:
    if not is_windows():
        return {"supported": False, "distros": []}
    wsl_exe = shutil.which("wsl")
    if not wsl_exe:
        return {"supported": False, "distros": [], "note": "wsl.exe not found"}
    try:
        proc = subprocess.run(
            [wsl_exe, "--list", "--quiet"],
            capture_output=True,
            timeout=5,
        )
        if proc.returncode != 0:
            return {
                "supported": True,
                "distros": [],
                "note": "wsl.exe present but inaccessible in current execution context (e.g. sandboxed session); native Windows tools are used instead.",
            }
        raw = proc.stdout.decode("utf-16-le", errors="ignore")
        distros = [line.strip().lstrip("\ufeff") for line in raw.splitlines() if line.strip()]
        return {"supported": True, "distros": distros}
    except Exception as exc:
        return {"supported": True, "distros": [], "note": f"WSL probe failed: {exc}"}


def discover_all_tools() -> Dict[str, ToolInfo]:
    xcross_info, _ = discover_xcross()
    return {
        "swiftc": discover_swiftc(),
        "clang": discover_clang(),
        "ast-grep": discover_ast_grep(),
        "swiftlint": discover_swiftlint(),
        "xcross": xcross_info,
    }
