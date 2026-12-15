#!/usr/bin/env python3
"""
Unified build metadata & compliance resource generator for VoidLink (Unofficial Fork).

Generates structured JSON resources and bundles CHANGELOG.md / LICENSE files into the
target app bundle without writing dynamic files into the Git working tree.

Uses Python 3 standard library only.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

SCHEMA_VERSION = 1

REQUIRED_METADATA_FILES = (
    "AppMetadata.json",
    "BuildInfo.json",
    "Contributors.json",
    "Dependencies.json",
    "CHANGELOG.md",
)

REQUIRED_LICENSE_FILES = (
    "LICENSE.txt",
    "THIRD-PARTY-NOTICES.txt",
    "licenses/Apache-2.0.txt",
    "licenses/LGPL-2.1.txt",
    "licenses/Swift-Runtime-Library-Exception.txt",
)

FORBIDDEN_PUBLISHER_STRINGS = (
    "闽ICP备17012590号",
    "福州创图信息技术有限公司",
)

LEAK_PATTERNS = (
    re.compile(r"/Users/[^/\s\"']+"),
    re.compile(r"[A-Za-z]:\\{1,2}Users\\{1,2}[^\\\s\"']+"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
)

BOT_NAME_PATTERNS = (
    re.compile(r"\[bot\]$", re.IGNORECASE),
    re.compile(r"^dependabot", re.IGNORECASE),
    re.compile(r"^renovate", re.IGNORECASE),
    re.compile(r"^github-actions", re.IGNORECASE),
    re.compile(r"^mergify", re.IGNORECASE),
    re.compile(r"^copilot", re.IGNORECASE),
    re.compile(r"^claude", re.IGNORECASE),
)

AUTHOR_ALIAS_MAP = {
    "truezhuanjia": "TrueZhuangJia",
    "true zhuanjia": "TrueZhuangJia",
    "truezhuangjia": "TrueZhuangJia",
    "true zhuangjia": "TrueZhuangJia",
    "true砖家": "TrueZhuangJia",
    "weimin": "TrueZhuangJia",
    "shuhangli": "suhli",
    "suhli": "suhli",
}


def run_cmd(args: List[str], cwd: Path) -> Tuple[int, str]:
    try:
        proc = subprocess.run(
            args,
            cwd=str(cwd),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=15,
        )
        return proc.returncode, proc.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def clean_str(val: Optional[str]) -> Optional[str]:
    if val is None:
        return None
    s = val.strip()
    return s if s else None


def strip_email(name: str) -> str:
    return re.sub(r"\s*<[^>]*>", "", name).strip()


def is_bot_name(name: str) -> bool:
    cleaned = name.strip()
    if not cleaned:
        return True
    return any(p.search(cleaned) for p in BOT_NAME_PATTERNS)


def canonicalize_author(name: str) -> str:
    cleaned = strip_email(name)
    key = cleaned.lower()
    return AUTHOR_ALIAS_MAP.get(key, cleaned)


def read_static_metadata(repo_root: Path) -> Dict[str, Any]:
    static_path = repo_root / "BuildScripts" / "app-metadata-static.json"
    with static_path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    data["schemaVersion"] = SCHEMA_VERSION
    return data


def parse_build_ios_deps_script(repo_root: Path) -> Dict[str, Dict[str, str]]:
    script_path = repo_root / "BuildScripts" / "build-ios-deps.sh"
    if not script_path.is_file():
        return {}
    text = script_path.read_text(encoding="utf-8", errors="replace")
    vars_found: Dict[str, str] = {}
    for m in re.finditer(r'^([A-Z0-9_]+)="([^"]*)"', text, re.MULTILINE):
        vars_found[m.group(1)] = m.group(2)

    def resolve(val: str) -> str:
        def repl(match: re.Match[str]) -> str:
            return vars_found.get(match.group(1), match.group(0))
        prev = val
        for _ in range(3):
            nxt = re.sub(r"\$\{([A-Z0-9_]+)\}", repl, prev)
            if nxt == prev:
                break
            prev = nxt
        return prev

    resolved = {k: resolve(v) for k, v in vars_found.items()}
    result: Dict[str, Dict[str, str]] = {}
    for prefix, display in (
        ("FFMPEG", "FFmpeg"),
        ("SDL2", "SDL2"),
        ("OPUS", "Opus"),
        ("OPENSSL", "OpenSSL"),
    ):
        ver = resolved.get(f"{prefix}_VERSION")
        if ver:
            result[display] = {
                "version": ver,
                "url": resolved.get(f"{prefix}_URL", ""),
                "sha256": resolved.get(f"{prefix}_SHA256", ""),
            }
    return result


def parse_deps_manifest(manifest_path: Optional[Path]) -> Dict[str, Any]:
    if not manifest_path or not manifest_path.is_file():
        return {"present": False, "toolchain": None, "sources": [], "libraryChecksums": {}}
    text = manifest_path.read_text(encoding="utf-8", errors="replace")
    toolchain: Optional[str] = None
    sources: List[Dict[str, str]] = []
    lib_checksums: Dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if line.startswith("Toolchain:"):
            toolchain = line.split(":", 1)[1].strip()
        elif line.startswith("- ") and "|" in line:
            parts = [p.strip() for p in line[2:].split("|")]
            if len(parts) >= 3:
                name_ver = parts[0].split()
                sources.append(
                    {
                        "name": name_ver[0] if name_ver else parts[0],
                        "version": name_ver[1] if len(name_ver) > 1 else "Unknown",
                        "sourceURL": parts[1],
                        "sourceSHA256": parts[2].replace("sha256:", ""),
                    }
                )
        elif re.match(r"^[0-9a-fA-F]{64}\s+\S+$", line):
            digest, rel_path = line.split(None, 1)
            lib_checksums[rel_path.strip()] = digest.lower()
    return {
        "present": True,
        "toolchain": toolchain,
        "sources": sources,
        "libraryChecksums": lib_checksums,
    }


def parse_gitmodules(repo_root: Path) -> Dict[str, str]:
    gitmodules = repo_root / ".gitmodules"
    urls: Dict[str, str] = {}
    if not gitmodules.is_file():
        return urls
    current_path: Optional[str] = None
    current_url: Optional[str] = None
    for raw in gitmodules.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if line.startswith("[submodule"):
            if current_path and current_url:
                urls[current_path] = current_url
            current_path = None
            current_url = None
        elif "=" in line:
            k, v = [p.strip() for p in line.split("=", 1)]
            if k == "path":
                current_path = v
            elif k == "url":
                current_url = v
    if current_path and current_url:
        urls[current_path] = current_url
    return urls


def collect_submodules(repo_root: Path) -> List[Dict[str, Any]]:
    gitmodule_urls = parse_gitmodules(repo_root)
    known_urls = {
        "moonlight-common/moonlight-common-c": gitmodule_urls.get(
            "moonlight-common/moonlight-common-c",
            "https://github.com/TrueZhuangJia/voidlink-c.git",
        ),
        "moonlight-common/moonlight-common-c/enet": "https://github.com/cgutman/enet.git",
        "moonlight-common/moonlight-common-c/nanors/deps/simde": "https://github.com/simd-everywhere/simde-no-tests.git",
        "X1Kit": gitmodule_urls.get("X1Kit", "https://github.com/cgutman/X1Kit.git"),
        "third_party/imgui": gitmodule_urls.get(
            "third_party/imgui", "https://github.com/ocornut/imgui.git"
        ),
        "third_party/moonlight-audio-haptics": gitmodule_urls.get(
            "third_party/moonlight-audio-haptics",
            "https://github.com/TrueZhuangJia/moonlight-audio-haptics.git",
        ),
    }

    rc, out = run_cmd(["git", "submodule", "status", "--recursive"], repo_root)
    by_path: Dict[str, Dict[str, Any]] = {}
    if rc == 0 and out:
        for raw_line in out.splitlines():
            m = re.match(r"^([ \-+\?U])([0-9a-fA-F]{40})\s+(\S+)(?:\s+\(([^)]+)\))?$", raw_line)
            if not m:
                continue
            prefix, sha, rel_path, desc = m.groups()
            by_path[rel_path] = {
                "path": rel_path,
                "commit": sha.lower(),
                "shortCommit": sha.lower()[:8],
                "describe": desc or None,
                "initialized": prefix != "-",
                "url": known_urls.get(rel_path, ""),
            }

    # Fallback: read locked gitlink commits via ls-tree if git submodule status was unavailable
    if not by_path:
        for rel_path in gitmodule_urls:
            rc2, tree_out = run_cmd(["git", "ls-tree", "HEAD", rel_path], repo_root)
            sha = None
            if rc2 == 0 and tree_out:
                parts = tree_out.split()
                if len(parts) >= 3 and re.match(r"^[0-9a-fA-F]{40}$", parts[2]):
                    sha = parts[2].lower()
            by_path[rel_path] = {
                "path": rel_path,
                "commit": sha or "Unknown",
                "shortCommit": sha[:8] if sha else "Unknown",
                "describe": None,
                "initialized": False,
                "url": known_urls.get(rel_path, ""),
            }

    return [by_path[p] for p in sorted(by_path.keys())]


def collect_swift_packages(repo_root: Path) -> List[Dict[str, Any]]:
    resolved_path = (
        repo_root
        / "VoidLink.xcodeproj"
        / "project.xcworkspace"
        / "xcshareddata"
        / "swiftpm"
        / "Package.resolved"
    )
    if not resolved_path.is_file():
        return []
    with resolved_path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    packages: List[Dict[str, Any]] = []
    for pin in sorted(data.get("pins", []), key=lambda p: p.get("identity", "").lower()):
        state = pin.get("state", {})
        revision = state.get("revision") or "Unknown"
        packages.append(
            {
                "identity": pin.get("identity", "unknown"),
                "version": state.get("version") or state.get("branch") or "Unknown",
                "revision": revision,
                "shortRevision": revision[:8] if revision != "Unknown" else "Unknown",
                "location": pin.get("location", ""),
            }
        )
    return packages


def detect_linked_spm_products(repo_root: Path, target_name: str) -> List[str]:
    pbxproj = repo_root / "VoidLink.xcodeproj" / "project.pbxproj"
    if not pbxproj.is_file():
        return []
    text = pbxproj.read_text(encoding="utf-8", errors="replace")
    # Locate the PBXNativeTarget block matching target_name
    pattern = re.compile(
        r"isa = PBXNativeTarget;.*?packageProductDependencies = \((.*?)\);.*?name = (?:\""
        + re.escape(target_name)
        + r"\"|"
        + re.escape(target_name)
        + r");",
        re.DOTALL,
    )
    m = pattern.search(text)
    if not m:
        return []
    deps_block = m.group(1)
    products: List[str] = []
    for prod_match in re.finditer(r"/\*\s*([^*]+?)\s*\*/", deps_block):
        products.append(prod_match.group(1).strip())
    return sorted(set(products))


def collect_git_info(repo_root: Path, env: Dict[str, str], args: argparse.Namespace) -> Dict[str, Any]:
    rc_sha, commit_sha = run_cmd(["git", "rev-parse", "HEAD"], repo_root)
    commit_sha = commit_sha if rc_sha == 0 and re.match(r"^[0-9a-fA-F]{40}$", commit_sha) else None
    short_sha = commit_sha[:8] if commit_sha else None

    branch = clean_str(args.git_branch) or clean_str(env.get("GITHUB_REF_NAME"))
    if not branch:
        rc_br, br_out = run_cmd(["git", "rev-parse", "--abbrev-ref", "HEAD"], repo_root)
        if rc_br == 0 and br_out and br_out != "HEAD":
            branch = br_out

    git_tag = clean_str(args.git_tag) or clean_str(env.get("VOIDLINK_RELEASE_TAG"))
    if not git_tag:
        rc_tag, tag_out = run_cmd(["git", "describe", "--tags", "--exact-match", "HEAD"], repo_root)
        if rc_tag == 0 and tag_out:
            git_tag = tag_out

    rc_shallow, shallow_out = run_cmd(["git", "rev-parse", "--is-shallow-repository"], repo_root)
    is_shallow = (rc_shallow != 0) or (shallow_out.lower() == "true")

    return {
        "commitSHA": commit_sha,
        "shortSHA": short_sha,
        "branch": branch,
        "tag": git_tag,
        "isShallow": is_shallow,
    }


def collect_xcode_info(repo_root: Path, env: Dict[str, str], args: argparse.Namespace) -> Tuple[Optional[str], Optional[str], Optional[str]]:
    xcode_ver = clean_str(args.xcode_version) or clean_str(env.get("VOIDLINK_XCODE_VERSION"))
    xcode_build = clean_str(args.xcode_build) or clean_str(env.get("VOIDLINK_XCODE_BUILD"))
    sdk_ver = clean_str(args.sdk_version) or clean_str(env.get("VOIDLINK_SDK_VERSION"))

    if not xcode_ver or not xcode_build:
        rc, out = run_cmd(["xcodebuild", "-version"], repo_root)
        if rc == 0 and out:
            lines = [l.strip() for l in out.splitlines() if l.strip()]
            if lines and not xcode_ver:
                xcode_ver = lines[0].replace("Xcode ", "").strip()
            if len(lines) > 1 and not xcode_build:
                xcode_build = lines[1].replace("Build version ", "").strip()

    if not sdk_ver:
        sdk_name = clean_str(args.sdk_name) or clean_str(env.get("SDK_NAME")) or "iphoneos"
        rc, out = run_cmd(["xcrun", "--sdk", sdk_name, "--show-sdk-version"], repo_root)
        if rc == 0 and out:
            sdk_ver = out
        else:
            m = re.search(r"(\d+(?:\.\d+)+)$", sdk_name)
            if m:
                sdk_ver = m.group(1)

    return xcode_ver, xcode_build, sdk_ver


def build_contributors(repo_root: Path, static_meta: Dict[str, Any], git_info: Dict[str, Any]) -> Dict[str, Any]:
    fork_base = static_meta.get("forkBaseCommit", "")
    is_shallow = bool(git_info.get("isShallow", True))
    has_git = git_info.get("commitSHA") is not None

    fork_counts: Dict[str, int] = {}
    upstream_counts: Dict[str, int] = {}
    bot_filtered = 0
    history_complete = False
    history_note: Optional[str] = None

    if has_git:
        # Check whether fork_base exists in local git history
        rc_base, _ = run_cmd(["git", "cat-file", "-e", f"{fork_base}^{{commit}}"], repo_root)
        if rc_base == 0:
            rc_fork, fork_out = run_cmd(["git", "log", f"{fork_base}..HEAD", "--format=%an"], repo_root)
            if rc_fork == 0 and fork_out:
                for raw in fork_out.splitlines():
                    if is_bot_name(raw):
                        bot_filtered += 1
                        continue
                    canon = canonicalize_author(raw)
                    fork_counts[canon] = fork_counts.get(canon, 0) + 1

            rc_up, up_out = run_cmd(["git", "log", fork_base, "--format=%an"], repo_root)
            if rc_up == 0 and up_out:
                for raw in up_out.splitlines():
                    if is_bot_name(raw):
                        bot_filtered += 1
                        continue
                    canon = canonicalize_author(raw)
                    upstream_counts[canon] = upstream_counts.get(canon, 0) + 1
            history_complete = not is_shallow
            if is_shallow:
                history_note = "Shallow Git history detected in this build environment; Git commit statistics are partial and supplement the required attributions above."
        else:
            # Shallow clone (e.g. fetch-depth: 1 in CI): inspect available HEAD commits only
            rc_head, head_out = run_cmd(["git", "log", "-n", "50", "--format=%an"], repo_root)
            if rc_head == 0 and head_out:
                for raw in head_out.splitlines():
                    if is_bot_name(raw):
                        bot_filtered += 1
                        continue
                    canon = canonicalize_author(raw)
                    fork_counts[canon] = fork_counts.get(canon, 0) + 1
            history_complete = False
            history_note = "Built from a shallow Git checkout; full Git contributor history is not bundled in this build. Required upstream and fork copyright attributions remain complete."
    else:
        history_complete = False
        history_note = "Git history was unavailable during this build; displaying static project attributions and named contributors."

    # Always include statically documented upstream named contributors (deduplicated)
    named_upstream_set = {canonicalize_author(n) for n in static_meta.get("upstreamNamedContributors", [])}
    for name in named_upstream_set:
        upstream_counts.setdefault(name, 0)

    # Ensure primary fork maintainer is present even in non-git fallback
    if not fork_counts:
        fork_counts["suhli"] = 0

    def to_sorted_list(counts: Dict[str, int], role_label: str) -> List[Dict[str, Any]]:
        items = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0].lower(), kv[0]))
        return [
            {
                "name": name,
                "role": role_label,
                "commitCount": count if count > 0 else None,
            }
            for name, count in items
        ]

    return {
        "schemaVersion": SCHEMA_VERSION,
        "historyComplete": history_complete,
        "historyNote": history_note,
        "botFilteredCount": bot_filtered,
        "requiredAttributions": static_meta.get("requiredAttributions", []),
        "forkContributors": to_sorted_list(fork_counts, "Fork Contributor"),
        "upstreamContributors": to_sorted_list(upstream_counts, "Upstream Contributor"),
    }


def build_dependencies(
    repo_root: Path,
    target_name: str,
    native_script_versions: Dict[str, Dict[str, str]],
    manifest_info: Dict[str, Any],
    submodules: List[Dict[str, Any]],
    swift_packages: List[Dict[str, Any]],
    linked_spm_products: List[str],
    deps_source_mode: Optional[str],
) -> Dict[str, Any]:
    sub_by_path = {s["path"]: s for s in submodules}
    spm_by_id = {p["identity"].lower(): p for p in swift_packages}
    manifest_present = bool(manifest_info.get("present"))
    is_ios_target = target_name == "VoidLink"

    def sub_ver(path: str) -> str:
        entry = sub_by_path.get(path)
        if not entry:
            return "Unknown"
        commit = entry.get("commit", "Unknown")
        return commit[:12] if commit != "Unknown" else "Unknown"

    def native_entry(
        dep_id: str,
        name: str,
        license_id: str,
        purpose: str,
        default_url: str,
        fallback_ver: str,
    ) -> Dict[str, Any]:
        info = native_script_versions.get(name, {})
        ver = info.get("version") or fallback_ver
        source_url = info.get("url") or default_url
        if manifest_present:
            build_method = "Source-built (BuildScripts/build-ios-deps.sh)"
            provenance = "verified"
            notes = deps_source_mode or "Built from SHA256-verified official upstream source archive."
        else:
            build_method = "Static library in libs/ (source script: BuildScripts/build-ios-deps.sh)"
            provenance = "unverified"
            notes = "Local build without build/deps-ios-arm64/manifest.txt; CI builds from official verified source."
        return {
            "id": dep_id,
            "name": name,
            "versionOrCommit": ver,
            "license": license_id,
            "sourceURL": source_url,
            "purpose": purpose,
            "buildMethod": build_method,
            "category": "direct",
            "includedInCurrentTarget": True,
            "provenanceStatus": provenance,
            "notes": notes,
        }

    deps: List[Dict[str, Any]] = [
        native_entry(
            "ffmpeg",
            "FFmpeg",
            "LGPL-2.1-or-later",
            "Video bitstream parsing (AV1 CBS) and FLV muxing",
            "https://ffmpeg.org/releases/",
            "6.1.2",
        ),
        native_entry(
            "sdl2",
            "SDL2",
            "Zlib",
            "Audio output and controller support",
            "https://github.com/libsdl-org/SDL",
            "2.32.10",
        ),
        native_entry(
            "opus",
            "Opus",
            "BSD-3-Clause",
            "Low-latency interactive audio decoding",
            "https://opus-codec.org/",
            "1.4",
        ),
        native_entry(
            "openssl",
            "OpenSSL",
            "Apache-2.0",
            "TLS, pairing cryptography, and certificate management",
            "https://github.com/openssl/openssl",
            "3.3.2",
        ),
        {
            "id": "voidlink-c",
            "name": "Moonlight Common (voidlink-c)",
            "versionOrCommit": sub_ver("moonlight-common/moonlight-common-c"),
            "license": "GPL-3.0-or-later",
            "sourceURL": "https://github.com/TrueZhuangJia/voidlink-c",
            "purpose": "Core GameStream/Sunshine streaming protocol library",
            "buildMethod": "Git submodule compiled as static library (libmoonlight-common.a)",
            "category": "direct",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("moonlight-common/moonlight-common-c") != "Unknown" else "unknown",
            "notes": "Based on moonlight-stream/moonlight-common-c.",
        },
        {
            "id": "enet",
            "name": "ENet",
            "versionOrCommit": sub_ver("moonlight-common/moonlight-common-c/enet"),
            "license": "MIT",
            "sourceURL": "https://github.com/cgutman/enet",
            "purpose": "Reliable UDP transport for control and input packets",
            "buildMethod": "Nested Git submodule compiled into libmoonlight-common.a",
            "category": "transitive",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("moonlight-common/moonlight-common-c/enet") != "Unknown" else "unknown",
            "notes": "Moonlight fork of lsalzman/enet.",
        },
        {
            "id": "nanors",
            "name": "nanors (with deps/obl)",
            "versionOrCommit": f"bundled in voidlink-c ({sub_ver('moonlight-common/moonlight-common-c')})",
            "license": "MIT",
            "sourceURL": "https://github.com/sleepybishop/nanors",
            "purpose": "Reed-Solomon forward error correction for video packets",
            "buildMethod": "Embedded source inside voidlink-c submodule",
            "category": "transitive",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("moonlight-common/moonlight-common-c") != "Unknown" else "unknown",
            "notes": "Compiled via rswrapper.c into libmoonlight-common.a.",
        },
        {
            "id": "simde",
            "name": "SIMDe (simde-no-tests)",
            "versionOrCommit": sub_ver("moonlight-common/moonlight-common-c/nanors/deps/simde"),
            "license": "MIT",
            "sourceURL": "https://github.com/simd-everywhere/simde-no-tests",
            "purpose": "Portable SIMD header implementations for FEC",
            "buildMethod": "Nested Git submodule (header-only)",
            "category": "transitive",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("moonlight-common/moonlight-common-c/nanors/deps/simde") != "Unknown" else "unknown",
            "notes": "Header-only library compiled into libmoonlight-common.a.",
        },
        {
            "id": "x1kit",
            "name": "X1Kit",
            "versionOrCommit": sub_ver("X1Kit"),
            "license": "MIT",
            "sourceURL": "https://github.com/cgutman/X1Kit",
            "purpose": "Xbox One controller rumble support over Bluetooth",
            "buildMethod": "Git submodule compiled directly into app target",
            "category": "direct",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("X1Kit") != "Unknown" else "unknown",
            "notes": "Fork of adrian-carpenter/X1Kit.",
        },
        {
            "id": "imgui",
            "name": "Dear ImGui",
            "versionOrCommit": sub_ver("third_party/imgui"),
            "license": "MIT",
            "sourceURL": "https://github.com/ocornut/imgui",
            "purpose": "Stats overlay rendering via Metal backend",
            "buildMethod": "Git submodule + local Metal backend (ImGui/imgui_impl_metal.{h,mm})",
            "category": "direct",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("third_party/imgui") != "Unknown" else "unknown",
            "notes": "Example GLFW directory is not compiled.",
        },
        {
            "id": "moonlight-audio-haptics",
            "name": "moonlight-audio-haptics",
            "versionOrCommit": sub_ver("third_party/moonlight-audio-haptics"),
            "license": "Apache-2.0",
            "sourceURL": "https://github.com/TrueZhuangJia/moonlight-audio-haptics",
            "purpose": "Authored audio-to-haptics engine",
            "buildMethod": "Git submodule (only authored_haptics_engine.cpp compiled)",
            "category": "direct",
            "includedInCurrentTarget": True,
            "provenanceStatus": "verified" if sub_ver("third_party/moonlight-audio-haptics") != "Unknown" else "unknown",
            "notes": "libfvad and AOSP HapticGenerator inside the submodule are not compiled.",
        },
    ]

    svgkit_linked = any("SVGKit" in p for p in linked_spm_products) if linked_spm_products else True
    if "svgkit" in spm_by_id:
        p = spm_by_id["svgkit"]
        deps.append(
            {
                "id": "svgkit",
                "name": "SVGKit",
                "versionOrCommit": f"{p['version']} ({p['shortRevision']})",
                "license": "MIT",
                "sourceURL": p["location"],
                "purpose": "SVG icon and vector widget rendering",
                "buildMethod": "Swift Package Manager (source package, Package.resolved pinned)",
                "category": "direct",
                "includedInCurrentTarget": svgkit_linked,
                "provenanceStatus": "verified",
                "notes": "Links SVGKit and SVGKitSwift products.",
            }
        )

    if "cocoalumberjack" in spm_by_id:
        p = spm_by_id["cocoalumberjack"]
        deps.append(
            {
                "id": "cocoalumberjack",
                "name": "CocoaLumberjack",
                "versionOrCommit": f"{p['version']} ({p['shortRevision']})",
                "license": "BSD-3-Clause",
                "sourceURL": p["location"],
                "purpose": "Logging dependency required by SVGKit",
                "buildMethod": "Swift Package Manager (transitive source dependency via SVGKit)",
                "category": "transitive",
                "includedInCurrentTarget": svgkit_linked,
                "provenanceStatus": "verified",
                "notes": "Transitive dependency pulled by SVGKit.",
            }
        )

    deps.extend(
        [
            {
                "id": "swift-collections",
                "name": "swift-collections (DequeModule subset)",
                "versionOrCommit": "Unverified (inlined upstream commit 65577202)",
                "license": "Apache-2.0 WITH Swift-exception",
                "sourceURL": "https://github.com/apple/swift-collections",
                "purpose": "Deque data structure for input and streaming buffers",
                "buildMethod": "Vendored source (VoidLink/ThirdParty/SwiftCollections)",
                "category": "vendored",
                "includedInCurrentTarget": True,
                "provenanceStatus": "unverified",
                "notes": "Exact upstream apple/swift-collections tag/commit was not recorded when imported; full source and license headers are in repository.",
            },
            {
                "id": "swrevealviewcontroller",
                "name": "SWRevealViewController",
                "versionOrCommit": "2.3.0 (modified)",
                "license": "MIT",
                "sourceURL": "https://github.com/John-Lluch/SWRevealViewController",
                "purpose": "Slide-out settings drawer container",
                "buildMethod": "Vendored source (VoidLink/ViewControllers/SWRevealViewController.{h,m})",
                "category": "vendored",
                "includedInCurrentTarget": True,
                "provenanceStatus": "verified",
                "notes": "Includes VoidLink customizations while preserving original MIT notice.",
            },
        ]
    )

    # Dependencies present in repository or lockfile but NOT linked/compiled into the target
    if "swift-log" in spm_by_id:
        p = spm_by_id["swift-log"]
        swift_log_linked = any("Logging" in prod for prod in linked_spm_products)
        deps.append(
            {
                "id": "swift-log",
                "name": "swift-log",
                "versionOrCommit": f"{p['version']} ({p['shortRevision']})",
                "license": "Apache-2.0",
                "sourceURL": p["location"],
                "purpose": "Optional CocoaLumberjack backend manifest entry (unused)",
                "buildMethod": "SwiftPM lockfile entry only (not linked into target)",
                "category": "notBuilt" if not swift_log_linked else "transitive",
                "includedInCurrentTarget": swift_log_linked,
                "provenanceStatus": "verified",
                "notes": "Resolved in Package.resolved due to CocoaLumberjack manifest; not imported or linked by VoidLink.",
            }
        )

    deps.extend(
        [
            {
                "id": "libfvad",
                "name": "libfvad / AOSP HapticGenerator",
                "versionOrCommit": "Submodule-only (uncompiled)",
                "license": "BSD-3-Clause + PATENTS / Apache-2.0",
                "sourceURL": "https://github.com/TrueZhuangJia/moonlight-audio-haptics",
                "purpose": "Unused components inside moonlight-audio-haptics submodule",
                "buildMethod": "Present in submodule only (excluded from Xcode Compile Sources)",
                "category": "notBuilt",
                "includedInCurrentTarget": False,
                "provenanceStatus": "verified",
                "notes": "Not compiled or linked into VoidLink.",
            },
            {
                "id": "roboto-fonts",
                "name": "Roboto / Roboto Condensed Fonts",
                "versionOrCommit": "1.100141",
                "license": "Apache-2.0",
                "sourceURL": "https://github.com/googlefonts/roboto",
                "purpose": "Unused legacy font files in repository",
                "buildMethod": "Repository files only (not in Copy Bundle Resources or UIAppFonts)",
                "category": "notBuilt",
                "includedInCurrentTarget": False,
                "provenanceStatus": "verified",
                "notes": "Not packaged into the application bundle.",
            },
            {
                "id": "glfw-examples",
                "name": "GLFW (ImGui examples)",
                "versionOrCommit": "Bundled in ImGui examples",
                "license": "Zlib",
                "sourceURL": "https://github.com/ocornut/imgui",
                "purpose": "Desktop example library inside Dear ImGui submodule",
                "buildMethod": "Example directory only (excluded from Xcode build)",
                "category": "notBuilt",
                "includedInCurrentTarget": False,
                "provenanceStatus": "verified",
                "notes": "Not compiled or linked into iOS/tvOS targets.",
            },
        ]
    )

    return {
        "schemaVersion": SCHEMA_VERSION,
        "targetName": target_name,
        "isIOSTarget": is_ios_target,
        "nativeDependenciesSourceMode": deps_source_mode
        or ("source-built (manifest present)" if manifest_present else "local repository libs/"),
        "dependencies": deps,
    }


def build_build_info(
    static_meta: Dict[str, Any],
    git_info: Dict[str, Any],
    submodules: List[Dict[str, Any]],
    swift_packages: List[Dict[str, Any]],
    native_script_versions: Dict[str, Dict[str, str]],
    manifest_info: Dict[str, Any],
    xcode_ver: Optional[str],
    xcode_build: Optional[str],
    sdk_ver: Optional[str],
    env: Dict[str, str],
    args: argparse.Namespace,
) -> Dict[str, Any]:
    marketing_version = clean_str(args.marketing_version) or clean_str(env.get("MARKETING_VERSION"))
    build_version = clean_str(args.build_version) or clean_str(env.get("CURRENT_PROJECT_VERSION"))
    release_version = (
        clean_str(args.release_version)
        or clean_str(env.get("VOIDLINK_RELEASE_VERSION"))
        or marketing_version
    )

    fork_repo_url = static_meta.get("repositories", {}).get("fork", {}).get("url", "")
    releases_url = static_meta.get("repositories", {}).get("fork", {}).get("releasesUrl") or (
        f"{fork_repo_url}/releases" if fork_repo_url else None
    )

    commit_sha = git_info.get("commitSHA")
    commit_url = f"{fork_repo_url}/commit/{commit_sha}" if (fork_repo_url and commit_sha) else None

    ci_run_id = clean_str(args.ci_run_id) or clean_str(env.get("GITHUB_RUN_ID"))
    gh_server = clean_str(env.get("GITHUB_SERVER_URL")) or "https://github.com"
    gh_repo = clean_str(env.get("GITHUB_REPOSITORY"))
    ci_run_url = (
        clean_str(args.ci_run_url)
        or (f"{gh_server}/{gh_repo}/actions/runs/{ci_run_id}" if (ci_run_id and gh_repo) else None)
    )

    deps_source_mode = clean_str(args.deps_source_mode) or clean_str(env.get("VOIDLINK_DEPS_SOURCE_MODE"))
    if not deps_source_mode:
        deps_source_mode = (
            "source-built (manifest verified)"
            if manifest_info.get("present")
            else "local build (no CI native dependency manifest)"
        )

    native_deps_summary: List[Dict[str, Any]] = []
    manifest_sources_by_name = {
        s["name"].lower(): s for s in manifest_info.get("sources", [])
    }
    for name in ("FFmpeg", "SDL2", "Opus", "OpenSSL"):
        script_entry = native_script_versions.get(name, {})
        man_entry = manifest_sources_by_name.get(name.lower())
        native_deps_summary.append(
            {
                "name": name,
                "version": (man_entry or {}).get("version") or script_entry.get("version") or "Unknown",
                "sourceURL": (man_entry or {}).get("sourceURL") or script_entry.get("url") or "",
                "sourceSHA256": (man_entry or {}).get("sourceSHA256") or script_entry.get("sha256") or "",
                "provenanceStatus": "verified" if manifest_info.get("present") else "unverified",
            }
        )

    build_timestamp_utc = clean_str(args.build_timestamp_utc) or datetime.datetime.now(
        datetime.timezone.utc
    ).strftime("%Y-%m-%dT%H:%M:%SZ")

    return {
        "schemaVersion": SCHEMA_VERSION,
        "releaseVersion": release_version,
        "marketingVersion": marketing_version,
        "buildVersion": build_version,
        "gitCommitSHA": commit_sha,
        "gitShortSHA": git_info.get("shortSHA"),
        "gitBranch": git_info.get("branch"),
        "gitTag": git_info.get("tag"),
        "buildTimestampUTC": build_timestamp_utc,
        "buildConfiguration": clean_str(args.configuration) or clean_str(env.get("CONFIGURATION")) or "Unknown",
        "targetName": clean_str(args.target_name) or clean_str(env.get("TARGET_NAME")) or "VoidLink",
        "platform": clean_str(args.platform) or clean_str(env.get("PLATFORM_NAME")) or "Unknown",
        "architecture": clean_str(args.archs) or clean_str(env.get("ARCHS")) or "Unknown",
        "xcodeVersion": xcode_ver,
        "xcodeBuildNumber": xcode_build,
        "sdkVersion": sdk_ver,
        "ciRunId": ci_run_id,
        "ciRunURL": ci_run_url,
        "commitURL": commit_url,
        "releasesURL": releases_url,
        "nativeDependenciesSourceMode": deps_source_mode,
        "nativeDependenciesToolchain": manifest_info.get("toolchain"),
        "submodules": submodules,
        "swiftPackages": swift_packages,
        "nativeDependencies": native_deps_summary,
    }


def assert_no_leaks(payload_text: str, filename: str) -> None:
    for pattern in LEAK_PATTERNS:
        m = pattern.search(payload_text)
        if m:
            raise ValueError(f"Sensitive or machine-specific pattern leaked in {filename}: {m.group(0)}")
    for forbidden in FORBIDDEN_PUBLISHER_STRINGS:
        if forbidden in payload_text:
            raise ValueError(f"Forbidden upstream publisher string found in {filename}: {forbidden}")


def write_json(path: Path, data: Dict[str, Any]) -> None:
    text = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    assert_no_leaks(text, path.name)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def copy_licenses(repo_root: Path, licenses_output_dir: Path) -> None:
    for rel in REQUIRED_LICENSE_FILES:
        src = repo_root / rel
        if not src.is_file() or src.stat().st_size == 0:
            raise FileNotFoundError(f"Required license file missing or empty: {src}")
        dst = licenses_output_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def generate_all(args: argparse.Namespace, env: Optional[Dict[str, str]] = None) -> Dict[str, Any]:
    env_map = dict(os.environ if env is None else env)
    repo_root = Path(args.repo_root).resolve()
    output_dir = Path(args.output_dir).resolve()
    target_name = clean_str(args.target_name) or clean_str(env_map.get("TARGET_NAME")) or "VoidLink"

    static_meta = read_static_metadata(repo_root)
    git_info = collect_git_info(repo_root, env_map, args)
    submodules = collect_submodules(repo_root)
    swift_packages = collect_swift_packages(repo_root)
    linked_spm_products = detect_linked_spm_products(repo_root, target_name)
    native_script_versions = parse_build_ios_deps_script(repo_root)

    manifest_arg = clean_str(args.deps_manifest) or clean_str(env_map.get("VOIDLINK_DEPS_MANIFEST"))
    platform_name = (clean_str(args.platform) or clean_str(env_map.get("PLATFORM_NAME")) or "").lower()
    default_manifest_dir = "deps-ios-sim-arm64" if platform_name == "iphonesimulator" else "deps-ios-arm64"
    manifest_path = Path(manifest_arg) if manifest_arg else (repo_root / "build" / default_manifest_dir / "manifest.txt")
    manifest_info = parse_deps_manifest(manifest_path)

    xcode_ver, xcode_build, sdk_ver = collect_xcode_info(repo_root, env_map, args)

    build_info = build_build_info(
        static_meta=static_meta,
        git_info=git_info,
        submodules=submodules,
        swift_packages=swift_packages,
        native_script_versions=native_script_versions,
        manifest_info=manifest_info,
        xcode_ver=xcode_ver,
        xcode_build=xcode_build,
        sdk_ver=sdk_ver,
        env=env_map,
        args=args,
    )

    contributors = build_contributors(repo_root, static_meta, git_info)
    dependencies = build_dependencies(
        repo_root=repo_root,
        target_name=target_name,
        native_script_versions=native_script_versions,
        manifest_info=manifest_info,
        submodules=submodules,
        swift_packages=swift_packages,
        linked_spm_products=linked_spm_products,
        deps_source_mode=build_info["nativeDependenciesSourceMode"],
    )

    output_dir.mkdir(parents=True, exist_ok=True)
    write_json(output_dir / "AppMetadata.json", static_meta)
    write_json(output_dir / "BuildInfo.json", build_info)
    write_json(output_dir / "Contributors.json", contributors)
    write_json(output_dir / "Dependencies.json", dependencies)

    changelog_src = repo_root / "CHANGELOG.md"
    if not changelog_src.is_file() or changelog_src.stat().st_size == 0:
        raise FileNotFoundError(f"CHANGELOG.md missing or empty at {changelog_src}")
    shutil.copy2(changelog_src, output_dir / "CHANGELOG.md")

    if args.licenses_output_dir:
        copy_licenses(repo_root, Path(args.licenses_output_dir).resolve())

    return {
        "appMetadata": static_meta,
        "buildInfo": build_info,
        "contributors": contributors,
        "dependencies": dependencies,
    }


def verify_bundle(bundle_dir: Path, expected_release_version: Optional[str]) -> List[str]:
    errors: List[str] = []
    meta_dir = bundle_dir / "BuildMetadata"
    if not meta_dir.is_dir():
        return [f"Missing BuildMetadata directory in {bundle_dir}"]

    for rel in REQUIRED_METADATA_FILES:
        p = meta_dir / rel
        if not p.is_file() or p.stat().st_size == 0:
            errors.append(f"Missing or empty metadata resource: BuildMetadata/{rel}")

    for rel in REQUIRED_LICENSE_FILES:
        p = bundle_dir / rel
        if not p.is_file() or p.stat().st_size == 0:
            errors.append(f"Missing or empty license resource: {rel}")

    for json_name in ("AppMetadata.json", "BuildInfo.json", "Contributors.json", "Dependencies.json"):
        p = meta_dir / json_name
        if not p.is_file():
            continue
        raw = p.read_text(encoding="utf-8", errors="replace")
        try:
            obj = json.loads(raw)
        except json.JSONDecodeError as exc:
            errors.append(f"Invalid JSON in BuildMetadata/{json_name}: {exc}")
            continue
        if obj.get("schemaVersion") != SCHEMA_VERSION:
            errors.append(f"Unexpected schemaVersion in BuildMetadata/{json_name}: {obj.get('schemaVersion')}")
        try:
            assert_no_leaks(raw, f"BuildMetadata/{json_name}")
        except ValueError as exc:
            errors.append(str(exc))

        if json_name == "BuildInfo.json" and expected_release_version:
            actual_ver = obj.get("releaseVersion")
            if actual_ver != expected_release_version:
                errors.append(
                    f"BuildInfo.json releaseVersion mismatch: got '{actual_ver}', expected '{expected_release_version}'"
                )

    # Scan text/strings/json files inside app bundle for forbidden upstream publisher/ICP strings
    # (Skip binary executables/frameworks to keep scan fast and deterministic; also check binary with raw bytes)
    for root, dirs, files in os.walk(bundle_dir):
        dirs[:] = [d for d in dirs if d != "Frameworks"]
        for fname in files:
            fpath = Path(root) / fname
            rel_display = fpath.relative_to(bundle_dir)
            if fname.lower() in ("third-party-notices.txt", "changelog.md", "license.txt") or str(rel_display).startswith("licenses"):
                continue
            try:
                raw_bytes = fpath.read_bytes()
            except OSError:
                continue
            for forbidden in FORBIDDEN_PUBLISHER_STRINGS:
                if forbidden.encode("utf-8") in raw_bytes or forbidden.encode("utf-16-le") in raw_bytes or forbidden.encode("utf-16-be") in raw_bytes:
                    errors.append(f"Forbidden upstream publisher/ICP string '{forbidden}' found in bundle file: {rel_display}")

    return errors


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate or verify VoidLink AppMetadata bundle resources.")
    parser.add_argument("--repo-root", default=str(Path(__file__).resolve().parent.parent))
    parser.add_argument("--output-dir", help="Target directory for BuildMetadata/ files")
    parser.add_argument("--licenses-output-dir", help="Optional target app bundle root for LICENSE.txt, THIRD-PARTY-NOTICES.txt, and licenses/")
    parser.add_argument("--release-version", help="Full release version (e.g. 3.5.23-cus.rc1)")
    parser.add_argument("--marketing-version", help="CFBundleShortVersionString / MARKETING_VERSION")
    parser.add_argument("--build-version", help="CFBundleVersion / CURRENT_PROJECT_VERSION")
    parser.add_argument("--git-branch", help="Git branch name override")
    parser.add_argument("--git-tag", help="Git tag override")
    parser.add_argument("--build-timestamp-utc", help="UTC timestamp override (ISO-8601)")
    parser.add_argument("--configuration", help="Build configuration (Debug/Release)")
    parser.add_argument("--target-name", default="VoidLink", help="Xcode target name")
    parser.add_argument("--platform", help="Build platform (iphoneos/iphonesimulator/appletvos)")
    parser.add_argument("--archs", help="Build architectures (e.g. arm64)")
    parser.add_argument("--sdk-name", help="Xcode SDK name")
    parser.add_argument("--xcode-version", help="Xcode version string")
    parser.add_argument("--xcode-build", help="Xcode build number")
    parser.add_argument("--sdk-version", help="SDK version string")
    parser.add_argument("--ci-run-id", help="GitHub Actions Run ID")
    parser.add_argument("--ci-run-url", help="GitHub Actions Run URL")
    parser.add_argument("--deps-manifest", help="Path to native dependencies manifest.txt")
    parser.add_argument("--deps-source-mode", help="Native dependencies build mode description")
    parser.add_argument("--verify-bundle", help="Verify an assembled .app bundle directory instead of generating")
    parser.add_argument("--expected-release-version", help="Expected releaseVersion when using --verify-bundle")
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    if args.verify_bundle:
        errors = verify_bundle(Path(args.verify_bundle).resolve(), args.expected_release_version)
        if errors:
            for err in errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"OK: Verified BuildMetadata, licenses, version, and publisher hygiene in {args.verify_bundle}")
        return 0

    if not args.output_dir:
        print("ERROR: --output-dir is required when generating metadata.", file=sys.stderr)
        return 2

    generate_all(args)
    print(f"Generated BuildMetadata resources in {args.output_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
