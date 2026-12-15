#!/usr/bin/env python3
"""Unit tests for BuildScripts/generate-app-metadata.py (stdlib unittest only)."""

from __future__ import annotations

import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "BuildScripts" / "generate-app-metadata.py"

spec = importlib.util.spec_from_file_location("generate_app_metadata", SCRIPT_PATH)
assert spec and spec.loader
gen = importlib.util.module_from_spec(spec)
sys.modules["generate_app_metadata"] = gen
spec.loader.exec_module(gen)


class GenerateAppMetadataTests(unittest.TestCase):
    def test_ci_generation_and_bundle_verification(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            app_dir = tmp_path / "VoidLink.app"
            meta_dir = app_dir / "BuildMetadata"
            manifest = tmp_path / "manifest.txt"
            manifest.write_text(
                "Toolchain: Xcode 26.2 / iOS SDK 26.2 (min iOS 14.0, arch arm64)\n\n"
                "Sources:\n"
                "- FFmpeg  6.1.2  | https://ffmpeg.org/releases/ffmpeg-6.1.2.tar.xz  | sha256:3b624649725ecdc565c903ca6643d41f33bd49239922e45c9b1442c63dca4e38\n"
                "- SDL2    2.32.10 | https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz | sha256:5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165\n"
                "- Opus    1.4 | https://downloads.xiph.org/releases/opus/opus-1.4.tar.gz | sha256:c9b32b4253be5ae63d1ff16eea06b94b5f0f2951b7a02aceef58e3a3ce49c51f\n"
                "- OpenSSL 3.3.2 | https://github.com/openssl/openssl/releases/download/openssl-3.3.2/openssl-3.3.2.tar.gz | sha256:2e8a40b01979afe8be0bbfb3de5dc1c6709fedb46d6c89c10da114ab5fc3d281\n",
                encoding="utf-8",
            )

            args = gen.parse_args(
                [
                    "--repo-root",
                    str(REPO_ROOT),
                    "--output-dir",
                    str(meta_dir),
                    "--licenses-output-dir",
                    str(app_dir),
                    "--release-version",
                    "3.5.23-cus.rc1",
                    "--marketing-version",
                    "3.5.23",
                    "--build-version",
                    "3.5.23000",
                    "--git-tag",
                    "v3.5.23-cus.rc1",
                    "--configuration",
                    "Release",
                    "--target-name",
                    "VoidLink",
                    "--platform",
                    "iphoneos",
                    "--archs",
                    "arm64",
                    "--xcode-version",
                    "26.2",
                    "--xcode-build",
                    "17C52",
                    "--sdk-version",
                    "26.2",
                    "--ci-run-id",
                    "987654321",
                    "--ci-run-url",
                    "https://github.com/suhli/VoidLink-previously-moonlight-zwm/actions/runs/987654321",
                    "--deps-manifest",
                    str(manifest),
                    "--deps-source-mode",
                    "rebuilt from official source",
                ]
            )
            result = gen.generate_all(args, env={})

            # Verify BuildInfo
            build_info = result["buildInfo"]
            self.assertEqual(build_info["schemaVersion"], 1)
            self.assertEqual(build_info["releaseVersion"], "3.5.23-cus.rc1")
            self.assertEqual(build_info["marketingVersion"], "3.5.23")
            self.assertEqual(build_info["buildVersion"], "3.5.23000")
            self.assertEqual(build_info["ciRunId"], "987654321")
            for dep in build_info["nativeDependencies"]:
                self.assertEqual(dep["provenanceStatus"], "verified")

            # Verify Dependencies categorization (swift-log must NOT be marked linked, EasyTier absent)
            deps_by_id = {d["id"]: d for d in result["dependencies"]["dependencies"]}
            self.assertNotIn("easytier", deps_by_id)
            self.assertEqual(deps_by_id["swift-log"]["category"], "notBuilt")
            self.assertFalse(deps_by_id["swift-log"]["includedInCurrentTarget"])
            self.assertEqual(deps_by_id["swift-collections"]["provenanceStatus"], "unverified")
            self.assertTrue(deps_by_id["svgkit"]["includedInCurrentTarget"])

            # Verify bundle check passes
            errors = gen.verify_bundle(app_dir, expected_release_version="3.5.23-cus.rc1")
            self.assertEqual(errors, [])

    def test_local_build_without_ci_env(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = Path(tmp) / "VoidLink.app"
            meta_dir = app_dir / "BuildMetadata"
            args = gen.parse_args(
                [
                    "--repo-root",
                    str(REPO_ROOT),
                    "--output-dir",
                    str(meta_dir),
                    "--licenses-output-dir",
                    str(app_dir),
                    "--marketing-version",
                    "3.5.23",
                    "--build-version",
                    "3.5.23000",
                    "--configuration",
                    "Debug",
                    "--platform",
                    "iphonesimulator",
                    "--archs",
                    "arm64",
                ]
            )
            result = gen.generate_all(args, env={})
            build_info = result["buildInfo"]
            self.assertEqual(build_info["releaseVersion"], "3.5.23")
            self.assertIsNone(build_info["ciRunId"])
            self.assertIsNone(build_info["ciRunURL"])
            self.assertEqual(gen.verify_bundle(app_dir, expected_release_version="3.5.23"), [])

    def test_verify_bundle_detects_version_mismatch_missing_file_and_forbidden_strings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = Path(tmp) / "VoidLink.app"
            meta_dir = app_dir / "BuildMetadata"
            args = gen.parse_args(
                [
                    "--repo-root",
                    str(REPO_ROOT),
                    "--output-dir",
                    str(meta_dir),
                    "--licenses-output-dir",
                    str(app_dir),
                    "--release-version",
                    "3.5.23.1",
                ]
            )
            gen.generate_all(args, env={})

            # 1. Version mismatch
            mismatch_errors = gen.verify_bundle(app_dir, expected_release_version="3.5.24")
            self.assertTrue(any("releaseVersion mismatch" in e for e in mismatch_errors))

            # 2. Forbidden publisher string in UTF-16LE compiled strings file
            strings_file = app_dir / "zh-Hans.lproj" / "Localizable.strings"
            strings_file.parent.mkdir(parents=True, exist_ok=True)
            strings_file.write_bytes("闽ICP备17012590号-3A".encode("utf-16-le"))
            forbidden_errors = gen.verify_bundle(app_dir, expected_release_version="3.5.23.1")
            self.assertTrue(any("Forbidden upstream publisher/ICP string" in e for e in forbidden_errors))
            strings_file.unlink()

            # 3. Missing required license
            (app_dir / "LICENSE.txt").unlink()
            missing_errors = gen.verify_bundle(app_dir, expected_release_version="3.5.23.1")
            self.assertTrue(any("LICENSE.txt" in e for e in missing_errors))

    def test_leak_guard_blocks_paths_and_tokens(self) -> None:
        for sample in (
            '{"path": "/Users/developer/repo"}',
            '{"path": "C:\\\\Users\\\\dev\\\\repo"}',
            '{"token": "ghp_1234567890abcdefghij1234567890"}',
            '{"token": "github_pat_1234567890abcdefghij1234567890"}',
            "-----BEGIN RSA PRIVATE KEY-----",
            "福州创图信息技术有限公司",
        ):
            with self.assertRaises(ValueError):
                gen.assert_no_leaks(sample, "test.json")

    def test_contributor_deduplication_bot_filtering_and_email_stripping(self) -> None:
        self.assertTrue(gen.is_bot_name("dependabot[bot]"))
        self.assertTrue(gen.is_bot_name("github-actions[bot]"))
        self.assertFalse(gen.is_bot_name("suhli"))
        self.assertEqual(gen.canonicalize_author("TrueZhuangjia <foo@example.com>"), "TrueZhuangJia")
        self.assertEqual(gen.canonicalize_author("True Zhuanjia"), "TrueZhuangJia")
        self.assertEqual(gen.canonicalize_author("shuhangli"), "suhli")

    def test_non_git_directory_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_repo = Path(tmp) / "repo"
            (fake_repo / "BuildScripts").mkdir(parents=True)
            shutil.copy2(REPO_ROOT / "BuildScripts" / "app-metadata-static.json", fake_repo / "BuildScripts" / "app-metadata-static.json")
            shutil.copy2(REPO_ROOT / "CHANGELOG.md", fake_repo / "CHANGELOG.md")
            out_dir = Path(tmp) / "out" / "BuildMetadata"

            args = gen.parse_args(
                [
                    "--repo-root",
                    str(fake_repo),
                    "--output-dir",
                    str(out_dir),
                    "--marketing-version",
                    "3.5.23",
                ]
            )
            result = gen.generate_all(args, env={})
            contributors = result["contributors"]
            self.assertFalse(contributors["historyComplete"])
            self.assertTrue(bool(contributors["historyNote"]))
            self.assertGreaterEqual(len(contributors["requiredAttributions"]), 3)


if __name__ == "__main__":
    unittest.main()
