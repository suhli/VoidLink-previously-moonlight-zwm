#!/usr/bin/env python3
"""Structural and regression tests for native dependency build & XCTest Xcode wiring."""

from __future__ import annotations

import re
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


class NativeDepsAndXCTestWiringTests(unittest.TestCase):
    def test_build_ios_deps_supports_isolated_simulator_and_macho_verification(self) -> None:
        script_path = REPO_ROOT / "BuildScripts" / "build-ios-deps.sh"
        raw_bytes = script_path.read_bytes()
        self.assertNotIn(b"\r\n", raw_bytes, "build-ios-deps.sh must use LF line endings for macOS bash")

        text = raw_bytes.decode("utf-8")
        self.assertIn("--platform", text)
        self.assertIn("iphoneos)", text)
        self.assertIn("iphonesimulator)", text)
        self.assertIn("deps-ios-arm64", text)
        self.assertIn("deps-ios-sim-arm64", text)
        self.assertIn("include-iOS-Sim", text)
        self.assertIn("iOS-Sim", text)
        self.assertIn("verify_macho_platform", text)
        self.assertIn("IOSSIMULATOR", text)
        self.assertIn("vtool -show-build", text)
        # Installing one platform must not wipe the sibling platform's OpenSSL directory
        self.assertNotIn('rm -rf "${REPO_ROOT}/libs/OpenSSL"\n', text)
        # OpenSSL 3.3.2 Simulator target must use iossimulator-arm64-xcrun and NEVER split `-arch "${TARGET_ARCH}"`
        self.assertIn('OPENSSL_TARGET="iossimulator-arm64-xcrun"', text)
        self.assertIn('OPENSSL_TARGET="ios64-xcrun"', text)
        self.assertNotRegex(text, r'\./Configure[\s\S]{0,400}(?<!")-arch\s+"?\$\{?TARGET_ARCH\}?"?')

    def test_xcode_project_balanced_and_has_formal_test_target_and_sim_isolation(self) -> None:
        pbx_path = REPO_ROOT / "VoidLink.xcodeproj" / "project.pbxproj"
        text = pbx_path.read_text(encoding="utf-8")

        self.assertEqual(text.count("{"), text.count("}"), "Unbalanced curly braces in project.pbxproj")
        self.assertEqual(text.count("("), text.count(")"), "Unbalanced parentheses in project.pbxproj")

        self.assertIn('productType = "com.apple.product-type.bundle.unit-test";', text)
        self.assertIn("/* VoidLinkTests */", text)
        self.assertIn("/* VoidLinkTests.xctest */", text)
        self.assertIn('"HEADER_SEARCH_PATHS[sdk=iphonesimulator*]"', text)
        self.assertIn("libs/OpenSSL/include-iOS-Sim", text)
        self.assertIn("libs/FFmpeg/lib/iOS-Sim/libavcodec.a", text)
        self.assertIn("libs/SDL2/lib/iOS-Sim/libSDL2.a", text)

        # Every Swift test file under VoidLinkTests/ must be registered in project.pbxproj
        tests_dir = REPO_ROOT / "VoidLinkTests"
        swift_test_files = sorted(p.name for p in tests_dir.glob("*.swift"))
        self.assertGreaterEqual(len(swift_test_files), 8)
        for filename in swift_test_files:
            self.assertIn(f"/* {filename} in Sources */", text, f"{filename} is not in VoidLinkTests Sources phase")

    def test_moonlight_common_project_has_simulator_openssl_headers(self) -> None:
        pbx_path = REPO_ROOT / "moonlight-common" / "moonlight-common.xcodeproj" / "project.pbxproj"
        text = pbx_path.read_text(encoding="utf-8")
        self.assertEqual(text.count("{"), text.count("}"))
        self.assertEqual(text.count("("), text.count(")"))
        self.assertIn('"HEADER_SEARCH_PATHS[sdk=iphonesimulator*]"', text)
        self.assertIn("../libs/OpenSSL/include-iOS-Sim", text)
        self.assertIn("../libs/opus/include-iOS-Sim/opus", text)

    def test_shared_scheme_registers_voidlink_tests_in_testables(self) -> None:
        scheme_path = REPO_ROOT / "VoidLink.xcodeproj" / "xcshareddata" / "xcschemes" / "VoidLink.xcscheme"
        tree = ET.parse(scheme_path)
        root = tree.getroot()
        testables = root.findall(".//TestAction/Testables/TestableReference")
        self.assertGreaterEqual(len(testables), 1, "Shared scheme Testables must not be empty")
        names = [
            ref.attrib.get("BlueprintName")
            for t in testables
            for ref in t.findall("BuildableReference")
        ]
        self.assertIn("VoidLinkTests", names)

    def test_ci_test_workflow_uses_isolated_simulator_cache(self) -> None:
        wf_path = REPO_ROOT / ".github" / "workflows" / "test.yml"
        text = wf_path.read_text(encoding="utf-8")
        self.assertIn("ios-sim-arm64-deps-v1-sdk-", text)
        self.assertIn("--platform iphonesimulator", text)
        self.assertIn("xcodebuild test", text)
        self.assertIn("check-logging-policy.py", text)
        self.assertTrue(re.search(r"build/deps-ios-sim-arm64", text))

    def test_ci_workflows_support_public_getmac_and_self_hosted_macos_runners(self) -> None:
        for rel in (".github/workflows/build.yml", ".github/workflows/test.yml"):
            text = (REPO_ROOT / rel).read_text(encoding="utf-8")
            self.assertIn("- macos-latest", text, f"{rel} missing macos-latest runner option")
            self.assertIn("- getmac", text, f"{rel} missing getmac runner option")
            self.assertIn("- self-hosted", text, f"{rel} missing self-hosted runner option")
            self.assertIn('fromJSON(\'["self-hosted", "macOS"]\')', text, f"{rel} must scope self-hosted to macOS")
            self.assertIn("/opt/homebrew/bin", text, f"{rel} must add /opt/homebrew/bin to PATH")
            self.assertIn("DEVELOPER_DIR=", text, f"{rel} must fall back to DEVELOPER_DIR without passwordless sudo")
            self.assertNotIn("sudo xcode-select -s", text, f"{rel} must guard xcode-select with sudo -n")
            self.assertNotIn('[[ "$ver" =~ ^26', text, f"{rel} must accept Xcode 26+ (not only 26.x)")
            self.assertIn('"$ver_major" -ge 26', text, f"{rel} must compare Xcode major version >= 26")
            self.assertIn("xcrun metal --version", text, f"{rel} must support Xcode 27+ MetalToolchain check")
            self.assertIn('-derivedDataPath "$PWD/build/DerivedData"', text, f"{rel} must isolate DerivedData")
            self.assertIn('-clonedSourcePackagesDirPath "$PWD/build/SourcePackages"', text, f"{rel} must isolate SourcePackages")

    def test_macos_env_and_bootstrap_scripts_are_safe_and_lf(self) -> None:
        for name in ("check-macos-env.sh", "bootstrap-macos.sh"):
            script_path = REPO_ROOT / "BuildScripts" / name
            raw_bytes = script_path.read_bytes()
            self.assertNotIn(b"\r\n", raw_bytes, f"{name} must use LF line endings for macOS bash")
            text = raw_bytes.decode("utf-8")
            self.assertIn("/opt/homebrew/bin", text)
            self.assertIn("26", text)
            self.assertNotIn("submodule update --remote", text)
            # Never perform an unconditional `brew upgrade` (without a specific formula name)
            self.assertNotRegex(text, r"\bbrew\s+upgrade\s*($|[;&|])")


if __name__ == "__main__":
    unittest.main()
