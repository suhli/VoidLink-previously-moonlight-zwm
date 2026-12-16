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

    def test_objc_header_subpath_and_extern_c_for_mm_checks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            bridge_h = _write(
                root,
                "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
                (
                    "#ifndef BRIDGE_H\n#define BRIDGE_H\n"
                    "#ifdef __cplusplus\nextern \"C\" {\n#endif\n"
                    "typedef enum { VL_LOG_LEVEL_INFO = 2 } VLLogLevel;\n"
                    "void vl_log_c(int x);\n"
                    "#ifdef __cplusplus\n}\n#endif\n"
                    "#ifdef __OBJC__\n"
                    "void vl_log_objc_format(int level, NSString *fmt);\n"
                    "#endif\n#endif\n"
                ),
            )
            _write(root, "VoidLink/Diagnostics/Bridge/NativeLogBridge.mm", "// ObjC++ impl\n")
            bad_logger_h = _write(
                root,
                "VoidLink/Utility/Logger.h",
                '#import "Diagnostics/Bridge/NativeLogBridge.h"\n',
            )
            res = check_objc_enums_and_macros(root, [bridge_h, bad_logger_h])
            rules = {(d.file, d.rule_id) for d in res.diagnostics}
            self.assertIn(("VoidLink/Utility/Logger.h", "objc-header-subpath-not-found"), rules)
            self.assertIn(("VoidLink/Diagnostics/Bridge/NativeLogBridge.h", "objc-extern-c-for-mm"), rules)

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

    def test_objcpp_importing_swift_header_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "VoidLink/Diagnostics/Bridge/NativeLogBridge.h",
                "typedef enum { VL_LOG_LEVEL_INFO = 2 } VLLogLevel;\nvoid vl_log_c(int x);\n",
            )
            bad_mm = _write(
                root,
                "VoidLink/Diagnostics/Bridge/BadBridge.mm",
                '#import "VoidLink-Swift.h"\n',
            )
            good_m = _write(
                root,
                "VoidLink/Diagnostics/Bridge/GoodBridge.m",
                '#import "VoidLink-Swift.h"\n',
            )
            res = check_objc_enums_and_macros(root, [bad_mm, good_m])
            hits = [(d.file, d.rule_id) for d in res.diagnostics if d.rule_id == "objcpp-imports-swift-header"]
            self.assertEqual(hits, [("VoidLink/Diagnostics/Bridge/BadBridge.mm", "objcpp-imports-swift-header")])


if __name__ == "__main__":
    unittest.main()
