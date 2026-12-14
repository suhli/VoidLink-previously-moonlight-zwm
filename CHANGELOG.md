# Changelog

All notable changes in this unofficial fork (`suhli/VoidLink-previously-moonlight-zwm`, branch `dev`) relative to the upstream fork base (`The-Fried-Fish/VoidLink-previously-moonlight-zwm`, branch `Integration` at commit `201ecd73`, dated `2026-12-13`) are documented in this file.

Dates below reflect the actual Git commit timestamps recorded in this repository.

## [Unreleased] - `dev`

### Added
- **2026-12-14 (`3d9bfe9f`) — Optional Automatic Interactive Guides & Immediate Guide Termination**:
  - Added a global setting toggle **Show Interactive Guides Automatically** (`自动显示教程引导`) under `Settings > Others` (`SettingsSwiftUI.swift`, `TemporarySettings.swift`), enabled by default and persisted via an app/guide-version-independent `UserDefaults` key.
  - Suppressed all automatic onboarding triggers (`HostCardOnboarding`, `StreamViewOnboarding`, stream widget onboarding, `MagnifierOnboarding`, `LayoutEditorOnboarding`) and related side effects (such as gamepad overlay suppression) when disabled, while preserving manual guide restart in `LayoutOnScreenControlsViewController.swift`.
  - Added an always-available immediate **End Guide** action across all interactive onboarding modules (`Onboarding.swift`), cleaning up overlays, gesture interceptors, timers, `CADisplayLink`, probes, and temporary states and recording completion for the current guide version without disabling the global toggle.
  - Added localization entries across supported languages in `VoidLink/Localization/Localizable.xcstrings`.
- **2026-12-14 (`2f2f642d`) — Fork Notice Documentation**:
  - Added bilingual Fork Notice to `README.md` declaring the upstream repository, fork branch (`dev`), and changes relative to upstream.
- **2026-12-14 (`b785572c`) — Manual Unsigned IPA Build & GitHub Release Workflow**:
  - Added shared Xcode scheme `VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme` and updated `.gitignore` so `.github/` and shared schemes are tracked.
  - Reworked `.github/workflows/build.yml` to a manual `workflow_dispatch` workflow (**Build & Release Unsigned IPA**) targeting `macos-26` / Xcode 26 (`iphoneos`, `arm64`, `Release`, unsigned), validating version inputs, mapping 2/3/4-part versions to valid iOS `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` values, packaging `VoidLink-<version>-unsigned.ipa` + SHA256, and creating GitHub Releases tagged `v<version>` pinned to the exact built commit SHA without overwriting existing tags/releases.
- **2026-12-14 (`c011f2db`) — Upstream Sync Maintenance Documentation**:
  - Added `docs/UPSTREAM_SYNC.md` documenting removed EasyTier modules, original integration entry points, high-conflict files for future `upstream/Integration` merges, and anti-regression verification commands.
- **2026-12-14 (`25eb279b`) — Compliance & Provenance Documentation**:
  - Added `CHANGELOG.md`, `docs/DEPENDENCIES.md`, `THIRD-PARTY-NOTICES.txt`, and verbatim `licenses/` (`LGPL-2.1.txt`, `Apache-2.0.txt`, `Swift-Runtime-Library-Exception.txt`).
  - Added GPLv3 Section 5(a) modification notices with dates to the 23 source files modified by this fork.
- **2026-12-14 (Source-Built Native Dependencies & CI Cache Toggle)**:
  - Added `BuildScripts/build-ios-deps.sh` to build `FFmpeg 6.1.2` (`LGPL-2.1-or-later`), `SDL2 2.32.10` (`Zlib`), `Opus 1.4` (`BSD-3-Clause`), and `OpenSSL 3.3.2` (`Apache-2.0`) for iOS `arm64` directly from SHA256-verified official upstream source tarballs.
  - Replaced the prebuilt SwiftPM `OpenSSL-Package` binary target in `VoidLink.xcodeproj`, `moonlight-common.xcodeproj`, and `Package.resolved` with locally source-built static `libs/OpenSSL/lib/iOS/lib{ssl,crypto}.a`.
  - Integrated `BuildScripts/build-ios-deps.sh` and `actions/cache` into `.github/workflows/build.yml`, adding a manual boolean `discard_cache` input to force clean source rebuilds on demand.

### Changed
- **2026-12-14 (`85a52319`) — SemVer Prerelease Version Support in CI**:
  - Extended version validation in `.github/workflows/build.yml` to accept optional SemVer-style prerelease suffixes (e.g. `3.5.23-cus.rc1`, `3.5.23.1-beta.2`) while mapping the numeric core to iOS `CFBundleShortVersionString` / `CFBundleVersion` and automatically passing `--prerelease` to `gh release create` for suffixed versions.
- **2026-12-14 (`15eba854`) — Embedded Framework Signature Stripping in CI**:
  - Updated `.github/workflows/build.yml` to strip inherited upstream code signatures (`codesign --remove-signature` and `_CodeSignature` / `CodeResources` cleanup) from prebuilt embedded frameworks/dylibs (such as SPM `OpenSSL.framework`) during IPA staging before running unsigned verification checks.
- **2026-12-14 (Compliance & CI Packaging Update)**:
  - Refined `README.md` to clearly separate this unofficial fork from upstream App Store / TestFlight channels and upstream `Integration` branch references while preserving all upstream attribution and contributor credits.
  - Updated `.github/workflows/build.yml` to bundle `LICENSE.txt`, `THIRD-PARTY-NOTICES.txt`, and `licenses/` into `Payload/VoidLink.app/`, verify their presence in the packaged IPA, record resolved SPM dependency versions/commits from `Package.resolved`, and expand GitHub Release notes with pinned commit links, recursive submodule source checkout instructions, third-party source references, and prebuilt-binary compliance caveats.

### Removed
- **2026-12-14 (`c011f2db`) — Built-in EasyTier Integration Removed**:
  - Deleted `Integrations/EasyTier/` (including prebuilt `VoidLinkEasyTier.xcframework`, iOS/simulator Rust static archives `libvoidlink_easytier.a`, C ABI headers, modulemaps, manifest, `EasyTier-LICENSE.txt`, `StreamDiagnostics.inc`, `embed-core-payload.sh`, and EasyTier Swift modules).
  - Cleaned EasyTier references, `Embed ET Payload` Build Phase, EasyTier-only system library links (`Security.framework`, `SystemConfiguration.framework`, `libresolv.tbd`), and `VOIDLINK_EASYTIER_PROBE=1` from `VoidLink.xcodeproj/project.pbxproj`.
  - Removed EasyTier hooks across host discovery, HTTP/server-info/pairing, streaming, host settings, host cards, logging, and main frame UI while keeping LAN discovery, direct IP/domain, USB wired streaming, Sunshine / Sunshine-Foundation clipboard sync, external system VPNs (Tailscale/Headscale/ZeroTier), and Core Data backward compatibility (`virtualIP` schema attribute) intact.
  - Removed EasyTier-only camera permission (`NSCameraUsageDescription`) from `VoidLink/Limelight-Info.plist` and `InfoPlist.strings` (deleting `zh-Hans`/`zh-Hant`/`zh-HK` `InfoPlist.strings`), and removed 68 EasyTier-only localization keys from `VoidLink/Localization/Localizable.xcstrings`.
  - Updated `.github/workflows/build.yml` to fail builds if any EasyTier files or `otool -L` EasyTier dependencies appear in `VoidLink.app` or the packaged IPA.

---

## Commit Chronology (Fork Base -> `dev`)

| Date | Commit | Summary |
| --- | --- | --- |
| `2026-12-13` | `201ecd73` | *(Upstream base)* `Merge pull request #259 from JBsitekr/korean-localization` |
| `2026-12-14` | `3d9bfe9f` | `feat: add optional automatic interactive guides setting and immediate guide termination` |
| `2026-12-14` | `2f2f642d` | `docs: add fork notice and document changes relative to upstream` |
| `2026-12-14` | `b785572c` | `ci: build and release unsigned iOS IPA via manual workflow` |
| `2026-12-14` | `c011f2db` | `chore: remove built-in EasyTier integration and dependencies` |
| `2026-12-14` | `85a52319` | `ci: support SemVer prerelease suffixes in release version input` |
| `2026-12-14` | `15eba854` | `ci: strip inherited signatures from prebuilt embedded frameworks before IPA packaging` |
| `2026-12-14` | `25eb279b` | `docs(compliance): add dependency audit, third-party notices, changelog, and CI license bundling` |
