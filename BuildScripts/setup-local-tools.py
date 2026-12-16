#!/usr/bin/env python3
"""Repeatable, version-pinned local static analysis tool installer for non-macOS hosts.

Installs/verifies official open-source tools without modifying global proxy or security settings:
  - Swift Toolchain 6.4.4 (includes swift-frontend, swiftc, and Clang 21.1.6)
  - ast-grep 0.51.3 (installed locally into .local-tools/ast-grep)
  - SwiftLint 0.65.1 (optional; installed locally into .local-tools/swiftlint)

Never downloads or extracts Apple SDKs (Xcode.xip / xcross Darwin SDK remain strictly user-managed).
"""

from __future__ import annotations

import argparse
import pathlib
import platform
import shutil
import subprocess
import sys
import zipfile
from typing import List

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "BuildScripts"))

from local_checks.tool_registry import (  # noqa: E402
    LOCAL_TOOLS_DIR,
    PINNED_VERSIONS,
    discover_all_tools,
    is_windows,
)

SWIFTLINT_WIN64_URL = f"https://github.com/realm/SwiftLint/releases/download/{PINNED_VERSIONS['swiftlint']}/SwiftLint.amd64.zip"
SWIFTLINT_LINUX64_URL = f"https://github.com/realm/SwiftLint/releases/download/{PINNED_VERSIONS['swiftlint']}/swiftlint_linux_amd64.zip"


def _run(cmd: List[str], timeout: int = 600) -> int:
    print(f"  $ {' '.join(cmd)}")
    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), timeout=timeout)
    return proc.returncode


def install_swift(force: bool) -> bool:
    info = discover_all_tools()["swiftc"]
    if info.available and not force:
        print(f"[OK] swiftc already available: {info.version} ({info.path})")
        return True

    ver = PINNED_VERSIONS["swift"]
    if is_windows():
        winget = shutil.which("winget")
        if not winget:
            print("[FAIL] winget not found; install Swift manually from https://www.swift.org/install/windows/")
            return False
        print(f"[INSTALL] Installing official Swift.Toolchain {ver} (user scope via winget)...")
        rc = _run(
            [
                winget,
                "install",
                "--exact",
                "--id",
                "Swift.Toolchain",
                "--version",
                ver,
                "--scope",
                "user",
                "--silent",
                "--accept-package-agreements",
                "--accept-source-agreements",
            ],
            timeout=900,
        )
        if rc != 0:
            print(f"[FAIL] winget install Swift.Toolchain exited with code {rc}")
            return False
        after = discover_all_tools()["swiftc"]
        if after.available:
            print(f"[OK] Verified swiftc: {after.version} ({after.path})")
            return True
        print("[FAIL] Swift installer finished but swiftc.exe could not be located.")
        return False

    print(
        f"[INFO] Non-Windows host ({platform.system()}): install Swift {ver} using official swiftly "
        "(https://www.swift.org/install/linux/) or Xcode Command Line Tools on macOS."
    )
    return False


def install_ast_grep(force: bool) -> bool:
    info = discover_all_tools()["ast-grep"]
    if info.available and not force:
        print(f"[OK] ast-grep already available: {info.version} ({info.path})")
        return True

    ver = PINNED_VERSIONS["ast-grep"]
    target_dir = LOCAL_TOOLS_DIR / "ast-grep"
    npm_prefix = LOCAL_TOOLS_DIR / "npm"
    target_dir.mkdir(parents=True, exist_ok=True)
    npm_prefix.mkdir(parents=True, exist_ok=True)

    npm = shutil.which("npm.cmd" if is_windows() else "npm")
    if npm:
        print(f"[INSTALL] Installing pinned @ast-grep/cli@{ver} locally into .local-tools/...")
        rc = _run([npm, "install", "--prefix", str(npm_prefix), f"@ast-grep/cli@{ver}", "--no-audit", "--no-fund"], timeout=180)
        if rc == 0:
            exe_name = "ast-grep.exe" if is_windows() else "ast-grep"
            matches = list((npm_prefix / "node_modules" / "@ast-grep").glob(f"cli-*/{exe_name}"))
            if matches:
                dest = target_dir / exe_name
                shutil.copy2(matches[0], dest)
                if not is_windows():
                    dest.chmod(0o755)
                after = discover_all_tools()["ast-grep"]
                if after.available:
                    print(f"[OK] Verified ast-grep: {after.version} ({after.path})")
                    return True
    print("[FAIL] Unable to install ast-grep automatically. Install via `npm` or `winget install ast-grep.ast-grep`.")
    return False


def install_swiftlint(force: bool) -> bool:
    info = discover_all_tools()["swiftlint"]
    if info.available and not force:
        print(f"[OK] swiftlint already available: {info.version} ({info.path})")
        return True

    ver = PINNED_VERSIONS["swiftlint"]
    downloads = LOCAL_TOOLS_DIR / "downloads"
    target_dir = LOCAL_TOOLS_DIR / "swiftlint"
    downloads.mkdir(parents=True, exist_ok=True)
    target_dir.mkdir(parents=True, exist_ok=True)

    curl = shutil.which("curl.exe" if is_windows() else "curl")
    if not curl:
        print("[FAIL] curl not found; cannot download SwiftLint release archive.")
        return False

    if is_windows():
        url = SWIFTLINT_WIN64_URL
        archive = downloads / f"swiftlint-{ver}-win64.zip"
    elif platform.system().lower() == "linux":
        url = SWIFTLINT_LINUX64_URL
        archive = downloads / f"swiftlint-{ver}-linux64.zip"
    else:
        print("[INFO] On macOS install SwiftLint via Homebrew (`brew install swiftlint`).")
        return False

    print(f"[INSTALL] Downloading official SwiftLint {ver} from GitHub Releases...")
    rc = _run([curl, "-fSL", "-C", "-", "--connect-timeout", "20", "--max-time", "600", "-o", str(archive), url], timeout=620)
    if rc != 0:
        print(f"[FAIL] Download of SwiftLint {ver} failed (exit {rc}). Re-run to resume.")
        return False

    with zipfile.ZipFile(archive, "r") as zf:
        zf.extractall(target_dir)

    after = discover_all_tools()["swiftlint"]
    if after.available:
        print(f"[OK] Verified swiftlint: {after.version} ({after.path})")
        return True
    print("[FAIL] SwiftLint archive extracted but binary could not be verified.")
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description="Install or verify pinned local validation tools for VoidLink.")
    parser.add_argument("--check", action="store_true", help="Only inspect installed tool status without installing.")
    parser.add_argument("--force", action="store_true", help="Reinstall selected tools even if already present.")
    parser.add_argument(
        "--tools",
        default="swift,ast-grep",
        help="Comma-separated tools to install: swift, ast-grep, swiftlint (default: swift,ast-grep).",
    )
    parser.add_argument(
        "--with-optional",
        action="store_true",
        help="Also install optional tools (swiftlint).",
    )
    args = parser.parse_args()

    if args.check:
        tools = discover_all_tools()
        missing_required = False
        for name, info in tools.items():
            tag = "OK" if info.available else ("MISSING (required)" if info.required else "MISSING (optional)")
            print(f"  {name:<10} [{tag}] {info.version or ''} {info.path or ''}")
            if info.required and not info.available:
                missing_required = True
        return 1 if missing_required else 0

    selected = [t.strip().lower() for t in args.tools.split(",") if t.strip()]
    if args.with_optional and "swiftlint" not in selected:
        selected.append("swiftlint")

    ok = True
    for tool in selected:
        if tool == "swift":
            ok = install_swift(args.force) and ok
        elif tool in ("ast-grep", "sg"):
            ok = install_ast_grep(args.force) and ok
        elif tool == "swiftlint":
            ok = install_swiftlint(args.force) and ok
        else:
            print(f"[WARN] Unknown tool '{tool}' ignored (supported: swift, ast-grep, swiftlint).")

    # Verify clang (bundled with Swift toolchain or standalone LLVM)
    clang_info = discover_all_tools()["clang"]
    if clang_info.available:
        print(f"[OK] clang available: {clang_info.version} ({clang_info.path})")
    else:
        print(f"[WARN] clang not found: {clang_info.notes}")
        ok = False

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
