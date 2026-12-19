# Changelog

All notable changes in this unofficial fork (`suhli/VoidLink-previously-moonlight-zwm`, branch `dev`) relative to the upstream fork base (`The-Fried-Fish/VoidLink-previously-moonlight-zwm`, branch `Integration` at commit `201ecd73`, dated `2026-12-13`) are documented in this file.

Release sections below are organized by actual Git Release Tags verified on `origin` (`v3.5.23-cus.rc1` → `15eba854`, `v3.5.23-cus.rc2` → `88cf2bee`). Dates reflect the actual Git commit timestamps recorded in this repository (GitHub Release publication timestamps were not separately queried via the GitHub API). Historical entries preserve what was true at the time each version was released.

---

## [Unreleased] - `dev`

Commits on `dev` after tag `v3.5.23-cus.rc2` (`88cf2bee`).

### Added
- **2026-12-19 — Adaptive Scrollable Layout Editor Top Toolbar (iPhone & iPad)**:
  - Fixed top toolbar overflow/overlap in `LayoutOnScreenControlsViewController` (`VoidLink/ViewControllers/CustomOSCViewControl/LayoutOnScreenControlsViewController.swift`, `VoidLink/Base.lproj/iPad.storyboard`, `VoidLink/Base.lproj/iPhone.storyboard`) where conflicting `fillEqually` / fixed `50pt` width / forced-center Trash wrapper constraints caused "Floating Joystick" and "Gesture Mapping" entries to overflow off-screen or collide with existing buttons on iPad mini and cramped buttons on narrow iPhones.
  - Unified iPhone and iPad around a single container-width & safe-area adaptive toolbar layout (`LayoutEditorToolbarLayout`): pins the Exit button at the leading safe-area edge, keeps full `>= 44×44pt` hit targets, displays all tool buttons without scrolling whenever container width permits (including iPad mini landscape & portrait), and enables horizontal scrolling with edge-fade affordance and button-drag scroll cancellation when width is constrained; added 5 regression tests in `VoidLinkTests/LayoutEditorLogicTests.swift`.
- **2026-12-19 — Diagnostics Runtime Fixes, Duplicate Source Cleanup & macOS Verification Workflow**:
  - Fixed `PrivacyRedactor.bearerOrAuthHeaderRegex` in `VoidLink/Diagnostics/Core/LogCoreTypes.swift` so `Authorization: Bearer <token>` and `Proxy-Authorization` headers redact the credential value rather than only the scheme prefix; fixed same-millisecond pre-context event inclusion in `VoidLink/Diagnostics/Export/DiagnosticsExporter.swift`; fixed pre-write file rotation retention enforcement (`maxFileCount`) and deterministic tie-breaking in `VoidLink/Diagnostics/Storage/LogStorageManager.swift`; added test-only `LogConfigurationStore.flushNotificationsSync()` and directory-creation guard in `VoidLinkTests/DiagnosticsLoggingTests.swift` (bringing `VoidLinkTests` to 63/63 passing on iOS Simulator).
  - Removed duplicate `SceneDelegate.m` compile-source entry in `VoidLink.xcodeproj/project.pbxproj`, added macOS local verification loop constraints to `AGENTS.md`, and updated `docs/TESTING.md` with verified macOS build & XCTest results.
- **2026-12-19 — Multi-Runner CI Support (`macos-latest` / `getmac` / `self-hosted`), Xcode 27+ & Simulator Test Fixes**:
  - Updated `.github/workflows/build.yml` and `.github/workflows/test.yml` to support GitHub Public (`macos-latest`, fallback `macos-26`), GetMac (`getmac`), and self-hosted macOS runners (`self-hosted` routed to `["self-hosted", "macOS"]`) with `/opt/homebrew/bin` PATH setup, non-sudo `DEVELOPER_DIR` fallback, Xcode `>= 26` (including 27.x+) selection, Xcode 27+ Metal Toolchain detection, workspace-isolated `DerivedData`/`SourcePackages`, stale archive cleanup, and `-scmProvider system` SwiftPM fallback.
  - Added missing `../libs/opus/include-iOS-Sim/opus` to `moonlight-common.xcodeproj` Simulator `HEADER_SEARCH_PATHS[sdk=iphonesimulator*]` so iOS Simulator builds and `VoidLinkTests` compile cleanly; fixed macOS `_resolve_swift_frontend` mock isolation in `BuildScripts/local_checks/swift_checker.py`, added CI runner regression tests in `BuildScripts/tests/test_build_ios_deps_script.py`, and synced `docs/BUILD.md`, `docs/DEPENDENCIES.md`, and `docs/TESTING.md`.
- **2026-12-19 — Reusable macOS Environment Check & Idempotent Bootstrap Scripts**:
  - Added Apple Silicon-aware, Bash 3.2-compatible `BuildScripts/check-macos-env.sh` and `BuildScripts/bootstrap-macos.sh` reusing CI's Xcode 26+ detection, locked recursive submodule initialization, pinned `ast-grep` local setup, `BuildScripts/build-ios-deps.sh`, and `-onlyUsePackageVersionsFromResolvedFile` SwiftPM resolution without running blind `brew upgrade` or mutating system proxy/Keychain/Shell config.
  - Updated `docs/BUILD.md` with macOS one-step audit/bootstrap usage and added script safety regression tests in `BuildScripts/tests/test_build_ios_deps_script.py`.
- **2026-12-16 — Non-macOS Local Static Analysis & Development Validation Workflow**:
  - Added repeatable local toolchain installer (`BuildScripts/setup-local-tools.py`) and unified validation CLI (`BuildScripts/check-local.py` supporting `--fast`, `--deep`, `--all`, `--changed`, `--doctor`, `--json`) under `BuildScripts/local_checks/` covering official Swift `6.4.4` `swift-frontend -parse` (plus host `swiftc -typecheck` on pure-Foundation modules in Deep mode), Clang `21.1.6` `-fsyntax-only` on SDK-free C/C++ targets (`NativeLogBridge.h`, `Limelight.h`, `moonlight-audio-haptics`), `ast-grep 0.51.3` AST rules, cross-file SwiftUI/ObjC-bridging/import/availability/Xcode project integrity analyzers, optional `SwiftLint` / `xcross` hooks, and explicit `PASS`/`FAIL`/`SKIPPED`/`UNAVAILABLE`/`UNSUPPORTED` status boundaries.
  - Added 11 positive/negative regression tests in `BuildScripts/tests/test_local_validation.py` derived from historical macOS CI failures (`726cf9af`, `be2eda77`, `ee13056a`, `64d6b82a`), ignored `.local-tools/` and `.local-check-cache/` in `.gitignore`, added `docs/LOCAL_VALIDATION.md`, and updated `AGENTS.md`, `docs/TESTING.md`, and `docs/BUILD.md`.
- **2026-12-15 (`d9a4621c`) — Japanese (`ja`) Localization & Widget Label Polish (Selective Upstream Backport)**:
  - Structurally merged Japanese (`ja`) localizations from upstream for existing fork features (`1253` keys in `Localizable.xcstrings`, `242` in `iPhone.xcstrings`, `248` in `iPad.xcstrings`) and registered `ja` in `VoidLink.xcodeproj` `knownRegions` without reintroducing EasyTier strings or `ja.lproj/InfoPlist.strings`.
  - Merged Chinese/Hong Kong label updates for `=pressureCurve` and `=pushToTalk`.
- **2026-12-15 (`df3c61a1`, `959fa639`) — Backport Regression Tests & Selective Upstream Sync Workflow**:
  - Added `VoidLinkTests/UpstreamBackportRegressionTests.swift` covering folded widget interaction policy, portrait aspect ratio scoping, deferred embedding save confirmation, and stable profile selection resolution.
  - Formalized the long-term selective backport workflow, local feature protection inventory, and per-commit upstream sync ledger in `docs/UPSTREAM_SYNC.md`.
- **2026-12-15 (`656048fb`, `aa7f839c`, `42d9a0ee`) — Redesigned About Screen & Automated Build Metadata Pipeline**:
  - Removed hardcoded upstream publisher/ICP registration strings, promotional slogans, and QQ/community links from `VoidLink/AboutView.swift` and `VoidLink/Localization/Localizable.xcstrings` while preserving all upstream copyrights, attributions, and existing IAP verification logic.
  - Added `BuildScripts/app-metadata-static.json` and stdlib-only `BuildScripts/generate-app-metadata.py` (with unit tests in `BuildScripts/tests/test_generate_app_metadata.py`) to generate `BuildMetadata/{AppMetadata.json,BuildInfo.json,Contributors.json,Dependencies.json,CHANGELOG.md}` and bundle `LICENSE.txt`, `THIRD-PARTY-NOTICES.txt`, and `licenses/` directly into `VoidLink.app` via an Xcode Run Script Build Phase without mutating the Git working tree.
  - Added modular `VoidLink/About/` (`AppMetadataModels.swift`, `AppMetadataLoader.swift`, `AboutComponents.swift`, `AboutDetailViews.swift`) and redesigned `AboutView.swift` / `AboutViewController.swift` with 6 native SwiftUI detail views (Source Code, Changelog, Contributors & Credits, Open Source Licenses, Third-Party Dependencies, Build Information) supporting offline viewing, light/dark themes, Dynamic Type, full release version display, diagnostic copy, iOS/iPadOS/tvOS, and safe local/preview fallbacks.
  - Updated `.github/workflows/build.yml` to inject full release version and CI metadata into `xcodebuild archive`, run metadata generator unit tests, and verify bundle metadata, license files, version consistency, secret/path hygiene, and absence of upstream publisher/ICP strings.
  - Added `VoidLinkTests/AppMetadataTests.swift` covering metadata loading, full release version priority, diagnostic formatting, and missing/invalid resource fallbacks.
- **2026-12-15 (`205809dd`, `10965fe3`, `a93f1147`, `e67b548d`, `4d381688`, `2a0c979d`) — Unified Logging & Runtime Diagnostics System**:
  - Added zero-dependency `VoidLink/Diagnostics/` subsystem (`AppLogger`, `LogConfiguration`, `LogCoreTypes`, `LogStorageManager`, `DiagnosticsMetrics`, pure-Swift `MinimalZipWriter` / `DiagnosticsExporter`, `NativeLogBridge` / `DiagnosticsObjCBridge`, and native SwiftUI `DiagnosticsSettingsView` / `DiagnosticsLogViewerView` / `DiagnosticsViewController` accessible from `Settings > Others > Logs & Diagnostics` and the in-stream toolbox).
  - Replaced `#ifdef DEBUG`-stripped `NSLog` macros in `Logger.h/.m` with runtime-configurable `VLLog*` / `AppLogger` logging active in Release builds with fast-path gating, hot-path rate limiting/sampling, and privacy redaction (preventing plaintext PIN/salt/key/IP/MAC leaks).
  - Added `VoidLinkTests/DiagnosticsLoggingTests.swift`, `BuildScripts/check-logging-policy.py` (integrated into `.github/workflows/build.yml`), `BuildScripts/tests/test_check_logging_policy.py`, `docs/DIAGNOSTICS.md`, `docs/LOGGING_GUIDELINES.md`, and `docs/audits/LOGGING_AUDIT.md`.
- **2026-12-15 (`6317a9ae`, `96dc5ebb`, `558fd8db`, `8b0d2da0`, `fdeb2fc5`) — Logging & Diagnostics Second-Review Remediation, Full First-Party Migration, iOS Simulator Deps & Automated XCTest CI**:
  - Redesigned `LogStorageManager` & `AppLogger` into an end-to-end bounded single-consumer storage pipeline (`1024` events / `2 MB` cap, at most 1 scheduled `ioQueue` drain task, priority eviction `TRACE -> DEBUG -> INFO -> WARN/ERROR`, injectable `LogStorageWriter`), separated non-blocking `requestFlush()` / `flushAsync()` / `flushForExport()` from test-only `flushSync()`, and removed duplicate sync flush during stream teardown.
  - Hardened diagnostic export scoping (`DiagnosticsExporter`): unified scope filtering across logs, markers, metrics, session info, and build metadata; removed silent fallback to global `recentEvents()` (explicit `emptyReason`); added opt-in `[PRE-CONTEXT]` window; persisted per-run build metadata (`runs/run-<id>.json`) with `"Unknown"` fallback for historical logs; and switched to chunked `StreamingFileZipWriter`.
  - Added `ConnectionAttemptRecord` (`beginConnectionAttempt` / `endConnectionAttempt`) linked to `StreamSession` and `DiagnosticSessionRecord`, stale-callback protection on `endStreamSession`, context-aware consecutive duplicate aggregation with timed summary flush, isolated bounded rate-limit cache, non-consuming scoped `logOnce` (Swift & ObjC), and serialized generation-guarded `LogConfigurationStore` / timer expiration.
  - Optimized hot paths with O(1) `CircularBuffer`, pre-format native rate-limiting (`vl_log_should_emit_rate_limited`), strict real-time non-blocking numeric POD ring (`emitRealtimeNumericEvent` / `vl_log_emit_rt_numeric`), pre-format Moonlight C classification, and incremental visible-only `DiagnosticsLogViewerView`.
  - Upgraded `PrivacyRedactor` to ephemeral-key **HMAC-SHA256** (`CommonCrypto`) with IPv6, URL userinfo, `Authorization`/`Bearer`/`Cookie`, XML/JSON secrets, local user path coverage, and redact-before-truncate ordering.
  - Migrated all 31 remaining first-party raw logging files (166 calls including `MicHandler.swift`, `ControllerSupport.m`, `StreamView.m`, `CommandManager.swift`, `mkcert.c`) and expanded `BuildScripts/check-logging-policy.py` across all first-party source under `VoidLink/`.
  - Extended `BuildScripts/build-ios-deps.sh` with `--platform iphonesimulator` (`arm64`) isolated `include-iOS-Sim` / `lib/iOS-Sim` outputs and Mach-O platform (`vtool`/`otool`) verification; added formal `VoidLinkTests` Unit Testing Bundle Target (9 test suites including `DiagnosticsBenchmarkTests.swift`), registered `<Testables>` in `VoidLink.xcscheme`, and added `.github/workflows/test.yml` (Linux static/Python checks + path-filtered macOS iOS Simulator XCTest & Release build verification).
  - Archived second-review audit trail in `docs/audits/LOGGING_FOLLOWUP_AUDIT.md` and synchronized `docs/DIAGNOSTICS.md`, `docs/LOGGING_GUIDELINES.md`, `docs/BUILD.md`, `docs/TESTING.md`, `docs/DEPENDENCIES.md`, `AGENTS.md`, and `README.md`.
- **2026-12-15 (`61ae78af` & subsequent docs audit) — Dependency Provenance Reorganization & Repository Documentation Suite**:
  - Rewrote `docs/DEPENDENCIES.md` as the current-state dependency & provenance authority with standardized status definitions, platform build coverage, in-app metadata boundaries, licensing/Corresponding Source status, and remaining open tasks.
  - Archived historical prebuilt binary audit evidence (`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`) and legacy build notes (`docs/audits/HISTORICAL_BUILD_NOTES.md`), marking `libs/Build.txt`, `libs/Build-OpenSSL.txt`, and `BuildScripts/build-libopus.sh` as legacy.
  - Added `docs/BUILD.md`, `docs/TESTING.md`, and `AGENTS.md`, streamlined bilingual `README.md`, updated `.github/ISSUE_TEMPLATE/bug_report.md` for this fork, and fixed the invalid `git merge-base` command in `docs/UPSTREAM_SYNC.md`.

### Fixed
- **2026-12-19 — Intermittent iOS/iPadOS Stream Audio Silence, Dual-Backend Isolation & Recovery Diagnostics**:
  - Eliminated dual audio backend resource conflict in `VoidLink/Stream/Connection.m` (`ArInit`/`ArCleanup`): AVAudioEngine sessions no longer initialize or open SDL2 audio devices (and SDL2 sessions no longer instantiate `AVAudioEngine`/`AVAudioPlayerNode`), and active backend ownership is snapshotted per session so mid-stream `useSystemAudioEngine` setting reloads never switch an active stream onto an uninitialized backend.
  - Added full `AVAudioSession` category/mode/options/activation error handling and playback fallback, verified `audioEngine.isRunning && audioPlayerNode.isPlaying` before marking playback ready, serialized control-plane operations on a dedicated `audioControlQueue` with session/playback generation guards (`VLAudioPlaybackStateTracker`), separated normal queue backpressure cooldown from engine/consumer-stall fault recovery (fixing permanent silence when buffers stop draining and bounded SDL2 queue overflow instead of infinite sleep), and enabled `AVAudioEngineConfigurationChangeNotification`, `AVAudioSessionRouteChangeNotification`, `AVAudioSessionMediaServicesWereResetNotification`, foreground/PiP (`StreamFrameViewController.m`), and microphone/VPIO transition (`MicHandler.swift`) playback recovery on iOS/iPadOS while preserving tvOS, surround sound, and low-latency playback.
  - Added Release-capable aggregated non-blocking audio diagnostics (`media.audio.playback`: backend, session/generation, AudioSession state & route types, engine/player status, packet/Opus decode counts, PCM peak, queued/rendered progress, drop/backpressure/mute reasons, and recovery attempts/outcomes) and 6 regression tests in `VoidLinkTests/AudioPlaybackLifecycleTests.swift`.
- **2026-12-19 — Virtual Gamepad Input Lifecycle, Rebinding, Active Mask & Runtime Diagnostics**:
  - Fixed virtual gamepad input lifecycle regressions across layout reloads, iPad window resize/rotation, and stream session transitions: bound `OnScreenWidgetView.widgetInputOwnerId` to `(sessionGeneration, widgetInstanceId, sequence)`, guarded delayed folder/stick/combo cleanup blocks against replaced or detached widgets, removed unconditional delayed stick-clearing on `didMoveToSuperview`, and prevented unbacked `OnScreenControls` instances from overwriting `OnScreenControls.shared()`.
  - Synchronized `OnScreenControls` / `ControllerSupport` / `OnScreenWidgetView` / `MotionHandler` lifecycle (`OnScreenWidgetView.rebindActiveOnScreenControls:`, `OnScreenControls.clearSharedIfMatching:`, session generation advancement on stream teardown/reload), fixed `ControllerSupport.reportControllerArrival:` to use `voidController.playerIndex` when `controller == nil` and auto-enable `_oscEnabled` on virtual controller input so `activeGamepadMask` never drops virtual gamepad 0, reset `_oscEnabled` and `_oscController.reportedArrival` on `ControllerSupport.cleanup`, and hardened `LayoutOnScreenControlsViewController` / `StreamFrameViewController` / `StreamViewOnboarding` against stale `editMode` or dismissed onboarding probe blocking.
  - Added Release-capable, rate-limited structured runtime diagnostics (`input.gamepad` / `input.joystick`) covering `OnScreenControls` binding, controller arrival/send return codes, `playerIndex`, `activeGamepadMask`, button flags, stick values, and blocked/dropped input paths; added 4 regression tests in `VoidLinkTests/ButtonActivationTests.swift`.
- **2026-12-16 — Fail-Closed Cross-Platform Swift AST Extraction & macOS Xcode Compatibility (`swift_objc_interop.py`)**:
  - Fixed GitHub Actions #20 macOS unit test failure (`e5cdeb90`, where 6 interop tests failed with `Indexed 0 target-scoped Swift @objc type(s)`) by removing `-enable-experimental-feature ParserASTGen` (rejected by production Apple Xcode Swift compilers where `AvailableInProd = false`), switching to standard `swift-frontend -frontend -dump-parse -swift-version 5 -target <triple> -` with line-preserving Swift `#if` platform filtering, and resolving macOS `swiftc`/`swift-frontend` via `xcrun --find` and `DEVELOPER_DIR` instead of falling back to the `/usr/bin/swiftc` driver shim.
  - Eliminated fail-open error swallowing in `_dump_and_extract_swift_file()` and `run_swift_objc_interop_check()`: now inspects exit codes, stdout/stderr, AST `(source_file ...)` root validity, timeouts, and unsupported flags; distinguishes legitimate empty declarations from compiler/parse failures; refuses to cache failed extractions; validates versioned cache envelopes (`v4`, including compiler version, frontend path, target triple, flags, and active defines); reports detailed host/toolchain/command/coverage diagnostics; supports Swift 5.x–6.x AST S-expression variants (including `stderr` dumps and `non_objc_attr`); and added 11 fail-closed & cross-platform regression tests in `BuildScripts/tests/test_local_validation.py` (52/52 Python unit tests passing).
- **2026-12-16 — Swift/Objective-C Preposition Selector Fix (`DiagnosticsViewController`) & AST-Backed Cross-Language Interop Checker**:
  - Fixed GitHub Actions #19 compilation error (`VoidLink/ViewControllers/StreamFrameViewController.m:1359`: `no visible @interface for 'DiagnosticsViewController' declares the selector 'initWithInStreamMode:'`) by adding explicit `@objc(initWithInStreamMode:)` on `DiagnosticsViewController.init(inStreamMode: Bool = false)` (Swift's `Decl.cpp` preposition rule omits `"With"` when the first argument label begins with a preposition such as `"in"`, synthesizing `initInStreamMode:` instead of `initWithInStreamMode:`).
  - Added explicit `@objc(...)` selector annotations across `VLDiagnosticsBridge` static methods in `VoidLink/Diagnostics/Bridge/DiagnosticsObjCBridge.swift` to insulate first-party cross-language bridge selectors from implicit synthesis rules, and removed the duplicate `#include "VoidLink-Swift.h"` in `VoidLink/Stream/Connection.m`.
  - Replaced the narrow hardcoded 2-class selector regex in `BuildScripts/local_checks/project_checker.py` with a general, target- and platform-scoped Swift <-> Objective-C interop analyzer (`BuildScripts/local_checks/swift_objc_interop.py`) powered by official `swift-frontend -dump-parse -enable-experimental-feature ParserASTGen` per iOS/tvOS target triple and Swift's exact `Decl.cpp` + 30-word `PartsOfSpeech.def` preposition synthesis rules, with method-scoped ObjC receiver resolution, explicit tracking of Apple SDK unverifiable superclass calls, and 6 new test groups covering 14 positive/negative interop scenarios in `BuildScripts/tests/test_local_validation.py` (41/41 Python unit tests passing).
- **2026-12-16 — Full Local Static & Semantic Audit Compile, Link, Build & Runtime Fixes**:
  - Fixed Swift escaping-closure capture error in `VoidLink/Diagnostics/Storage/LogStorageManager.swift` (`streamEvents` / `forEachEventInJSONLFileLocked`), preserving non-escaping `filter`/`onEvent` semantics, aborting immediately on throw with accurate corrupted-line accounting, and adding deterministic temp-handle/ZIP cleanup in `DiagnosticsExporter.swift`.
  - Fixed OpenSSL 3.3.2 iOS Simulator `Configure` failure (`target already defined - iossimulator-xcrun (offending arg: arm64)`) in `BuildScripts/build-ios-deps.sh` by switching Simulator to OpenSSL 3.3.2's native `iossimulator-arm64-xcrun` target and removing the split `-arch "${TARGET_ARCH}"` argument.
  - Fixed Objective-C PCH header include path in `VoidLink/Utility/Logger.h` (`../Diagnostics/Bridge/NativeLogBridge.h`), converted `NativeLogBridge.mm` to pure Objective-C `NativeLogBridge.m` (C11 `<stdatomic.h>`) so `#import "VoidLink-Swift.h"` no longer fails on `@import` directives in Objective-C++, added `extern "C"` linkage around `#ifdef __OBJC__` bridge functions in `NativeLogBridge.h`, enabled Moonlight Common C `ClLogMessage` callback in Release builds (`Connection.m`), and fixed `NSInteger` `%ld` format specifier in `VideoDecoderRenderer.m`.
  - Fixed `VoidLinkTests/` compilation issues (`@MainActor` isolation via `nonisolated` geometry helpers on `WidgetQuickActionBar` and `WidgetCanvasView`, missing `UIKit`/`CoreGraphics` imports across 6 test files, `CGFloat`/`Double` mismatch in `UpstreamBackportRegressionTests.swift`, explicit closure return types in `DiagnosticsLoggingTests.swift`) and tvOS build errors (`AboutComponents.swift`, `DiagnosticsViewController.swift`, `AboutView.swift`).
  - Fixed runtime bugs found during audit: retained `DiagnosticsExporter` for in-flight `exportArchiveAsync` so UI export no longer silently hangs, replaced stored-property `os_unfair_lock_s` address-taking with heap-allocated `DiagnosticsUnfairLock` (iOS 14.0+ exclusivity-safe), broke the strong retain cycle between `AboutViewController` and `AboutView`, removed unlocked `activeDiagnosticSession` read in `AppLogger.swift`, and switched `TouchOwnershipManager` log conversions to non-trapping `Int64(truncatingIfNeeded:)`.
  - Expanded `BuildScripts/local_checks/` with a general target- and build-setting-aware Objective-C++ compatibility analyzer (`objcpp_checker.py`, tracing direct/transitive/PCH/`<Module>-Swift.h` `@import` graphs with cycle safety, respecting `-fmodules` + `-fcxx-modules` target/file flags, and validating cross-language `extern "C"` linkage and declaration/implementation parity), plus `swift-non-escaping-closure-capture`, `swift-os-unfair-lock-address`, `objc-header-subpath-not-found`, test-target `UIKit`/`CoreGraphics` import checks, OpenSSL `Configure` split-`-arch` guard, and `-emit-sil` Deep Swift check (35/35 Python unit tests passing).
- **2026-12-15 (`25318cc6`) — Widget Editor Presentation Guard, Default Portrait Aspect Ratio Scoping & Folded Widget Touch State**:
  - Prevented duplicate presentation of the widget layout editor and profile selector when a single touch/slide crosses overlapping widgets (`beginWidgetToolPresentation`, fresh controller instantiation, main-thread enforcement, and presentation-failure/teardown lock release) while preserving `StreamView.resetTouchAndVirtualInputState`.
  - Restricted the `4:7` iPhone portrait aspect ratio override (`portraitAspectRatioOverride`) strictly to `Default` base layouts (including embedded layouts using `Default`), preventing standalone custom profiles from being distorted.
  - Fixed folded widget touch interaction state (`FoldedWidgetInteractionPolicy`) across rapid fold/unfold transitions in streaming and edit modes while respecting `FloatingJoystickController` mutual exclusion, and added `OnScreenWidgetView.releaseActiveStreamingInputState()` to release active touches, locks, auto-tap, `VirtualInputStateManager` holdings, and stick/pad inputs on fold, hide, delete, or global input reset.
- **2026-12-15 (`f7305235`) — Deferred `embedWithDefaultLayout` Persistence & Stable Profile Selection**:
  - Updated layout save confirmation (`LayoutSaveConfirmationState` & `presentLayoutSaveConfirmation`) so toggling `embedWithDefaultLayout` modifies temporary state only and persists on explicit confirmation, preventing side effects on cancellation, profile switch, save failure, or duplicate taps.
  - Updated `OSCProfilesManager` (`OSCProfileSelectionResolver`) to preserve the currently selected profile by stable profile name across default template imports instead of forcing index `0`, with bounds, deletion, and fallback hardening.

### Changed
- **2026-12-16 — Configurable macOS Runner Selection (`macos-latest` / `getmac`) in IPA Build Workflow**:
  - Added a `runner` choice input (`macos-latest` default, `getmac` on-demand) to `.github/workflows/build.yml` with `runs-on: ${{ inputs.runner || 'macos-26' }}` fallback for non-dispatch triggers, plus ARM64 runner environment preparation (`/opt/homebrew/bin` PATH wiring, `cmake`/`gh` check, and `DEVELOPER_DIR`-backed Xcode 26.x selection without hardcoded runner paths).
- **2026-12-15 (`85811e01`) — Ignore Python Bytecode Cache**:
  - Added `__pycache__/` and `*.py[cod]` to `.gitignore`.

---

## [3.5.23-cus.rc2] - 2026-12-15 *(Pre-release)*

- **Git Tag**: `v3.5.23-cus.rc2`
- **Target Commit**: `88cf2bee2e2f8b527faf0d554a2586a573aa4555` (`15eba854..88cf2bee`)

### Added
- **2026-12-14 (`25eb279b`) — Compliance & Provenance Documentation**:
  - Added `CHANGELOG.md`, `docs/DEPENDENCIES.md`, `THIRD-PARTY-NOTICES.txt`, and verbatim `licenses/` (`LGPL-2.1.txt`, `Apache-2.0.txt`, `Swift-Runtime-Library-Exception.txt`).
  - Added GPLv3 Section 5(a) modification notices with dates to the 23 source files modified by this fork.
  - Updated `.github/workflows/build.yml` to bundle `LICENSE.txt`, `THIRD-PARTY-NOTICES.txt`, and `licenses/` into `Payload/VoidLink.app/`, verify their presence in the packaged IPA, record resolved SwiftPM pins from `Package.resolved`, and expand GitHub Release notes with pinned commit links and recursive submodule instructions.
- **2026-12-14 (`18c66291`) — Source-Built Native Dependencies & CI Cache Toggle**:
  - Added `BuildScripts/build-ios-deps.sh` to build `FFmpeg 6.1.2` (`LGPL-2.1-or-later`), `SDL2 2.32.10` (`Zlib`), `Opus 1.4` (`BSD-3-Clause`), and `OpenSSL 3.3.2` (`Apache-2.0`) for iOS `arm64` directly from SHA256-verified official upstream source tarballs.
  - Replaced the prebuilt SwiftPM `OpenSSL-Package` binary target in `VoidLink.xcodeproj`, `moonlight-common.xcodeproj`, and `Package.resolved` with locally source-built static `libs/OpenSSL/lib/iOS/lib{ssl,crypto}.a`.
  - Integrated `BuildScripts/build-ios-deps.sh` and `actions/cache` into `.github/workflows/build.yml`, adding a manual boolean `discard_cache` input to force clean source rebuilds on demand.
- **2026-12-14 (`7c433067`) — Configurable Grid Snapping & Unified Alignment Guidelines**:
  - Added `VoidLink/LayoutEditor/GridSnapEngine.swift` with canvas-relative `GridOverlayView`, `GridSnapPreferences` (`UserDefaults`), `GridSettingsViewController`, deterministic smart-guideline + grid snapping with hysteresis, proportional aspect-preserving size snapping, and debounced haptic feedback.
  - Unified snapping and alignment guideline calculation across `OnScreenWidgetView.swift`, `LayoutOnScreenControls.h/.m`, and `LayoutOnScreenControlsViewController.swift`, preserving initial finger-to-center drag offset for both custom widgets and legacy OSC layers.
- **2026-12-14 (`d3a069aa`) — Layout Editor Interaction Overhaul & Unified Undo**:
  - Added `VoidLink/LayoutEditor/WidgetSelectionController.swift`, `WidgetQuickActionBar.swift`, and `LayoutUndoManager.swift`.
  - Changed single-tap selection to highlight only (with dashed edit outlines for fully transparent widgets) without auto-opening the detail config panel; tapping blank canvas deselects and closes panels/bars cleanly.
  - Added two-finger proportional pinch resize anchored to component center with grid size snapping while suppressing single-finger drag, long-press, and double-tap during pinch.
  - Added long-press (`480ms`) floating `WidgetQuickActionBar` (undo, non-blocking undoable delete, detail config, background opacity slider) with automatic safe-area/edge placement, and removed drag-to-trash as the primary deletion flow.
  - Added rapid double-tap overlap cycling ordered front-to-back by Z-order without changing component layering, and replaced per-widget position-only undo with snapshot-based `LayoutUndoManager` covering move, resize, opacity, delete, add, edit, Z-order, and folder/batch actions.
- **2026-12-14 (`1b8fff50`) — Long-Press Lock, Continuous Auto-Tap & Multi-Source Input Ownership**:
  - Added `VoidLink/Input/ButtonActivationController.swift` providing `VirtualInputStateManager` (reference-counted multi-source ownership for gamepad buttons, analog triggers, keyboard keys, and mouse buttons) and `ButtonActivationController` (edge-aware drag-to-target lock & `SafeTimer`-based continuous auto-tap with mutual exclusion and corner status badges).
  - Extended `OnScreenButtonState` (`NSSecureCoding` backward-compatible defaults, disabled by default), `OSCProfilesManager`, `OnScreenWidgetView`, `StreamView`, and `LayoutOnScreenControlsViewController` detail panel controls for eligible button widgets.
- **2026-12-14 (`2eaf41d4`) — Unified Touch Ownership Manager & Floating Joystick Mode**:
  - Added `VoidLink/Input/TouchOwnershipManager.swift` (`TouchOwnershipArbitrator` / `TouchOwnershipManager`) and `VoidLink/Input/FloatingJoystickController.swift` (`FloatingJoystickMath`, `FloatingJoystickController`, `FloatingJoystickEditorDividerView`, `FloatingJoystickSettingsViewController`).
  - Persisted per-profile Floating Joystick settings on `OSCProfile` (disabled by default) with normalized split ratio, independent left/right zone enables/radii/sensitivity/deadzones/axis inversion, fixed vs. dynamic-follow origin, circular clamping, touch-only indicators, optional L3/R3 double-tap, gyro mixing, and non-destructive runtime suppression of fixed virtual sticks, touchpad widgets, and blank-area mouse/native touch.
  - Added `StreamView.resetTouchAndVirtualInputState` and hooked cleanup across `touchesCancelled`, disconnect/exit, background/resign-active, profile/mode switches, menus, layout editor entry, rotation, and gamepad presence changes without clearing physical controller input.
- **2026-12-14 (`b1a209cb`) — Multi-Finger Gesture Mapping & Conflict Arbitration**:
  - Added `VoidLink/Input/GestureMappingController.swift` (`MultiFingerGestureStateMachine`, `GestureMappingController`, `GestureMappingSettingsViewController`) supporting 2- and 3-finger side-by-side press and swipe-down mapped to `CommandManager` gamepad buttons and analog triggers (`LT`/`RT`), persisted per `OSCProfile` (all unbound by default) with `NSData.self` secure-coding support in `OSCProfilesManager`.
  - Integrated gesture disambiguation with `TouchOwnershipManager` and `StreamView` (zero latency when unbound, strict 2- vs. 3-finger and press-vs.-swipe prefix disambiguation, dual-stick fallback preserving initial touch origins, and `CustomTapGestureRecognizer` suppression for soft-keyboard / right-click coexistence).
- **2026-12-14 (`7c76d157`, `0a48ee30`) — Localization, Swift/ObjC Bridging Hardening & Unit Test Suites**:
  - Added 65 English and Simplified Chinese (`zh-Hans`) localization keys to `VoidLink/Localization/Localizable.xcstrings`.
  - Added UI-independent XCTest suites under `VoidLinkTests/` (`GridSnapEngineTests.swift`, `LayoutEditorLogicTests.swift`, `ButtonActivationTests.swift`, `FloatingJoystickAndOwnershipTests.swift`, `GestureMappingStateMachineTests.swift`) and explicit `NS_SWIFT_NAME` / `@objc` bridging annotations.

### Fixed
- **2026-12-15 (`6809c6b6`) — CI `pipefail` SIGPIPE Handling**:
  - Avoided `SIGPIPE` under `set -o pipefail` when checking static library symbols and IPA archive entries with `grep -q` in `BuildScripts/build-ios-deps.sh` and `.github/workflows/build.yml`.
- **2026-12-15 (`dbcdd2bb`, `88cf2bee`) — Xcode 26 Swift / ObjC Compilation Fixes**:
  - Resolved Swift access control, double-optional unwrapping, flattened optional chaining, and Objective-C initializer compilation errors.

---

## [3.5.23-cus.rc1] - 2026-12-14 *(Pre-release)*

- **Git Tag**: `v3.5.23-cus.rc1`
- **Target Commit**: `15eba8547d1d8b6c27e5fae2d9e821e186108cc0` (`201ecd73..15eba854`)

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
  - Added `docs/UPSTREAM_SYNC.md` documenting removed EasyTier modules, original integration entry points, high-conflict files for future upstream syncs, and anti-regression verification commands.

### Changed
- **2026-12-14 (`85a52319`) — SemVer Prerelease Version Support in CI**:
  - Extended version validation in `.github/workflows/build.yml` to accept optional SemVer-style prerelease suffixes (e.g. `3.5.23-cus.rc1`, `3.5.23.1-beta.2`) while mapping the numeric core to iOS `CFBundleShortVersionString` / `CFBundleVersion` and automatically passing `--prerelease` to `gh release create` for suffixed versions.
- **2026-12-14 (`15eba854`) — Embedded Framework Signature Stripping in CI**:
  - Updated `.github/workflows/build.yml` to strip inherited upstream code signatures (`codesign --remove-signature` and `_CodeSignature` / `CodeResources` cleanup) from embedded frameworks/dylibs during IPA staging before running unsigned verification checks. *(Historical note: originally motivated by the prebuilt SwiftPM `OpenSSL.framework`, which was later removed in `v3.5.23-cus.rc2`; the fallback stripping safeguard remains in CI.)*

### Removed
- **2026-12-14 (`c011f2db`) — Built-in EasyTier Integration Removed**:
  - Deleted `Integrations/EasyTier/` (including prebuilt `VoidLinkEasyTier.xcframework`, iOS/simulator Rust static archives `libvoidlink_easytier.a`, C ABI headers, modulemaps, manifest, `EasyTier-LICENSE.txt`, `StreamDiagnostics.inc`, `embed-core-payload.sh`, and EasyTier Swift modules).
  - Cleaned EasyTier references, `Embed ET Payload` Build Phase, EasyTier-only system library links (`Security.framework`, `SystemConfiguration.framework`, `libresolv.tbd`), and `VOIDLINK_EASYTIER_PROBE=1` from `VoidLink.xcodeproj/project.pbxproj`.
  - Removed EasyTier hooks across host discovery, HTTP/server-info/pairing, streaming, host settings, host cards, logging, and main frame UI while keeping LAN discovery, direct IP/domain, USB wired streaming, Sunshine / Sunshine-Foundation clipboard sync, external system VPNs (Tailscale/Headscale/ZeroTier), and Core Data backward compatibility (`virtualIP` schema attribute) intact.
  - Removed EasyTier-only camera permission (`NSCameraUsageDescription`) from `VoidLink/Limelight-Info.plist` and `InfoPlist.strings` (deleting `zh-Hans`/`zh-Hant`/`zh-HK` `InfoPlist.strings`), and removed 68 EasyTier-only localization keys from `VoidLink/Localization/Localizable.xcstrings`.
  - Updated `.github/workflows/build.yml` to fail builds if any EasyTier files or `otool -L` EasyTier dependencies appear in `VoidLink.app` or the packaged IPA.

---

## Commit Chronology (Fork Base → `dev`)

| Date | Commit | Tag / Scope | Summary |
| --- | --- | --- | --- |
| `2026-12-13` | `201ecd73` | *(Upstream base)* | `Merge pull request #259 from JBsitekr/korean-localization` |
| `2026-12-14` | `3d9bfe9f` | `v3.5.23-cus.rc1` | `feat: add optional automatic interactive guides setting and immediate guide termination` |
| `2026-12-14` | `2f2f642d` | `v3.5.23-cus.rc1` | `docs: add fork notice and document changes relative to upstream` |
| `2026-12-14` | `b785572c` | `v3.5.23-cus.rc1` | `ci: build and release unsigned iOS IPA via manual workflow` |
| `2026-12-14` | `c011f2db` | `v3.5.23-cus.rc1` | `chore: remove built-in EasyTier integration and dependencies` |
| `2026-12-14` | `85a52319` | `v3.5.23-cus.rc1` | `ci: support SemVer prerelease suffixes in release version input` |
| `2026-12-14` | `15eba854` | **`v3.5.23-cus.rc1`** | `ci: strip inherited signatures from prebuilt embedded frameworks before IPA packaging` |
| `2026-12-14` | `25eb279b` | `v3.5.23-cus.rc2` | `docs(compliance): add dependency audit, third-party notices, changelog, and CI license bundling` |
| `2026-12-14` | `18c66291` | `v3.5.23-cus.rc2` | `ci: build FFmpeg, SDL2, Opus, and OpenSSL from official sources with cache toggle` |
| `2026-12-14` | `7c433067` | `v3.5.23-cus.rc2` | `feat(layout-editor): add configurable grid snapping and unified alignment guidelines` |
| `2026-12-14` | `d3a069aa` | `v3.5.23-cus.rc2` | `feat(layout-editor): overhaul selection, pinch resize, quick action bar, overlap cycling, and unified undo` |
| `2026-12-14` | `1b8fff50` | `v3.5.23-cus.rc2` | `feat(input): add long-press lock, continuous auto-tap, and multi-source virtual input ownership` |
| `2026-12-14` | `2eaf41d4` | `v3.5.23-cus.rc2` | `feat(input): add unified touch ownership manager and floating joystick mode` |
| `2026-12-14` | `b1a209cb` | `v3.5.23-cus.rc2` | `feat(input): add multi-finger gesture mapping state machine, config UI, and conflict arbitration` |
| `2026-12-14` | `7c76d157` | `v3.5.23-cus.rc2` | `test(input,layout-editor): add localization, Swift/ObjC bridging hardening, and unit test suites` |
| `2026-12-14` | `0a48ee30` | `v3.5.23-cus.rc2` | `docs: update README and CHANGELOG for virtual gamepad, layout editor, and touch input enhancements` |
| `2026-12-15` | `6809c6b6` | `v3.5.23-cus.rc2` | `fix(ci): avoid SIGPIPE under pipefail when checking symbols and IPA entries with grep -q` |
| `2026-12-15` | `dbcdd2bb` | `v3.5.23-cus.rc2` | `fix(build): resolve Swift access control, double-optional unwrap, and ObjC init errors` |
| `2026-12-15` | `88cf2bee` | **`v3.5.23-cus.rc2`** | `fix(build): remove redundant second optional unwrap on flattened optional chaining` |
| `2026-12-15` | `25318cc6` | `Unreleased` | `fix(widgets): backport editor guard, portrait ratio scoping, and folded touch fixes` |
| `2026-12-15` | `f7305235` | `Unreleased` | `fix(layout-editor,profiles): defer embed persistence and preserve selected profile by name` |
| `2026-12-15` | `d9a4621c` | `Unreleased` | `feat(i18n): merge Japanese localization and widget label polish without EasyTier strings` |
| `2026-12-15` | `df3c61a1` | `Unreleased` | `test(backport): add regression tests for folded policy, aspect ratio, save confirmation, and profile selection` |
| `2026-12-15` | `959fa639` | `Unreleased` | `docs(sync,changelog): adopt selective upstream backport workflow and log 2026-12-15 sync` |
| `2026-12-15` | `656048fb` | `Unreleased` | `feat(build-metadata): add unified AppMetadata generator, CI injection, and verification` |
| `2026-12-15` | `aa7f839c` | `Unreleased` | `feat(about): remove upstream publisher/ICP info and redesign About UI with AppMetadata` |
| `2026-12-15` | `42d9a0ee` | `Unreleased` | `docs: document redesigned About screen, AppMetadata pipeline, and upstream protection rules` |
| `2026-12-15` | `85811e01` | `Unreleased` | `chore(gitignore): ignore Python bytecode cache directories` |
| `2026-12-15` | `61ae78af` | `Unreleased` | `docs(dependencies): update provenance docs, archive historical audit, and add AGENTS.md` |
| `2026-12-15` | `205809dd` | `Unreleased` | `feat(diagnostics): add unified core logger, runtime config, bounded storage, C/ObjC bridge, metrics, and ZIP exporter` |
| `2026-12-15` | `10965fe3` | `Unreleased` | `fix(logging,privacy): remediate streaming hot-path logging, Release crash, and credential/IP leaks` |
| `2026-12-15` | `a93f1147` | `Unreleased` | `feat(logging): add DEBUG/TRACE diagnostic coverage across touch, input, layout, lifecycle, and onboarding` |
| `2026-12-15` | `e67b548d` | `Unreleased` | `feat(diagnostics-ui): add in-app diagnostics settings, live/history log viewer, markers, and in-stream entry` |
| `2026-12-15` | `4d381688` | `Unreleased` | `test(diagnostics,ci): add logging/privacy XCTests and lightweight CI logging policy checker` |
| `2026-12-15` | `2a0c979d` | `Unreleased` | `docs(logging): add DIAGNOSTICS, LOGGING_GUIDELINES, LOGGING_AUDIT, AGENTS.md, and update UPSTREAM_SYNC/CHANGELOG` |
