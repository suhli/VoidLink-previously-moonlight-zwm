#!/usr/bin/env python3
"""Unified non-macOS local static analysis & validation runner for VoidLink.

Usage:
  python BuildScripts/check-local.py --fast      # Default daily check (seconds-level feedback)
  python BuildScripts/check-local.py --deep      # Fast + host pure-Foundation typecheck + optional xcross
  python BuildScripts/check-local.py --all       # All configured checks on full first-party scope
  python BuildScripts/check-local.py --changed   # Incremental git scope (auto-escalates on global edits)
  python BuildScripts/check-local.py --doctor    # Inspect local tools, runtime, SDK & coverage limits
  python BuildScripts/check-local.py --json      # Emit machine-readable JSON diagnostics
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import pathlib
import subprocess
import sys
import time
from typing import Callable, List

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "BuildScripts"))

from local_checks.ast_grep_checker import run_ast_grep  # noqa: E402
from local_checks.changed_scope import (  # noqa: E402
    ChangedScope,
    collect_all_first_party_sources,
    resolve_scope,
)
from local_checks.clang_checker import run_clang_syntax_check  # noqa: E402
from local_checks.diagnostics import (  # noqa: E402
    CheckResult,
    CheckStatus,
    Diagnostic,
    Severity,
    ValidationReport,
)
from local_checks.objcpp_checker import run_objcpp_compatibility_check  # noqa: E402
from local_checks.project_checker import (  # noqa: E402
    check_objc_enums_and_macros,
    check_swift_objc_bridge,
    check_swiftui_and_imports,
    check_xcode_project_and_resources,
)
from local_checks.swift_checker import (  # noqa: E402
    run_swift_foundation_typecheck,
    run_swift_parse,
)
from local_checks.swift_objc_interop import run_swift_objc_interop_check  # noqa: E402
from local_checks.swiftlint_checker import run_swiftlint  # noqa: E402
from local_checks.tool_registry import (  # noqa: E402
    PINNED_VERSIONS,
    discover_all_tools,
    discover_wsl_status,
    discover_xcross,
    host_description,
)
from local_checks.xcross_checker import run_xcross_check  # noqa: E402

MACOS_ONLY_AREAS = [
    "Full Apple iOS SDK semantic typechecking (UIKit, SwiftUI, Metal, AVFoundation, CoreData, GameController)",
    "Objective-C / Objective-C++ compilation against iPhoneOS/iPhoneSimulator SDKs",
    "Core Data model codegen (momc for Limelight.xcdatamodeld) and Storyboard compilation (ibtool)",
    "Metal shader compilation (Shaders.metal -> default.metallib)",
    "Native iOS dependency cross-compilation, linking, XCTest execution on iOS Simulator, and unsigned IPA packaging",
]


def _run_logging_policy_check(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.perf_counter()
    script = repo_root / "BuildScripts" / "check-logging-policy.py"
    proc = subprocess.run(
        [sys.executable, str(script)],
        cwd=str(repo_root),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=30,
    )
    diags: List[Diagnostic] = []
    if proc.returncode != 0:
        for line in (proc.stdout + "\n" + proc.stderr).splitlines():
            s = line.strip()
            if s.startswith("- "):
                body = s[2:]
                parts = body.split(":", 2)
                if len(parts) == 3 and parts[1].isdigit():
                    diags.append(
                        Diagnostic(
                            file=parts[0],
                            line=int(parts[1]),
                            column=1,
                            severity=Severity.ERROR,
                            tool="check-logging-policy",
                            rule_id="logging-policy",
                            message=parts[2].strip(),
                        )
                    )
                else:
                    diags.append(
                        Diagnostic(
                            file="BuildScripts/check-logging-policy.py",
                            line=0,
                            column=0,
                            severity=Severity.ERROR,
                            tool="check-logging-policy",
                            rule_id="logging-policy",
                            message=body,
                        )
                    )
    return CheckResult(
        name="logging-policy",
        tool="check-logging-policy.py",
        status=CheckStatus.PASS if proc.returncode == 0 else CheckStatus.FAIL,
        duration_sec=time.perf_counter() - t0,
        summary="Unified logging & privacy policy check passed." if proc.returncode == 0 else f"Logging policy check failed ({len(diags)} error(s)).",
        required=True,
        diagnostics=diags,
    )


def _run_python_unit_tests(repo_root: pathlib.Path) -> CheckResult:
    t0 = time.perf_counter()
    proc = subprocess.run(
        [sys.executable, "-m", "unittest", "discover", "-s", "BuildScripts/tests", "-p", "test_*.py"],
        cwd=str(repo_root),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
    )
    combined = (proc.stderr or "") + "\n" + (proc.stdout or "")
    ran_line = next((l.strip() for l in combined.splitlines() if l.strip().startswith("Ran ")), "")
    diags: List[Diagnostic] = []
    if proc.returncode != 0:
        diags.append(
            Diagnostic(
                file="BuildScripts/tests",
                line=0,
                column=0,
                severity=Severity.ERROR,
                tool="unittest",
                rule_id="python-unittest-failed",
                message=combined.strip()[-600:],
            )
        )
    return CheckResult(
        name="python-unit-tests",
        tool="python unittest",
        status=CheckStatus.PASS if proc.returncode == 0 else CheckStatus.FAIL,
        duration_sec=time.perf_counter() - t0,
        summary=ran_line or ("Python unit tests passed." if proc.returncode == 0 else "Python unit tests failed."),
        required=True,
        diagnostics=diags,
    )


def run_doctor(repo_root: pathlib.Path, as_json: bool) -> int:
    tools = discover_all_tools()
    _, darwin_sdk = discover_xcross()
    wsl = discover_wsl_status()
    all_swift, all_objc_c = collect_all_first_party_sources(repo_root)

    missing_required = [name for name, info in tools.items() if info.required and not info.available]

    capabilities = {
        "available": [
            "Swift 6.4 syntax & declaration parsing (swift-frontend -parse)" if tools["swiftc"].available else None,
            "Swift/C/C++ tree-sitter AST rule scanning (ast-grep)" if tools["ast-grep"].available else None,
            "SwiftSyntax correctness linting (SwiftLint)" if tools["swiftlint"].available else None,
            "SDK-free C/C++ Clang -fsyntax-only verification (NativeLogBridge.h, Limelight.h, moonlight-audio-haptics)" if tools["clang"].available else None,
            "Host pure-Foundation Swift -typecheck (AppMetadataModels/AppMetadataLoader, Deep mode)" if tools["swiftc"].available else None,
            "Cross-file SwiftUI initializer visibility, Bridging Header & @State collision, target- & platform-aware Swift<->ObjC AST interop index (swift-frontend -dump-parse + Decl.cpp preposition rules), Objective-C++ transitive header/@import & extern \"C\" compatibility, enum/macro, Xcode pbxproj/scheme/SwiftPM/xcstrings/plist, logging policy & Python regression tests",
            "Optional xcross + Darwin SDK read-only doctor" if (tools["xcross"].available and darwin_sdk) else None,
        ],
        "missing_or_unsupported": MACOS_ONLY_AREAS,
    }
    capabilities["available"] = [c for c in capabilities["available"] if c]

    payload = {
        "host": host_description(),
        "python": sys.version.splitlines()[0],
        "python_executable": sys.executable,
        "repo_root": str(repo_root),
        "first_party_counts": {
            "swift_files": len(all_swift),
            "objc_c_cpp_header_files": len(all_objc_c),
        },
        "pinned_versions": PINNED_VERSIONS,
        "wsl": wsl,
        "darwin_sdk_available": darwin_sdk is not None,
        "darwin_sdk_path": str(darwin_sdk) if darwin_sdk else None,
        "tools": {k: v.to_dict() for k, v in tools.items()},
        "environment_complete_for_fast": len(missing_required) == 0,
        "missing_required_tools": missing_required,
        "capabilities": capabilities,
    }

    if as_json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 1 if missing_required else 0

    print("=== VoidLink Local Validation Doctor ===")
    print(f"Host:       {payload['host']}")
    print(f"Python:     {payload['python']} ({sys.executable})")
    print(f"Repository: {repo_root} ({len(all_swift)} Swift, {len(all_objc_c)} C/C++/ObjC/H first-party files)")
    print(f"WSL:        {wsl}")
    print(f"Darwin SDK: {'AVAILABLE (' + str(darwin_sdk) + ')' if darwin_sdk else 'NOT CONFIGURED (optional; user-managed per Apple SLA)'}")
    print("")
    print("Tools:")
    for name, info in tools.items():
        req_str = "required" if info.required else "optional"
        st = "AVAILABLE" if info.available else "MISSING"
        print(f"  - {name:<10} [{st:<9}] ({req_str}, {info.runtime}) {info.version or ''}")
        if info.path:
            print(f"      path: {info.path}")
        if info.notes:
            print(f"      note: {info.notes}")
    print("")
    print("Supported local checks:")
    for cap in capabilities["available"]:
        print(f"  + {cap}")
    print("")
    print("Not supported off macOS/Xcode (verified on macOS CI):")
    for area in MACOS_ONLY_AREAS:
        print(f"  - {area}")
    print("")
    if missing_required:
        print(f"Status: INCOMPLETE (missing required tools: {', '.join(missing_required)})")
        print("Fix:    python BuildScripts/setup-local-tools.py")
        return 1
    print("Status: READY (all required local static analysis tools are installed and verified).")
    return 0


def run_validation(
    repo_root: pathlib.Path,
    mode: str,
    incremental: bool,
    as_json: bool,
    verbose: bool,
) -> int:
    t0 = time.perf_counter()
    tools = discover_all_tools()
    scope: ChangedScope = resolve_scope(repo_root, incremental=incremental)
    all_swift, all_objc_c = collect_all_first_party_sources(repo_root)

    target_swift = scope.target_swift_files
    target_objc_c = scope.target_objc_c_files

    tasks: List[Callable[[], CheckResult | tuple[CheckResult, CheckResult]]] = [
        lambda: run_swift_parse(repo_root, target_swift, tools["swiftc"]),
        lambda: run_ast_grep(repo_root, target_swift + target_objc_c, tools["ast-grep"]),
        lambda: run_clang_syntax_check(repo_root, tools["clang"]),
        lambda: check_objc_enums_and_macros(repo_root, target_objc_c),
        lambda: run_objcpp_compatibility_check(repo_root),
        lambda: check_swift_objc_bridge(repo_root, target_swift, target_objc_c),
        lambda: run_swift_objc_interop_check(repo_root, tools["swiftc"]),
        lambda: check_swiftui_and_imports(repo_root, target_swift, all_swift_files=all_swift),
        lambda: check_xcode_project_and_resources(repo_root),
        lambda: _run_logging_policy_check(repo_root),
        lambda: _run_python_unit_tests(repo_root),
    ]

    if tools["swiftlint"].available or mode in ("deep", "all"):
        tasks.append(lambda: run_swiftlint(repo_root, target_swift, tools["swiftlint"]))

    if mode in ("deep", "all"):
        tasks.append(lambda: run_swift_foundation_typecheck(repo_root, tools["swiftc"]))
        tasks.append(lambda: run_xcross_check(repo_root))

    results: List[CheckResult] = []
    with ThreadPoolExecutor(max_workers=4) as pool:
        futures = [pool.submit(fn) for fn in tasks]
        for fut in futures:
            out = fut.result()
            if isinstance(out, tuple):
                results.extend(out)
            else:
                results.append(out)

    # Keep deterministic presentation order
    order = {
        "swift-parse": 10,
        "ast-grep-rules": 20,
        "swiftlint-correctness": 25,
        "clang-c-syntax": 30,
        "objc-symbols-and-macros": 40,
        "objcpp-compatibility": 45,
        "swift-objc-bridge": 50,
        "swift-objc-interop": 55,
        "swiftui-and-imports": 60,
        "xcode-project-integrity": 70,
        "logging-policy": 80,
        "python-unit-tests": 90,
        "swift-foundation-typecheck": 100,
        "xcross-darwin-semantic": 110,
        "objc-apple-sdk-compile": 120,
    }
    results.sort(key=lambda r: order.get(r.name, 999))

    env_incomplete = any(
        r.required and r.status in (CheckStatus.UNAVAILABLE, CheckStatus.UNSUPPORTED)
        for r in results
    )
    has_failure = any(r.status == CheckStatus.FAIL for r in results)
    exit_code = 1 if has_failure else (2 if env_incomplete else 0)

    report = ValidationReport(
        mode=mode + ("+changed" if incremental else ""),
        host_os=host_description(),
        scope_description=scope.description,
        total_duration_sec=time.perf_counter() - t0,
        results=results,
        exit_code=exit_code,
        environment_incomplete=env_incomplete,
        unsupported_areas=MACOS_ONLY_AREAS,
    )

    if as_json:
        print(report.to_json())
    else:
        print(report.format_text(max_diagnostics_per_check=500 if verbose else 40))
    return exit_code


def main() -> int:
    parser = argparse.ArgumentParser(description="VoidLink unified non-macOS local static validation CLI.")
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument("--fast", action="store_true", help="Run fast daily static checks (default).")
    mode_group.add_argument("--deep", action="store_true", help="Run fast checks + host pure-Foundation typecheck + optional xcross.")
    mode_group.add_argument("--all", action="store_true", help="Run all configured checks on full repository scope.")
    mode_group.add_argument("--doctor", action="store_true", help="Inspect tool installation, SDK, and check coverage status.")
    parser.add_argument("--changed", action="store_true", help="Restrict checks to git changed/untracked files (auto-escalates on global edits).")
    parser.add_argument("--json", action="store_true", help="Output structured JSON report.")
    parser.add_argument("--verbose", action="store_true", help="Show all diagnostics without truncation.")
    args = parser.parse_args()

    if args.doctor:
        return run_doctor(REPO_ROOT, as_json=args.json)

    if args.all:
        mode = "all"
        incremental = False
    elif args.deep:
        mode = "deep"
        incremental = args.changed
    else:
        mode = "fast"
        incremental = args.changed

    return run_validation(
        repo_root=REPO_ROOT,
        mode=mode,
        incremental=incremental,
        as_json=args.json,
        verbose=args.verbose,
    )


if __name__ == "__main__":
    sys.exit(main())
