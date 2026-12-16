#!/usr/bin/env python3
"""Unit and historical-CI regression tests for VoidLink's non-macOS local validation suite.

Covers positive (buggy) and negative (valid/exception) fixtures derived from real historical
macOS CI failures, without hardcoding filenames or commit SHAs.
"""

from __future__ import annotations

import json
import os
import pathlib
import stat
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(REPO_ROOT / "BuildScripts"))

from local_checks.ast_grep_checker import run_ast_grep  # noqa: E402
from local_checks.diagnostics import (  # noqa: E402
    CheckResult,
    CheckStatus,
    Diagnostic,
    Severity,
    ValidationReport,
)
from local_checks.objcpp_checker import (  # noqa: E402
    parse_xcode_targets,
    run_objcpp_compatibility_check,
)
from local_checks.project_checker import (  # noqa: E402
    check_objc_enums_and_macros,
    check_swift_objc_bridge,
    check_swiftui_and_imports,
    check_xcode_project_and_resources,
)
from local_checks.swift_checker import run_swift_parse  # noqa: E402
from local_checks.swift_objc_interop import (  # noqa: E402
    AST_CACHE_SCHEMA_VERSION,
    _build_types_from_ast,
    _parse_swift_dump_sexp,
    run_swift_objc_interop_check,
    synthesize_swift_objc_selector,
)
from local_checks.tool_registry import (  # noqa: E402
    ToolInfo,
    discover_ast_grep,
    discover_clang,
    discover_swiftc,
    is_windows,
)


def _write(base: pathlib.Path, rel: str, content: str) -> pathlib.Path:
    p = base / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(content, encoding="utf-8")
    return p


class HistoricalCIRegressionTests(unittest.TestCase):
    """Positive & negative regression fixtures for real historical macOS CI build failures."""

    def test_swiftui_bare_state_collision_with_objc_enum(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink/TemporaryHost.h", "typedef enum { StateUnknown, StateOnline } State;\n")
            _write(root, "VoidLink/VoidLink-Bridging-Header.h", '#import "TemporaryHost.h"\n')
            bad = _write(
                root,
                "VoidLink/BadView.swift",
                "import SwiftUI\nstruct BadView: View {\n    @State private var copied = false\n    var body: some View { EmptyView() }\n}\n",
            )
            good = _write(
                root,
                "VoidLink/GoodView.swift",
                "import SwiftUI\n// Note: never use @State here\nstruct GoodView: View {\n    @SwiftUI.State private var copied = false\n    var body: some View { EmptyView() }\n}\n",
            )

            res = check_swift_objc_bridge(root, [bad, good], [])
            self.assertEqual(res.status, CheckStatus.FAIL)
            rules = [(d.file, d.rule_id) for d in res.diagnostics]
            self.assertIn(("VoidLink/BadView.swift", "swift-objc-state-collision"), rules)
            self.assertNotIn(("VoidLink/GoodView.swift", "swift-objc-state-collision"), rules)

            sg_info = discover_ast_grep()
            if sg_info.available:
                sg_res = run_ast_grep(
                    root,
                    [bad, good],
                    sg_info,
                    config_path=REPO_ROOT / "BuildScripts" / "local_checks" / "sgconfig.yml",
                )
                self.assertEqual(sg_res.status, CheckStatus.FAIL)
                sg_rules = [(d.file, d.rule_id) for d in sg_res.diagnostics]
                self.assertIn(("VoidLink/BadView.swift", "swift-bare-state-collision"), sg_rules)
                self.assertNotIn(("VoidLink/GoodView.swift", "swift-bare-state-collision"), sg_rules)

    def test_swift_missing_security_and_commoncrypto_imports(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad_sec = _write(
                root,
                "VoidLink/BadSec.swift",
                "import Foundation\nfunc gen() -> Int32 { var b = [UInt8](repeating: 0, count: 4); return SecRandomCopyBytes(kSecRandomDefault, 4, &b) }\n",
            )
            good_sec = _write(
                root,
                "VoidLink/GoodSec.swift",
                "import Foundation\nimport Security\nfunc gen() -> Int32 { var b = [UInt8](repeating: 0, count: 4); return SecRandomCopyBytes(kSecRandomDefault, 4, &b) }\n",
            )
            bad_cc = _write(
                root,
                "VoidLink/BadCC.swift",
                "import Foundation\nlet len = CC_SHA256_DIGEST_LENGTH\n",
            )

            res = check_swiftui_and_imports(root, [bad_sec, good_sec, bad_cc])
            self.assertEqual(res.status, CheckStatus.FAIL)
            err_files = {d.file for d in res.diagnostics if d.rule_id == "swift-missing-framework-import"}
            self.assertIn("VoidLink/BadSec.swift", err_files)
            self.assertIn("VoidLink/BadCC.swift", err_files)
            self.assertNotIn("VoidLink/GoodSec.swift", err_files)

            sg_info = discover_ast_grep()
            if sg_info.available:
                sg_res = run_ast_grep(
                    root,
                    [bad_sec, good_sec, bad_cc],
                    sg_info,
                    config_path=REPO_ROOT / "BuildScripts" / "local_checks" / "sgconfig.yml",
                )
                sg_pairs = {(d.file, d.rule_id) for d in sg_res.diagnostics}
                self.assertIn(("VoidLink/BadSec.swift", "swift-missing-security-import"), sg_pairs)
                self.assertIn(("VoidLink/BadCC.swift", "swift-missing-commoncrypto-import"), sg_pairs)
                self.assertNotIn(("VoidLink/GoodSec.swift", "swift-missing-security-import"), sg_pairs)

    def test_objc_invalid_vl_log_level_and_undeclared_func(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
                (
                    "typedef enum {\n"
                    "    VL_LOG_LEVEL_TRACE = 0,\n"
                    "    VL_LOG_LEVEL_DEBUG = 1,\n"
                    "    VL_LOG_LEVEL_INFO  = 2,\n"
                    "    VL_LOG_LEVEL_WARN  = 3,\n"
                    "    VL_LOG_LEVEL_ERROR = 4\n"
                    "} VLLogLevelC;\n"
                    "bool vl_log_is_enabled(int32_t level, const char *category);\n"
                ),
            )
            bad_m = _write(
                root,
                "VoidLink/BadNet.m",
                'void f(void) { if (vl_log_is_enabled(VL_LOG_DEBUG, "net")) { vl_log_bogus(1); } }\n',
            )
            good_m = _write(
                root,
                "VoidLink/GoodNet.m",
                '// VL_LOG_DEBUG in comment is ignored\nvoid g(void) { if (vl_log_is_enabled(VL_LOG_LEVEL_DEBUG, "net")) {} }\n',
            )
            res = check_objc_enums_and_macros(root, [bad_m, good_m])
            self.assertEqual(res.status, CheckStatus.FAIL)
            pairs = {(d.file, d.rule_id) for d in res.diagnostics}
            self.assertIn(("VoidLink/BadNet.m", "objc-undefined-vl-log-enum"), pairs)
            self.assertIn(("VoidLink/BadNet.m", "objc-undefined-vl-log-func"), pairs)
            self.assertFalse(any(f == "VoidLink/GoodNet.m" for f, _ in pairs))

    def test_swiftui_private_memberwise_init_positive_and_exceptions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            views = _write(
                root,
                "VoidLink/Views.swift",
                """
import SwiftUI

struct BrokenView: View {
    let title: String
    @SwiftUI.State private var copied = false
    var body: some View { Text(title) }
}

struct FixedView: View {
    let title: String
    @SwiftUI.State private var copied = false
    init(title: String) { self.title = title }
    var body: some View { Text(title) }
}

struct DefaultPrivateLetView: View {
    let title: String
    private let weight: Int = 1
    private var computedTitle: String { title }
    var body: some View { Text(computedTitle) }
}
""",
            )
            caller = _write(
                root,
                "VoidLink/Caller.swift",
                """
import SwiftUI
struct Caller: View {
    var body: some View {
        VStack {
            BrokenView(title: "a")
            FixedView(title: "b")
            DefaultPrivateLetView(title: "c")
        }
    }
}
""",
            )
            res = check_swiftui_and_imports(root, [views, caller])
            self.assertEqual(res.status, CheckStatus.FAIL)
            flagged = [d.message for d in res.diagnostics if d.rule_id == "swiftui-private-memberwise-init"]
            self.assertEqual(len(flagged), 1)
            self.assertIn("BrokenView", flagged[0])

    def test_ast_grep_property_wrapper_init_assign_and_exceptions(self) -> None:
        sg_info = discover_ast_grep()
        if not sg_info.available:
            self.skipTest("ast-grep not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            sample = _write(
                root,
                "VoidLink/WrapperInit.swift",
                """
import SwiftUI
final class VM: ObservableObject {}

struct BadStateObjView: View {
    @StateObject private var vm: VM
    init(vm: VM) {
        self.vm = vm
    }
    var body: some View { EmptyView() }
}

struct GoodObservedObjView: View {
    @ObservedObject var vm: VM
    init(vm: VM) {
        self.vm = vm
    }
    var body: some View { EmptyView() }
}

struct GoodStateObjView: View {
    @StateObject private var vm: VM
    init(vm: VM) {
        self._vm = StateObject(wrappedValue: vm)
    }
    var body: some View { EmptyView() }
}
""",
            )
            res = run_ast_grep(
                root,
                [sample],
                sg_info,
                config_path=REPO_ROOT / "BuildScripts" / "local_checks" / "sgconfig.yml",
            )
            hits = [d for d in res.diagnostics if d.rule_id == "swift-property-wrapper-init-assign"]
            self.assertEqual(len(hits), 1)
            self.assertEqual(hits[0].line, 8)

    def test_objc_swift_selector_and_header_import_verification(self) -> None:
        swiftc_info = discover_swiftc()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink/VoidLink-Bridging-Header.h", '#import "MissingHeader.h"\n')
            _write(
                root,
                "VoidLink/Diagnostics/Bridge/DiagnosticsObjCBridge.swift",
                """
import Foundation
@objcMembers
final class VLDiagnosticsBridge: NSObject {
    static func emit(level: Int32, event: String) {}
    static func requestFlushLogs() {}
}
""",
            )
            bad_m = _write(
                root,
                "VoidLink/CallerBad.m",
                "void f(void) { [VLDiagnosticsBridge bogusSelector:1]; }\n",
            )
            good_m = _write(
                root,
                "VoidLink/CallerGood.m",
                '#import "VoidLink-Swift.h"\nvoid g(int ok) { [VLDiagnosticsBridge emitWithLevel:1 event:(ok ? @"a" : @"b")]; [VLDiagnosticsBridge requestFlushLogs]; }\n',
            )
            bridge_res = check_swift_objc_bridge(root, [], [bad_m, good_m])
            self.assertEqual(bridge_res.status, CheckStatus.FAIL)
            bridge_rules = {(d.file, d.rule_id) for d in bridge_res.diagnostics}
            self.assertIn(("VoidLink/VoidLink-Bridging-Header.h", "bridging-header-missing-file"), bridge_rules)

            if not swiftc_info.available:
                self.skipTest("swiftc not installed")
            pbx = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/Diagnostics/Bridge/DiagnosticsObjCBridge.swift", "sourcecode.swift", ""),
                    ("VoidLink/CallerBad.m", "sourcecode.c.objc", ""),
                    ("VoidLink/CallerGood.m", "sourcecode.c.objc", ""),
                ],
                target_settings={"SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'},
            )
            interop_res = run_swift_objc_interop_check(root, swiftc_info, project_paths=[pbx])
            self.assertEqual(interop_res.status, CheckStatus.FAIL)
            rules = {(d.file, d.rule_id) for d in interop_res.diagnostics}
            self.assertIn(("VoidLink/CallerBad.m", "objc-swift-missing-header"), rules)
            self.assertIn(("VoidLink/CallerBad.m", "objc-swift-unknown-selector"), rules)
            self.assertFalse(any(f == "VoidLink/CallerGood.m" for f, _ in rules))

    def test_swift_frontend_parse_catches_real_syntax_error(self) -> None:
        swiftc_info = discover_swiftc()
        if not swiftc_info.available:
            self.skipTest("swiftc not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad = _write(root, "VoidLink/BrokenSyntax.swift", "func broken( {\n    let x =\n}\n")
            res = run_swift_parse(root, [bad], swiftc_info)
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertGreater(res.error_count, 0)

    def test_clang_catches_real_c_syntax_error(self) -> None:
        clang_info = discover_clang()
        if not clang_info.available or not clang_info.path:
            self.skipTest("clang not installed")
        with tempfile.TemporaryDirectory() as tmp:
            bad_c = _write(pathlib.Path(tmp), "bad.c", "int f(void) { return UNDEFINED_ENUM_CONST; }\n")
            proc = subprocess.run(
                [clang_info.path, "-fsyntax-only", "-x", "c", "-std=c11", str(bad_c)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("UNDEFINED_ENUM_CONST", proc.stderr)

    def test_api_availability_warning_and_guard_exception(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink.xcodeproj/project.pbxproj", "IPHONEOS_DEPLOYMENT_TARGET = 14.0;\n")
            unguarded = _write(
                root,
                "VoidLink/Unguarded.swift",
                "import SwiftUI\nstruct U: View { var body: some View { NavigationStack { EmptyView() } } }\n",
            )
            guarded = _write(
                root,
                "VoidLink/Guarded.swift",
                "import SwiftUI\nstruct G: View { var body: some View { if #available(iOS 16.0, *) { NavigationStack { EmptyView() } } else { EmptyView() } } }\n",
            )
            res = check_swiftui_and_imports(root, [unguarded, guarded])
            warns = [d for d in res.diagnostics if d.rule_id == "swift-api-availability"]
            self.assertEqual(len(warns), 1)
            self.assertEqual(warns[0].file, "VoidLink/Unguarded.swift")

    def test_xcode_target_membership_detects_unregistered_source(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink.xcodeproj/project.pbxproj", "{ }\n")
            _write(root, "VoidLink/Diagnostics/OrphanLogger.swift", "import Foundation\n")
            res = check_xcode_project_and_resources(root)
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(any(d.rule_id == "xcode-target-membership" and "OrphanLogger.swift" in d.message for d in res.diagnostics))

    def test_report_never_marks_unavailable_or_unsupported_as_pass(self) -> None:
        report = ValidationReport(
            mode="deep",
            host_os="Windows 11",
            scope_description="Full",
            total_duration_sec=1.2,
            results=[
                CheckResult(name="a", tool="t", status=CheckStatus.PASS, duration_sec=0.2, summary="ok"),
                CheckResult(name="b", tool="t", status=CheckStatus.UNAVAILABLE, duration_sec=0.1, summary="missing", required=False),
                CheckResult(name="c", tool="t", status=CheckStatus.UNSUPPORTED, duration_sec=0.0, summary="macos only", required=False),
            ],
            exit_code=0,
        )
        parsed = json.loads(report.to_json())
        self.assertEqual(parsed["status_counts"]["PASS"], 1)
        self.assertEqual(parsed["status_counts"]["UNAVAILABLE"], 1)
        self.assertEqual(parsed["status_counts"]["UNSUPPORTED"], 1)

    def test_swift_non_escaping_closure_captured_by_optional_or_async_closure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Negative case: exact LogStorageManager.swift bug pattern (Optional closure parameter is @escaping)
            bad = _write(
                root,
                "VoidLink/BadStorage.swift",
                (
                    "import Foundation\n"
                    "final class BadStorage {\n"
                    "    func streamEvents(filter: (Int) -> Bool, onEvent: (Int) throws -> Void) throws {\n"
                    "        _ = parseLocked(limit: nil) { ev in\n"
                    "            guard filter(ev) else { return false }\n"
                    "            try? onEvent(ev)\n"
                    "            return false\n"
                    "        }\n"
                    "    }\n"
                    "    private func parseLocked(limit: Int?, filter: ((Int) -> Bool)?) -> Int { 0 }\n"
                    "}\n"
                ),
            )
            # Positive case: fixed synchronous non-escaping helper
            good = _write(
                root,
                "VoidLink/GoodStorage.swift",
                (
                    "import Foundation\n"
                    "final class GoodStorage {\n"
                    "    func streamEvents(filter: (Int) -> Bool, onEvent: (Int) throws -> Void) throws {\n"
                    "        try forEachLocked { ev in\n"
                    "            guard filter(ev) else { return }\n"
                    "            try onEvent(ev)\n"
                    "        }\n"
                    "    }\n"
                    "    private func forEachLocked(body: (Int) throws -> Void) throws {}\n"
                    "}\n"
                ),
            )
            res = check_swiftui_and_imports(root, [bad, good])
            errs = [(d.file, d.rule_id, d.message) for d in res.diagnostics if d.rule_id == "swift-non-escaping-closure-capture"]
            self.assertEqual(len(errs), 2)
            self.assertTrue(all(f == "VoidLink/BadStorage.swift" for f, _, _ in errs))
            self.assertTrue(any("'filter'" in msg for _, _, msg in errs))
            self.assertTrue(any("'onEvent'" in msg for _, _, msg in errs))

    def test_ast_grep_os_unfair_lock_address_rule(self) -> None:
        ag = discover_ast_grep()
        if not ag.available:
            self.skipTest("ast-grep not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad = _write(
                root,
                "VoidLink/BadLock.swift",
                "import os\nclass C { var lock = os_unfair_lock_s(); func f() { os_unfair_lock_lock(&lock); os_unfair_lock_unlock(&lock) } }\n",
            )
            good = _write(
                root,
                "VoidLink/GoodLock.swift",
                "import os\nclass C { let storage = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1); func f() { os_unfair_lock_lock(storage); os_unfair_lock_unlock(storage) } }\n",
            )
            res = run_ast_grep(REPO_ROOT, [bad, good], ag)
            hits = [(d.file, d.rule_id) for d in res.diagnostics if d.rule_id == "swift-os-unfair-lock-address"]
            self.assertEqual(len(hits), 2)
            self.assertTrue(all(f.endswith("BadLock.swift") for f, _ in hits))

    def test_objc_header_subpath_not_found_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
                "typedef enum { VL_LOG_LEVEL_INFO = 2 } VLLogLevel;\nvoid vl_log_c(int x);\n",
            )
            bad_logger_h = _write(
                root,
                "VoidLink/Utility/Logger.h",
                '#import "Diagnostics/Bridge/NativeLogBridge.h"\n',
            )
            good_logger_h = _write(
                root,
                "VoidLink/Utility/GoodLogger.h",
                '#import "../Diagnostics/Bridge/NativeLogBridge.h"\n',
            )
            res = check_objc_enums_and_macros(root, [bad_logger_h, good_logger_h])
            rules = {(d.file, d.rule_id) for d in res.diagnostics}
            self.assertIn(("VoidLink/Utility/Logger.h", "objc-header-subpath-not-found"), rules)
            self.assertNotIn(("VoidLink/Utility/GoodLogger.h", "objc-header-subpath-not-found"), rules)

    def test_swift_missing_uikit_and_coregraphics_imports_in_tests(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bad_ui = _write(root, "VoidLinkTests/BadUI.swift", "import XCTest\nlet e = UIEdgeInsets.zero\n")
            bad_cg = _write(root, "VoidLinkTests/BadCG.swift", "import XCTest\nlet r = CGRect.zero\n")
            good = _write(root, "VoidLinkTests/Good.swift", "import UIKit\nimport XCTest\nlet e = UIEdgeInsets.zero\nlet r = CGRect.zero\n")
            res = check_swiftui_and_imports(root, [bad_ui, bad_cg, good])
            hits = {d.file for d in res.diagnostics if d.rule_id == "swift-missing-framework-import"}
            self.assertEqual(hits, {"VoidLinkTests/BadUI.swift", "VoidLinkTests/BadCG.swift"})

    def test_build_ios_deps_openssl_split_arch_detector(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink.xcodeproj/project.pbxproj", "{ }\n")
            _write(
                root,
                "BuildScripts/build-ios-deps.sh",
                './Configure iossimulator-xcrun \\\n  no-asm \\\n  -arch "${TARGET_ARCH}" \\\n  --prefix=/tmp\nmake\n',
            )
            res = check_xcode_project_and_resources(root)
            self.assertTrue(any(d.rule_id == "build-openssl-configure-split-arch" for d in res.diagnostics))

    def _make_synthetic_pbxproj(
        self,
        root: pathlib.Path,
        sources: list[tuple[str, str, str]],
        target_settings: dict[str, str] | None = None,
        project_settings: dict[str, str] | None = None,
    ) -> pathlib.Path:
        """Builds a realistic minimal Xcode project.pbxproj for ObjC++ compatibility tests.

        sources: list of (rel_path, file_type, compiler_flags)
        """
        file_ref_lines = []
        build_file_lines = []
        phase_file_lines = []
        for idx, (rel_path, ftype, cflags) in enumerate(sources, start=1):
            fr_id = f"AA000000000000000000{idx:04X}"
            bf_id = f"BB000000000000000000{idx:04X}"
            name = pathlib.Path(rel_path).name
            file_ref_lines.append(
                f'\t\t{fr_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = "{rel_path}"; sourceTree = "<group>"; }};'
            )
            settings_part = f' settings = {{COMPILER_FLAGS = "{cflags}"; }};' if cflags else ""
            build_file_lines.append(
                f"\t\t{bf_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fr_id} /* {name} */;{settings_part} }};"
            )
            phase_file_lines.append(f"\t\t\t\t{bf_id} /* {name} in Sources */,")

        def _fmt_settings(d: dict[str, str]) -> str:
            return "\n".join(f"\t\t\t\t{k} = {v};" for k, v in d.items())

        proj_bs = _fmt_settings(project_settings or {"CLANG_ENABLE_MODULES": "YES"})
        targ_bs = _fmt_settings(target_settings or {"CLANG_ENABLE_MODULES": "YES"})

        pbx = "\n".join([
            "// !$*UTF8*$!",
            "{",
            "\tobjects = {",
            "/* Begin PBXBuildFile section */",
            *build_file_lines,
            "/* End PBXBuildFile section */",
            "/* Begin PBXFileReference section */",
            *file_ref_lines,
            "/* End PBXFileReference section */",
            "/* Begin PBXNativeTarget section */",
            "\t\tCC0000000000000000000001 /* DemoApp */ = {",
            "\t\t\tisa = PBXNativeTarget;",
            "\t\t\tbuildConfigurationList = DD0000000000000000000002 /* Build configuration list */;",
            "\t\t\tbuildPhases = (",
            "\t\t\t\tEE0000000000000000000001 /* Sources */,",
            "\t\t\t);",
            "\t\t\tname = DemoApp;",
            "\t\t};",
            "/* End PBXNativeTarget section */",
            "/* Begin PBXProject section */",
            "\t\tFF0000000000000000000001 /* Project object */ = {",
            "\t\t\tisa = PBXProject;",
            "\t\t\tbuildConfigurationList = DD0000000000000000000001 /* Build configuration list */;",
            "\t\t};",
            "/* End PBXProject section */",
            "/* Begin PBXSourcesBuildPhase section */",
            "\t\tEE0000000000000000000001 /* Sources */ = {",
            "\t\t\tisa = PBXSourcesBuildPhase;",
            "\t\t\tfiles = (",
            *phase_file_lines,
            "\t\t\t);",
            "\t\t};",
            "/* End PBXSourcesBuildPhase section */",
            "/* Begin XCBuildConfiguration section */",
            "\t\t110000000000000000000001 /* Release */ = {",
            "\t\t\tisa = XCBuildConfiguration;",
            "\t\t\tbuildSettings = {",
            proj_bs,
            "\t\t\t};",
            "\t\t\tname = Release;",
            "\t\t};",
            "\t\t110000000000000000000002 /* Release */ = {",
            "\t\t\tisa = XCBuildConfiguration;",
            "\t\t\tbuildSettings = {",
            targ_bs,
            "\t\t\t};",
            "\t\t\tname = Release;",
            "\t\t};",
            "/* End XCBuildConfiguration section */",
            "/* Begin XCConfigurationList section */",
            "\t\tDD0000000000000000000001 /* Project configs */ = {",
            "\t\t\tisa = XCConfigurationList;",
            "\t\t\tbuildConfigurations = (",
            "\t\t\t\t110000000000000000000001 /* Release */,",
            "\t\t\t);",
            "\t\t};",
            "\t\tDD0000000000000000000002 /* Target configs */ = {",
            "\t\t\tisa = XCConfigurationList;",
            "\t\t\tbuildConfigurations = (",
            "\t\t\t\t110000000000000000000002 /* Release */,",
            "\t\t\t);",
            "\t\t};",
            "/* End XCConfigurationList section */",
            "\t};",
            "}",
        ])
        return _write(root, "DemoApp.xcodeproj/project.pbxproj", pbx)

    def test_objcpp_direct_indirect_multilayer_and_swift_bridging_at_import(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # 1) Direct @import in .mm
            _write(root, "VoidLink/Direct.mm", "@import Metal;\n")
            # 2) Indirect 1-hop header
            _write(root, "VoidLink/OneHop.h", "@import CoreHaptics;\n")
            _write(root, "VoidLink/Indirect.mm", '#import "OneHop.h"\n')
            # 3) Multi-layer transitive header chain: Multi.mm -> Layer1.h -> Layer2.h -> Leaf.h
            _write(root, "VoidLink/Leaf.h", "@import AVFoundation;\n")
            _write(root, "VoidLink/Layer2.h", '#include "Leaf.h"\n')
            _write(root, "VoidLink/Layer1.h", '#import "Layer2.h"\n')
            _write(root, "VoidLink/Multi.mm", '#import "Layer1.h"\n')
            # 4) Generated Swift interface header -> Bridging Header -> ObjC header with @import
            _write(root, "VoidLink/BridgedMod.h", "@import GameController;\n")
            _write(root, "VoidLink/DemoApp-Bridging-Header.h", '#import "BridgedMod.h"\n')
            _write(root, "VoidLink/Helper.swift", "import Foundation\n")
            _write(root, "VoidLink/SwiftConsumer.mm", '#import "DemoApp-Swift.h"\n')
            # 5) Pure Objective-C .m importing DemoApp-Swift.h (LEGAL under CLANG_ENABLE_MODULES = YES)
            _write(root, "VoidLink/ObjCConsumer.m", '#import "DemoApp-Swift.h"\n')

            pbx = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/Direct.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/Indirect.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/Multi.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/SwiftConsumer.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/ObjCConsumer.m", "sourcecode.c.objc", ""),
                    ("VoidLink/Helper.swift", "sourcecode.swift", ""),
                ],
                target_settings={
                    "CLANG_ENABLE_MODULES": "YES",
                    "SWIFT_OBJC_BRIDGING_HEADER": '"VoidLink/DemoApp-Bridging-Header.h"',
                    "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"DemoApp-Swift.h"',
                },
            )
            res = run_objcpp_compatibility_check(root, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            at_diags = [d for d in res.diagnostics if d.rule_id == "objcpp-at-import-without-cxx-modules"]
            msgs = "\n".join(d.message for d in at_diags)
            self.assertEqual(len(at_diags), 4)
            self.assertIn("VoidLink/Direct.mm", msgs)
            self.assertIn("VoidLink/Indirect.mm -> VoidLink/OneHop.h", msgs)
            self.assertIn("VoidLink/Multi.mm -> VoidLink/Layer1.h -> VoidLink/Layer2.h -> VoidLink/Leaf.h", msgs)
            self.assertIn("VoidLink/SwiftConsumer.mm -> DemoApp-Swift.h [generated] -> VoidLink/DemoApp-Bridging-Header.h -> VoidLink/BridgedMod.h", msgs)
            self.assertNotIn("ObjCConsumer.m", msgs)

    def test_objcpp_circular_includes_terminate_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Clean cycle: CleanCycle.mm -> CleanA.h -> CleanB.h -> CleanA.h
            _write(root, "VoidLink/CleanA.h", '#import "CleanB.h"\n')
            _write(root, "VoidLink/CleanB.h", '#include "CleanA.h"\n')
            _write(root, "VoidLink/CleanCycle.mm", '#import "CleanA.h"\n')

            # Cycle reaching @import: BadCycle.mm -> BadA.h -> BadB.h -> BadA.h (+ @import)
            _write(root, "VoidLink/BadA.h", '#import "BadB.h"\n')
            _write(root, "VoidLink/BadB.h", '#import "BadA.h"\n@import Metal;\n')
            _write(root, "VoidLink/BadCycle.mm", '#import "BadA.h"\n')

            pbx = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/CleanCycle.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/BadCycle.mm", "sourcecode.cpp.objcpp", ""),
                ],
            )
            res = run_objcpp_compatibility_check(root, project_paths=[pbx])
            at_diags = [d for d in res.diagnostics if d.rule_id == "objcpp-at-import-without-cxx-modules"]
            self.assertEqual(len(at_diags), 1)
            self.assertIn("VoidLink/BadCycle.mm -> VoidLink/BadA.h -> VoidLink/BadB.h", at_diags[0].message)

    def test_objcpp_respects_legitimate_cxx_modules_target_and_file_flags(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "VoidLink/UsesMod.h", "@import Metal;\n")
            _write(root, "VoidLink/TargetEnabled.mm", '#import "UsesMod.h"\n')
            _write(root, "VoidLink/FileEnabled.mm", '#import "UsesMod.h"\n')
            _write(root, "VoidLink/FileDisabledOverride.mm", '#import "UsesMod.h"\n')

            # Case 1: Target enables -fcxx-modules in OTHER_CPLUSPLUSFLAGS -> PASS, except file overriding -fno-cxx-modules
            pbx_target = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/TargetEnabled.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/FileDisabledOverride.mm", "sourcecode.cpp.objcpp", "-fno-cxx-modules"),
                ],
                target_settings={
                    "CLANG_ENABLE_MODULES": "YES",
                    "OTHER_CPLUSPLUSFLAGS": '("-fcxx-modules")',
                },
            )
            res_target = run_objcpp_compatibility_check(root, project_paths=[pbx_target])
            at_target = [d for d in res_target.diagnostics if d.rule_id == "objcpp-at-import-without-cxx-modules"]
            self.assertEqual(len(at_target), 1)
            self.assertIn("FileDisabledOverride.mm", at_target[0].message)

            # Case 2: Target does NOT enable -fcxx-modules, but per-file COMPILER_FLAGS enables it -> PASS
            pbx_file = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/FileEnabled.mm", "sourcecode.cpp.objcpp", "-fcxx-modules"),
                ],
                target_settings={"CLANG_ENABLE_MODULES": "YES"},
            )
            res_file = run_objcpp_compatibility_check(root, project_paths=[pbx_file])
            self.assertEqual(res_file.status, CheckStatus.PASS)
            self.assertEqual(res_file.error_count, 0)

    def test_cross_language_extern_c_linkage_and_impl_parity(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Negative: header shared between .m and .mm has free function outside extern "C" + missing impl
            _write(
                root,
                "VoidLink/BadShared.h",
                (
                    "#ifdef __cplusplus\nextern \"C\" {\n#endif\n"
                    "void bridge_missing_impl(int a);\n"
                    "void bridge_param_mismatch(int a, int b);\n"
                    "#ifdef __cplusplus\n}\n#endif\n"
                    "#ifdef __OBJC__\n"
                    "void bridge_unwrapped_objc(int level, NSString *fmt);\n"
                    "#endif\n"
                ),
            )
            _write(
                root,
                "VoidLink/BadShared.m",
                (
                    '#import "BadShared.h"\n'
                    "void bridge_param_mismatch(int a) { (void)a; }\n"
                    "void bridge_unwrapped_objc(int level, NSString *fmt) { (void)level; (void)fmt; }\n"
                ),
            )
            _write(root, "VoidLink/CppCaller.mm", '#import "BadShared.h"\n')

            # Positive: properly wrapped extern "C" with exact definition parity
            _write(
                root,
                "VoidLink/GoodShared.h",
                (
                    "#ifdef __cplusplus\nextern \"C\" {\n#endif\n"
                    "void good_bridge_fn(int a, int b);\n"
                    "#ifdef __cplusplus\n}\n#endif\n"
                ),
            )
            _write(
                root,
                "VoidLink/GoodShared.m",
                '#import "GoodShared.h"\nvoid good_bridge_fn(int a, int b) { (void)a; (void)b; }\n',
            )
            _write(root, "VoidLink/GoodCppCaller.mm", '#import "GoodShared.h"\n')

            pbx = self._make_synthetic_pbxproj(
                root,
                sources=[
                    ("VoidLink/BadShared.m", "sourcecode.c.objc", ""),
                    ("VoidLink/CppCaller.mm", "sourcecode.cpp.objcpp", ""),
                    ("VoidLink/GoodShared.m", "sourcecode.c.objc", ""),
                    ("VoidLink/GoodCppCaller.mm", "sourcecode.cpp.objcpp", ""),
                ],
            )
            res = run_objcpp_compatibility_check(root, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            found = {(d.file, d.rule_id) for d in res.diagnostics}
            self.assertIn(("VoidLink/BadShared.h", "cross-lang-missing-extern-c"), found)
            self.assertIn(("VoidLink/BadShared.h", "cross-lang-missing-impl"), found)
            self.assertIn(("VoidLink/BadShared.h", "cross-lang-param-count-mismatch"), found)
            self.assertFalse(any(f == "VoidLink/GoodShared.h" for f, _ in found))


class SwiftObjCInteropTests(unittest.TestCase):
    """Positive & negative regression suite for compiler-AST-backed Swift <-> ObjC interop checking."""

    @staticmethod
    def _make_multi_target_pbxproj(
        root: pathlib.Path,
        targets: list[tuple[str, list[tuple[str, str]], dict[str, str]]],
    ) -> pathlib.Path:
        """Builds a minimal multi-target project.pbxproj for testing Target Membership & iOS/tvOS isolation."""
        build_file_lines: list[str] = []
        file_ref_lines: list[str] = []
        target_lines: list[str] = []
        phase_lines: list[str] = []
        cfg_lines: list[str] = [
            "\t\t100000000000000000000001 /* Release */ = {",
            "\t\t\tisa = XCBuildConfiguration;",
            "\t\t\tbuildSettings = { CLANG_ENABLE_MODULES = YES; };",
            "\t\t\tname = Release;",
            "\t\t};",
        ]
        cfg_list_lines: list[str] = [
            "\t\t200000000000000000000001 /* Project configs */ = {",
            "\t\t\tisa = XCConfigurationList;",
            "\t\t\tbuildConfigurations = ( 100000000000000000000001 /* Release */, );",
            "\t\t};",
        ]

        ref_by_path: dict[str, str] = {}
        ref_seq = 1
        bf_seq = 1
        for tidx, (tname, sources, settings) in enumerate(targets, start=1):
            phase_id = f"EE00000000000000000000{tidx:02d}"
            target_id = f"CC00000000000000000000{tidx:02d}"
            cfg_id = f"1100000000000000000000{tidx:02d}"
            cfg_list_id = f"DD00000000000000000000{tidx:02d}"

            phase_entries: list[str] = []
            for rel_path, file_type in sources:
                if rel_path not in ref_by_path:
                    ref_id = f"AA000000000000000000{ref_seq:04d}"
                    ref_seq += 1
                    ref_by_path[rel_path] = ref_id
                    fname = pathlib.Path(rel_path).name
                    file_ref_lines.append(
                        f'\t\t{ref_id} /* {fname} */ = {{isa = PBXFileReference; lastKnownFileType = {file_type}; path = "{rel_path}"; sourceTree = "<group>"; }};'
                    )
                bf_id = f"BB000000000000000000{bf_seq:04d}"
                bf_seq += 1
                fname = pathlib.Path(rel_path).name
                build_file_lines.append(
                    f"\t\t{bf_id} /* {fname} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref_by_path[rel_path]} /* {fname} */; }};"
                )
                phase_entries.append(f"\t\t\t\t{bf_id} /* {fname} in Sources */,")

            phase_lines.extend([
                f"\t\t{phase_id} /* Sources */ = {{",
                "\t\t\tisa = PBXSourcesBuildPhase;",
                "\t\t\tfiles = (",
                *phase_entries,
                "\t\t\t);",
                "\t\t};",
            ])
            bs_text = "\n".join(f"\t\t\t\t{k} = {v};" for k, v in settings.items())
            cfg_lines.extend([
                f"\t\t{cfg_id} /* Release */ = {{",
                "\t\t\tisa = XCBuildConfiguration;",
                "\t\t\tbuildSettings = {",
                bs_text,
                "\t\t\t};",
                "\t\t\tname = Release;",
                "\t\t};",
            ])
            cfg_list_lines.extend([
                f"\t\t{cfg_list_id} /* Target configs */ = {{",
                "\t\t\tisa = XCConfigurationList;",
                f"\t\t\tbuildConfigurations = ( {cfg_id} /* Release */, );",
                "\t\t};",
            ])
            target_lines.extend([
                f'\t\t{target_id} /* {tname} */ = {{',
                "\t\t\tisa = PBXNativeTarget;",
                f"\t\t\tbuildConfigurationList = {cfg_list_id} /* Target configs */;",
                f"\t\t\tbuildPhases = ( {phase_id} /* Sources */, );",
                f'\t\t\tname = "{tname}";',
                "\t\t};",
            ])

        pbx = "\n".join([
            "// !$*UTF8*$!",
            "{",
            "\tobjects = {",
            "/* Begin PBXBuildFile section */",
            *build_file_lines,
            "/* End PBXBuildFile section */",
            "/* Begin PBXFileReference section */",
            *file_ref_lines,
            "/* End PBXFileReference section */",
            "/* Begin PBXNativeTarget section */",
            *target_lines,
            "/* End PBXNativeTarget section */",
            "/* Begin PBXProject section */",
            "\t\tFF0000000000000000000001 /* Project object */ = {",
            "\t\t\tisa = PBXProject;",
            "\t\t\tbuildConfigurationList = 200000000000000000000001 /* Project configs */;",
            "\t\t};",
            "/* End PBXProject section */",
            "/* Begin PBXSourcesBuildPhase section */",
            *phase_lines,
            "/* End PBXSourcesBuildPhase section */",
            "/* Begin XCBuildConfiguration section */",
            *cfg_lines,
            "/* End XCBuildConfiguration section */",
            "/* Begin XCConfigurationList section */",
            *cfg_list_lines,
            "/* End XCConfigurationList section */",
            "\t};",
            "}",
        ])
        return _write(root, "InteropDemo.xcodeproj/project.pbxproj", pbx)

    def _require_swiftc(self):
        swiftc_info = discover_swiftc()
        if not swiftc_info.available:
            self.skipTest("swiftc not installed")
        return swiftc_info

    def test_swift_selector_synthesis_decl_cpp_preposition_rules(self) -> None:
        # 1. Exact Swift Decl.cpp + PartsOfSpeech.def preposition synthesis
        self.assertEqual(synthesize_swift_objc_selector("init", ["inStreamMode"], is_init=True), "initInStreamMode:")
        self.assertEqual(synthesize_swift_objc_selector("init", ["streamMode"], is_init=True), "initWithStreamMode:")
        self.assertEqual(synthesize_swift_objc_selector("init", ["fromFile", "encoding"], is_init=True), "initFromFile:encoding:")
        self.assertEqual(synthesize_swift_objc_selector("init", ["_"], is_init=True), "init:")
        self.assertEqual(synthesize_swift_objc_selector("init", [], is_init=True), "init")
        self.assertEqual(synthesize_swift_objc_selector("load", ["at"], is_init=False), "loadAt:")
        self.assertEqual(synthesize_swift_objc_selector("load", ["withData"], is_init=False), "loadWithData:")
        self.assertEqual(synthesize_swift_objc_selector("load", ["data"], is_init=False), "loadWithData:")
        self.assertEqual(synthesize_swift_objc_selector("presentIn", ["mode"], is_init=False), "presentInMode:")
        self.assertEqual(synthesize_swift_objc_selector("save", ["data"], is_init=False, is_throws=True), "saveWithData:error:")
        self.assertEqual(synthesize_swift_objc_selector("fetch", [], is_init=False, is_async=True), "fetchWithCompletionHandler:")

    def test_ci19_diagnostics_vc_preposition_repro_and_explicit_objc_fix(self) -> None:
        swiftc = self._require_swiftc()
        # Unfixed: `@objc init(inStreamMode: Bool = false)` synthesizes `initInStreamMode:`, NOT `initWithInStreamMode:`
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/DiagnosticsViewController.swift",
                """
import UIKit
@objc class DiagnosticsViewController: UIViewController {
    @objc init(inStreamMode: Bool = false) { super.init(nibName: nil, bundle: nil) }
    @objc required init?(coder: NSCoder) { fatalError() }
}
""",
            )
            _write(
                root,
                "VoidLink/StreamFrameViewController.m",
                """
#import "VoidLink-Swift.h"
void openDiag(void) {
    DiagnosticsViewController *vc = [[DiagnosticsViewController alloc] initWithInStreamMode:YES];
    (void)vc;
}
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [("VoidLink", [("VoidLink/DiagnosticsViewController.swift", "sourcecode.swift"), ("VoidLink/StreamFrameViewController.m", "sourcecode.c.objc")], {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'})],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(
                any(d.rule_id == "objc-swift-preposition-selector-mismatch" and "initInStreamMode:" in d.message for d in res.diagnostics),
                msg=str([d.format_text() for d in res.diagnostics]),
            )

        # Fixed: explicit `@objc(initWithInStreamMode:)` exports exact selector `initWithInStreamMode:`
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/DiagnosticsViewController.swift",
                """
import UIKit
@objc class DiagnosticsViewController: UIViewController {
    @objc(initWithInStreamMode:)
    init(inStreamMode: Bool = false) { super.init(nibName: nil, bundle: nil) }
    @objc required init?(coder: NSCoder) { fatalError() }
}
""",
            )
            _write(
                root,
                "VoidLink/StreamFrameViewController.m",
                """
#import "VoidLink-Swift.h"
void openDiag(void) {
    DiagnosticsViewController *vc = [[DiagnosticsViewController alloc] initWithInStreamMode:YES];
    (void)vc;
}
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [("VoidLink", [("VoidLink/DiagnosticsViewController.swift", "sourcecode.swift"), ("VoidLink/StreamFrameViewController.m", "sourcecode.c.objc")], {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'})],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.PASS, msg=str([d.format_text() for d in res.diagnostics]))

    def test_default_params_unknown_selector_class_vs_instance_and_arity(self) -> None:
        swiftc = self._require_swiftc()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/Worker.swift",
                """
import Foundation
@objcMembers
final class Worker: NSObject {
    init(timeout: Int32 = 30) { super.init() }
    static func sharedVersion() -> Int32 { 1 }
    func send(level: Int32, tag: String = "core") {}
    private func secretHelper() {}
    func unexportable(count: Int?) {}
}
""",
            )
            _write(
                root,
                "VoidLink/Caller.m",
                """
#import "VoidLink-Swift.h"
@interface Caller : NSObject
@end
@implementation Caller
- (void)run {
    Worker *good = [[Worker alloc] initWithTimeout:10];
    [good sendWithLevel:1 tag:@"ok"];
    [Worker sharedVersion];

    // Negative cases:
    Worker *badDefaultInit = [[Worker alloc] init];
    [good sendWithLevel:1];
    [good nonexistentMethod];
    [good sharedVersion];
    [Worker sendWithLevel:1 tag:@"wrong"];
    [good secretHelper];
    [good unexportableWithCount:nil];
    (void)badDefaultInit;
}
@end
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [("VoidLink", [("VoidLink/Worker.swift", "sourcecode.swift"), ("VoidLink/Caller.m", "sourcecode.c.objc")], {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'})],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            rules = {d.rule_id for d in res.diagnostics}
            self.assertIn("objc-swift-default-arg-not-exported", rules)
            self.assertIn("objc-swift-selector-mismatch", rules)
            self.assertIn("objc-swift-unknown-selector", rules)
            self.assertIn("objc-swift-class-called-as-instance", rules)
            self.assertIn("objc-swift-instance-called-as-class", rules)
            self.assertIn("objc-swift-unexported-member", rules)
            # Good calls on lines 7-9 must NOT be flagged
            bad_lines = {d.line for d in res.diagnostics}
            self.assertNotIn(7, bad_lines)
            self.assertNotIn(8, bad_lines)
            self.assertNotIn(9, bad_lines)

    def test_inheritance_extensions_properties_and_multiline_messages(self) -> None:
        swiftc = self._require_swiftc()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/Hierarchy.swift",
                """
import Foundation
@objcMembers
class BaseService: NSObject {
    func baseAction(code: Int32) {}
    let readOnlyId: String = "id"
    var mutableFlag: Bool = false
    private(set) var lockedCount: Int32 = 0
}
@objcMembers
final class ChildService: BaseService {}
@objc extension ChildService {
    func extendedAction(first: Int32, second: String) {}
}
""",
            )
            _write(
                root,
                "VoidLink/UseHierarchy.m",
                """
#import "VoidLink-Swift.h"
@interface UseHierarchy : NSObject
@end
@implementation UseHierarchy
- (void)exercise {
    ChildService *svc = [[ChildService alloc] init];
    [svc baseActionWithCode:42];
    [svc extendedActionWithFirst:1
                          second:@"hello"];
    NSString *rid = svc.readOnlyId;
    svc.mutableFlag = YES;
    int32_t c = svc.lockedCount;
    (void)rid; (void)c;

    // Negative: writing read-only `let` & `private(set) var`, plus bad multi-line selector
    svc.readOnlyId = @"nope";
    svc.lockedCount = 9;
    [svc setReadOnlyId:@"nope"];
    [svc extendedActionWithFirst:1
                      wrongLabel:@"bad"];
}
@end
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [("VoidLink", [("VoidLink/Hierarchy.swift", "sourcecode.swift"), ("VoidLink/UseHierarchy.m", "sourcecode.c.objc")], {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'})],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            # Lines 7-13 are all legal (init, inherited baseAction, multi-line extension, prop reads, mutable write)
            err_lines = {d.line for d in res.diagnostics}
            for ok_line in (7, 8, 9, 10, 11, 12, 13):
                self.assertNotIn(ok_line, err_lines, msg=str([d.format_text() for d in res.diagnostics]))
            # Lines 17, 18, 19 (readonly writes) and 20 (multi-line wrong label) MUST fail
            self.assertIn(17, err_lines)
            self.assertIn(18, err_lines)
            self.assertIn(19, err_lines)
            self.assertIn(20, err_lines)

    def test_target_membership_and_ios_vs_tvos_conditional_compilation(self) -> None:
        swiftc = self._require_swiftc()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Class only compiled on iOS (`#if !os(tvOS)`), and another class only in Target A
            _write(
                root,
                "VoidLink/IOSOnlyWidget.swift",
                """
import Foundation
#if !os(tvOS)
@objcMembers
final class IOSOnlyWidget: NSObject {
    static func ping() {}
}
#endif
""",
            )
            _write(
                root,
                "VoidLink/TargetAOnly.swift",
                """
import Foundation
@objcMembers
final class TargetAOnly: NSObject {
    static func hello() {}
}
""",
            )
            # Shared ObjC file compiled in BOTH iOS and tvOS targets:
            # - Line 6: guarded with `#if !TARGET_OS_TV` (VALID in both!)
            # - Line 9: unguarded call to `IOSOnlyWidget` (VALID on iOS, FAILS on tvOS!)
            _write(
                root,
                "VoidLink/SharedCaller.m",
                """
#import "VoidLink-Swift.h"
void callShared(void) {
#if !TARGET_OS_TV
    [IOSOnlyWidget ping];
#endif
    [IOSOnlyWidget ping];
}
""",
            )
            # ObjC file in Target B calling TargetAOnly (FAILS due to Target Membership!)
            _write(
                root,
                "VoidLink/ExtensionCaller.m",
                """
#import "VoidLinkExt-Swift.h"
void callExt(void) {
    [TargetAOnly hello];
}
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [
                    (
                        "VoidLink",
                        [
                            ("VoidLink/IOSOnlyWidget.swift", "sourcecode.swift"),
                            ("VoidLink/TargetAOnly.swift", "sourcecode.swift"),
                            ("VoidLink/SharedCaller.m", "sourcecode.c.objc"),
                        ],
                        {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'},
                    ),
                    (
                        "VoidLink TV",
                        [
                            ("VoidLink/IOSOnlyWidget.swift", "sourcecode.swift"),
                            ("VoidLink/SharedCaller.m", "sourcecode.c.objc"),
                        ],
                        {"SDKROOT": "appletvos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'},
                    ),
                    (
                        "VoidLinkExt",
                        [
                            ("VoidLink/ExtensionCaller.m", "sourcecode.c.objc"),
                        ],
                        {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLinkExt-Swift.h"'},
                    ),
                ],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            hits = [(d.file, d.line, d.rule_id, d.message) for d in res.diagnostics]
            # 1) tvOS unguarded line 7 MUST fail with objc-swift-symbol-not-in-target
            self.assertTrue(
                any(f == "VoidLink/SharedCaller.m" and ln == 7 and rid == "objc-swift-symbol-not-in-target" and "tvos" in msg for f, ln, rid, msg in hits),
                msg=str(hits),
            )
            # 2) Guarded line 5 MUST NOT fail on tvOS or iOS
            self.assertFalse(any(f == "VoidLink/SharedCaller.m" and ln == 5 for f, ln, _, _ in hits))
            # 3) Target B calling Target A class MUST fail with objc-swift-symbol-not-in-target
            self.assertTrue(
                any(f == "VoidLink/ExtensionCaller.m" and rid == "objc-swift-symbol-not-in-target" and "TargetAOnly" in msg for f, _, rid, msg in hits),
                msg=str(hits),
            )

    def test_external_framework_dynamic_calls_and_unverifiable_superclass_tracking(self) -> None:
        swiftc = self._require_swiftc()
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/CustomPanelVC.swift",
                """
import UIKit
@objc class CustomPanelVC: UIViewController {
    @objc func refreshPanel() {}
}
""",
            )
            _write(
                root,
                "VoidLink/HostScreen.m",
                """
#import "VoidLink-Swift.h"
@interface HostScreen : UIViewController
@end
@implementation HostScreen
- (void)showPanel {
    CustomPanelVC *panel = [[CustomPanelVC alloc] init];
    [panel refreshPanel];
    // Inherited from external UIKit superclass UIViewController -> tracked as unverifiable, NOT false positive
    panel.modalPresentationStyle = 0;
    [panel loadViewIfNeeded];
    // External system framework & dynamic runtime calls -> 0 false positives
    id dynObj = panel;
    [dynObj performSelector:@selector(anythingDynamic)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"T" message:@"M" preferredStyle:0];
    (void)alert;
}
- (void)otherMethodShadowing {
    // Local variable named `panel` typed as UIView must NOT inherit CustomPanelVC from previous method
    UIView *panel = [[UIView alloc] init];
    panel.alpha = 0.5;
}
@end
""",
            )
            pbx = self._make_multi_target_pbxproj(
                root,
                [("VoidLink", [("VoidLink/CustomPanelVC.swift", "sourcecode.swift"), ("VoidLink/HostScreen.m", "sourcecode.c.objc")], {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'})],
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.PASS, msg=res.summary + "\n" + "\n".join(res.notes) + "\n" + "\n".join(d.format_text() for d in res.diagnostics))
            self.assertEqual(res.error_count, 0)
            # Explicitly tracks the 2 inherited UIViewController calls (`modalPresentationStyle`, `loadViewIfNeeded`) as unverifiable
            self.assertIn("2 external-superclass call(s) unverifiable without Apple SDK", res.summary)


class SwiftObjCInteropFailClosedAndCrossPlatformTests(unittest.TestCase):
    """Fail-closed error handling, cache invalidation, and cross-version Swift AST format regression tests."""

    @staticmethod
    def _make_fake_frontend(root: pathlib.Path, name: str, py_script: str) -> ToolInfo:
        """Creates a real executable wrapper invoking Python (cross-platform Windows .cmd / POSIX sh)."""
        bin_dir = root / "fake-toolchain" / "usr" / "bin"
        bin_dir.mkdir(parents=True, exist_ok=True)
        py_file = bin_dir / f"{name}_impl.py"
        py_file.write_text(py_script, encoding="utf-8")
        if is_windows():
            fe = bin_dir / "swift-frontend.exe"
            # Note: _resolve_swift_frontend looks for sibling `swift-frontend.exe`; keep fake script as standalone `.cmd`
            # in its own directory so `_resolve_swift_frontend` falls back to our `.cmd` directly.
            cmd_dir = root / f"fake-{name}"
            cmd_dir.mkdir(parents=True, exist_ok=True)
            wrapper = cmd_dir / f"{name}.cmd"
            wrapper.write_text(f'@"{sys.executable}" "{py_file}" %*\r\n', encoding="utf-8")
            _ = fe
            return ToolInfo(
                name="swiftc",
                available=True,
                path=str(wrapper),
                version=f"FakeSwift 6.2 ({name})",
                runtime="native",
                required=True,
            )
        cmd_dir = root / f"fake-{name}"
        cmd_dir.mkdir(parents=True, exist_ok=True)
        wrapper = cmd_dir / name
        wrapper.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{py_file}" "$@"\n', encoding="utf-8")
        wrapper.chmod(wrapper.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return ToolInfo(
            name="swiftc",
            available=True,
            path=str(wrapper),
            version=f"FakeSwift 6.2 ({name})",
            runtime="native",
            required=True,
        )

    @staticmethod
    def _make_simple_project(
        root: pathlib.Path,
        swift_files: dict[str, str],
        objc_files: dict[str, str] | None = None,
    ) -> pathlib.Path:
        sources: list[tuple[str, str]] = []
        for rel, content in swift_files.items():
            _write(root, rel, content)
            sources.append((rel, "sourcecode.swift"))
        for rel, content in (objc_files or {}).items():
            _write(root, rel, content)
            sources.append((rel, "sourcecode.c.objc"))
        return SwiftObjCInteropTests._make_multi_target_pbxproj(
            root,
            [
                (
                    "VoidLink",
                    sources,
                    {"SDKROOT": "iphoneos", "SWIFT_OBJC_INTERFACE_HEADER_NAME": '"VoidLink-Swift.h"'},
                )
            ],
        )

    def test_compiler_unavailable_and_missing_binary_never_fail_open(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/A.swift": "@objc class A: NSObject {}\n"})

            # Case 1: ToolInfo reports unavailable
            unavail = ToolInfo(name="swiftc", available=False, required=True)
            res1 = run_swift_objc_interop_check(root, unavail, project_paths=[pbx])
            self.assertEqual(res1.status, CheckStatus.UNAVAILABLE)

            # Case 2: ToolInfo points to nonexistent binary
            missing = ToolInfo(
                name="swiftc",
                available=True,
                path=str(root / "does-not-exist" / "swift-frontend"),
                version="Swift 6.2",
            )
            res2 = run_swift_objc_interop_check(root, missing, project_paths=[pbx])
            self.assertEqual(res2.status, CheckStatus.UNAVAILABLE)
            self.assertTrue(any(d.rule_id == "swift-ast-compiler-not-found" for d in res2.diagnostics))
            self.assertFalse((root / ".local-check-cache" / "swift-ast-index").exists())

    def test_compiler_launch_failure_oserror_returns_unavailable(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/A.swift": "@objc class A: NSObject {}\n"})
            # Pointing to a directory (non-executable) triggers PermissionError/OSError on launch across Windows & POSIX
            bad_exec = root / "not-an-executable-dir"
            bad_exec.mkdir()
            broken = ToolInfo(name="swiftc", available=True, path=str(bad_exec), version="Swift 6.2")
            res = run_swift_objc_interop_check(root, broken, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.UNAVAILABLE)
            self.assertTrue(
                any(d.rule_id in {"swift-ast-compiler-launch-failed", "swift-ast-compiler-not-found"} for d in res.diagnostics),
                msg=str([d.format_text() for d in res.diagnostics]),
            )

    def test_compiler_timeout_fails_closed_and_skips_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/Slow.swift": "@objc class Slow: NSObject {}\n"})
            slow_tool = self._make_fake_frontend(root, "slow", "import time\ntime.sleep(3)\n")
            res = run_swift_objc_interop_check(root, slow_tool, project_paths=[pbx], timeout_sec=1)
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(any(d.rule_id == "swift-ast-compiler-timeout" for d in res.diagnostics))
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(cache_files, [])

    def test_compiler_nonzero_exit_fails_closed_and_skips_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/Crash.swift": "@objc class Crash: NSObject {}\n"})
            bad_tool = self._make_fake_frontend(
                root,
                "nonzero",
                "import sys\nsys.stderr.write('fatal: internal toolchain error\\n')\nsys.exit(2)\n",
            )
            res = run_swift_objc_interop_check(root, bad_tool, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(any(d.rule_id == "swift-ast-compiler-nonzero-exit" for d in res.diagnostics))
            self.assertIn("exit=2", res.diagnostics[0].message)
            self.assertIn("internal toolchain error", res.diagnostics[0].message)
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(cache_files, [])

    def test_compiler_unsupported_flag_returns_unsupported_and_skips_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/A.swift": "@objc class A: NSObject {}\n"})
            unsup_tool = self._make_fake_frontend(
                root,
                "unsup",
                (
                    "import sys\n"
                    "sys.stderr.write(\"error: experimental feature 'ParserASTGen' cannot be enabled in production compiler\\n\")\n"
                    "sys.exit(1)\n"
                ),
            )
            res = run_swift_objc_interop_check(root, unsup_tool, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.UNSUPPORTED)
            self.assertTrue(any(d.rule_id == "swift-ast-compiler-unsupported-flag" for d in res.diagnostics))
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(cache_files, [])

    def test_compiler_empty_output_fails_closed_and_skips_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/EmptyOut.swift": "@objc class EmptyOut: NSObject {}\n"})
            empty_tool = self._make_fake_frontend(root, "empty", "import sys\nsys.exit(0)\n")
            res = run_swift_objc_interop_check(root, empty_tool, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(any(d.rule_id == "swift-ast-empty-compiler-output" for d in res.diagnostics))
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(cache_files, [])

    def test_compiler_unparseable_ast_fails_closed_and_skips_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(root, {"VoidLink/Garbled.swift": "@objc class Garbled: NSObject {}\n"})
            garbled_tool = self._make_fake_frontend(
                root,
                "garbled",
                "import sys\nsys.stdout.write('NOT A VALID SWIFT AST DUMP\\n')\nsys.exit(0)\n",
            )
            res = run_swift_objc_interop_check(root, garbled_tool, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertTrue(any(d.rule_id == "swift-ast-unparseable-ast" for d in res.diagnostics))
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(cache_files, [])

    def test_cross_version_swift_ast_formats_and_stderr_ast_dump(self) -> None:
        # 1. Swift 5.9/5.10 style S-expression fixture: name before range, inline `access=`, `protocol_decl`, `api_name=`, `non_objc_attr`
        swift5_source = (
            "import Foundation\n"
            "@objcMembers class LegacyBox: NSObject {\n"
            "    @objc(initWithInMode:) init(inMode: Bool) {}\n"
            "    private func hidden() {}\n"
            "    @nonobjc func swiftOnly() {}\n"
            "    func run(at idx: Int32) {}\n"
            "}\n"
            "@objc protocol LegacyProto {\n"
            "    func ping()\n"
            "}\n"
        )
        swift5_dump = (
            '(source_file "/Users/runner/LegacyBox.swift"\n'
            '  (class_decl "LegacyBox" range=[/Users/runner/LegacyBox.swift:2:14 - line:7:1] @objcMembers\n'
            '    (constructor_decl "init(inMode:)" range=[/Users/runner/LegacyBox.swift:3:28 - line:3:48] @objc(initWithInMode:)\n'
            '      (parameter_list range=[/Users/runner/LegacyBox.swift:3:32 - line:3:45]\n'
            '        (parameter "inMode" api_name="inMode")))\n'
            '    (func_decl "hidden()" range=[/Users/runner/LegacyBox.swift:4:18 - line:4:28] access=private)\n'
            '    (func_decl "swiftOnly()" range=[/Users/runner/LegacyBox.swift:5:19 - line:5:32]\n'
            '      (non_objc_attr range=[/Users/runner/LegacyBox.swift:5:5 - line:5:13]))\n'
            '    (func_decl "run(at:)" range=[/Users/runner/LegacyBox.swift:6:10 - line:6:30]\n'
            '      (parameter_list range=[/Users/runner/LegacyBox.swift:6:13 - line:6:27]\n'
            '        (parameter "idx" api_name="at"))))\n'
            '  (protocol_decl "LegacyProto" range=[/Users/runner/LegacyBox.swift:8:16 - line:10:1] @objc\n'
            '    (func_decl "ping()" range=[/Users/runner/LegacyBox.swift:9:10 - line:9:16])))\n'
        )
        roots, has_sf = _parse_swift_dump_sexp(swift5_dump)
        self.assertTrue(has_sf)
        records = _build_types_from_ast(roots, swift5_source.splitlines(), "VoidLink/LegacyBox.swift")
        by_name = {r.objc_name: r for r in records}
        self.assertIn("LegacyBox", by_name)
        self.assertIn("LegacyProto", by_name)
        box_members = {m.swift_name: m for m in by_name["LegacyBox"].members}
        self.assertEqual(box_members["init(inMode:)"].selector, "initWithInMode:")
        self.assertEqual(box_members["run(at:)"].selector, "runAt:")
        self.assertEqual(box_members["hidden()"].certainty.value, "certain_not_exported")
        self.assertEqual(box_members["swiftOnly()"].certainty.value, "certain_not_exported")

        # 2. Compiler emitting AST on stderr (rather than stdout) still succeeds end-to-end
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(
                root,
                {"VoidLink/LegacyBox.swift": swift5_source},
                {
                    "VoidLink/UseLegacy.m": (
                        '#import "VoidLink-Swift.h"\n'
                        "void u(void) {\n"
                        "    LegacyBox *b = [[LegacyBox alloc] initWithInMode:YES];\n"
                        "    [b runAt:1];\n"
                        "}\n"
                    )
                },
            )
            stderr_tool = self._make_fake_frontend(
                root,
                "stderr_ast",
                f"import sys\nsys.stderr.write({swift5_dump!r})\nsys.exit(0)\n",
            )
            res = run_swift_objc_interop_check(root, stderr_tool, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.PASS, msg=res.summary + "\n" + "\n".join(d.format_text() for d in res.diagnostics))
            self.assertIn("Indexed 2 target-scoped Swift @objc type(s)", res.summary)

    def test_legitimate_empty_swift_declarations_passes_with_verified_ast(self) -> None:
        swiftc = discover_swiftc()
        if not swiftc.available:
            self.skipTest("swiftc not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Valid Swift file with no @objc classes/protocols — legitimately yields 0 indexed types
            pbx = self._make_simple_project(
                root,
                {"VoidLink/PureHelpers.swift": "// Pure Swift helpers\nimport Foundation\nfunc addOne(_ x: Int) -> Int { x + 1 }\n"},
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.PASS, msg=res.summary + "\n" + "\n".join(res.notes))
            self.assertIn("Indexed 0 target-scoped Swift @objc type(s)", res.summary)
            self.assertTrue(any("AST extraction: 1/1 succeeded" in n for n in res.notes))

    def test_partial_ast_extraction_failure_reports_incomplete_coverage_and_fails(self) -> None:
        swiftc = discover_swiftc()
        if not swiftc.available:
            self.skipTest("swiftc not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(
                root,
                {
                    "VoidLink/GoodType.swift": "import Foundation\n@objcMembers class GoodType: NSObject { static func ok() {} }\n",
                    "VoidLink/BrokenSyntax.swift": "import Foundation\n@objc class Broken { func oops( {\n",
                },
                {
                    "VoidLink/UseGood.m": '#import "VoidLink-Swift.h"\nvoid f(void) { [GoodType ok]; }\n',
                },
            )
            res = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res.status, CheckStatus.FAIL)
            self.assertIn("INCOMPLETE AST coverage (1/2 Swift job(s) succeeded, 1 failed)", res.summary)
            self.assertTrue(any(d.file == "VoidLink/BrokenSyntax.swift" for d in res.diagnostics))

    def test_corrupt_cache_and_compiler_version_change_invalidate_cache(self) -> None:
        swiftc = discover_swiftc()
        if not swiftc.available:
            self.skipTest("swiftc not installed")
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pbx = self._make_simple_project(
                root,
                {"VoidLink/CachedType.swift": "import Foundation\n@objcMembers class CachedType: NSObject { static func ping() {} }\n"},
                {"VoidLink/UseCached.m": '#import "VoidLink-Swift.h"\nvoid f(void) { [CachedType ping]; }\n'},
            )
            # 1. Cold run populates cache
            res1 = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res1.status, CheckStatus.PASS)
            self.assertTrue(any("hits=0, misses=1, invalidated=0" in n for n in res1.notes), msg=str(res1.notes))

            # 2. Warm run hits cache
            res2 = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res2.status, CheckStatus.PASS)
            self.assertTrue(any("hits=1, misses=0, invalidated=0" in n for n in res2.notes), msg=str(res2.notes))

            # 3. Corrupt cache JSON on disk -> invalidated and cleanly re-extracted
            cache_files = list((root / ".local-check-cache" / "swift-ast-index").glob("*.json"))
            self.assertEqual(len(cache_files), 1)
            cache_files[0].write_text("{not valid json", encoding="utf-8")
            res3 = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res3.status, CheckStatus.PASS)
            self.assertTrue(any("hits=0, misses=1, invalidated=1" in n for n in res3.notes), msg=str(res3.notes))

            # 4. Tamper schema_version inside cache -> invalidated and cleanly re-extracted
            data = json.loads(cache_files[0].read_text(encoding="utf-8"))
            self.assertEqual(data["schema_version"], AST_CACHE_SCHEMA_VERSION)
            data["schema_version"] = "v0-stale"
            cache_files[0].write_text(json.dumps(data), encoding="utf-8")
            res4 = run_swift_objc_interop_check(root, swiftc, project_paths=[pbx])
            self.assertEqual(res4.status, CheckStatus.PASS)
            self.assertTrue(any("hits=0, misses=1, invalidated=1" in n for n in res4.notes), msg=str(res4.notes))

            # 5. Compiler version change -> cache miss (new cache key), never reuses old compiler's AST
            upgraded_swiftc = ToolInfo(
                name="swiftc",
                available=True,
                path=swiftc.path,
                version=(swiftc.version or "Swift") + " [upgraded-test]",
                runtime=swiftc.runtime,
                required=True,
            )
            res5 = run_swift_objc_interop_check(root, upgraded_swiftc, project_paths=[pbx])
            self.assertEqual(res5.status, CheckStatus.PASS)
            self.assertTrue(any("hits=0, misses=1" in n for n in res5.notes), msg=str(res5.notes))


if __name__ == "__main__":
    unittest.main()
