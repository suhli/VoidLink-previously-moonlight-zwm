#!/usr/bin/env python3
"""Unit and historical-CI regression tests for VoidLink's non-macOS local validation suite.

Covers positive (buggy) and negative (valid/exception) fixtures derived from real historical
macOS CI failures, without hardcoding filenames or commit SHAs.
"""

from __future__ import annotations

import json
import pathlib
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
from local_checks.tool_registry import (  # noqa: E402
    discover_ast_grep,
    discover_clang,
    discover_swiftc,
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
            res = check_swift_objc_bridge(root, [], [bad_m, good_m])
            self.assertEqual(res.status, CheckStatus.FAIL)
            rules = {(d.file, d.rule_id) for d in res.diagnostics}
            self.assertIn(("VoidLink/VoidLink-Bridging-Header.h", "bridging-header-missing-file"), rules)
            self.assertIn(("VoidLink/CallerBad.m", "objc-missing-swift-header"), rules)
            self.assertIn(("VoidLink/CallerBad.m", "objc-unknown-swift-selector"), rules)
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


if __name__ == "__main__":
    unittest.main()
