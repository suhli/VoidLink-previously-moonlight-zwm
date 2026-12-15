# VoidLink Logging & Hot-Path Performance Audit Report

- **Audit Date**: 2026-12-15
- **Baseline Commit**: `85811e01eef720a37a577ca5566eaa0d58bae538` (`dev`)
- **Scope**: All first-party Swift, Objective-C, Objective-C++, and C/C++ source files under `VoidLink/` (excluding `VoidLink/ThirdParty/` and Git submodules).
- **Note**: This report records the point-in-time audit and remediation performed during the unified logging refactor. For ongoing engineering rules, see [`docs/LOGGING_GUIDELINES.md`](../LOGGING_GUIDELINES.md).

---

## 1. Executive Summary of Findings

Static inventory of `VoidLink/` (excluding `ThirdParty/`) prior to refactoring:

| Mechanism | Active Call Sites | Commented-Out Sites | Key Systemic Issue |
| :--- | :---: | :---: | :--- |
| `Log(...)` | 304 | 8 | Completely compiled out in Release builds (`#ifdef DEBUG` in `Logger.h`) |
| `NSLog(...)` | 176 | 105 | Unconditional synchronous console I/O in Release; leaked URLs/IPs/audio errors |
| `print(...)` | 39 | 28 | Unstructured stdout output; zero level/category/retention control |
| `LogOnce(...)` | 13 | 3 | Compiled out in Release builds |
| `FQLog(...)` | 12 | 6 | Hard-disabled (`if (0)`) in `Logger.h`; formatted prefix on every frame if enabled |
| `LogTag(...)` | 3 | 0 | Compiled out in Release; synchronous `NSLogv` only |
| `printf` / `vfprintf(stderr)` | 2 | 1 | `Connection.m` `ClLogMessage` wrote Moonlight Common C logs synchronously to `stderr` |

### Critical Defects Remediated Immediately

1. **Release Crash Bug (`VoidLink/Metal/MetalVideoRenderer.m:759`)**:
   - `Log(LOG_E, @"Unknown pixel format: %@", CVPixelBufferGetPixelFormatType(imageBuffer));` passed a `uint32_t` (`OSType`) to `%@`. Previously masked only because Release builds stripped `Log(...)`; would have caused `EXC_BAD_ACCESS` once Release logging was enabled.
   - **Fix**: Changed format specifier to `0x%X` with `VLLogRateLimited(..., 2.0s)`.
2. **Per-Frame `LOG_I` Spam (`VoidLink/Metal/MetalVideoRenderer.m:732`)**:
   - `Log(LOG_I, @"DEBUG: Created BGRA texture: ...")` executed on every packed BGRA frame, alongside unused `CVMetalTextureGetTexture` call.
   - **Fix**: Downgraded to `VLLogRateLimited(LOG_T, "media.video.renderer", ..., 1.0s)` and removed unused local. Also rate-limited `nextDrawable` nil, null `imageBuffer`, missing IOSurface, and texture creation errors; downgraded pipeline format log (L674) to `LOG_D`.
3. **Plaintext Pairing PIN & Salt Leak (`VoidLink/Network/PairManager.m:104`)**:
   - `Log(LOG_I, @"PIN: %@, salt %@", PIN, salt);` logged credentials in plaintext at `INFO`.
   - **Fix**: Replaced with redacted `pairing.pin_prepared` log recording only byte length.
4. **Raw URL (`rikey`/`uniqueid`) & XML Body Leaks (`VoidLink/Network/HttpManager.m:156, 167, 291, 349, 360`)**:
   - Logged full launch URLs (containing `rikey`, `rikeyid`, `uniqueid`) and raw XML response bodies.
   - **Fix**: Routed through `[VLDiagnosticsBridge sanitizeURL:]` and logged HTTP status code + payload byte count only.
5. **Raw Host IP & MAC Leaks (`VoidLink/Network/WakeOnLanManager.m:54-85, 167`)**:
   - Unconditional `NSLog` of local/external/IPv6/broadcast IPs and `Log(LOG_D, @"MAC: ...")`.
   - **Fix**: Migrated to `VLLog(LOG_D, "host.wol", ...)` using session-salted `anonymizeHost:` / `anonymizeMAC:`.
6. **Real-Time Audio / Network Hot-Path Risks**:
   - `Connection.m` `ClLogMessage`: replaced synchronous `vfprintf(stderr, ...)` with non-blocking `vl_log_moonlight_c_vprintf`; rate-limited `video.network_drop` (1.0s) and `audio.sdl.queue_failed` (2.0s); migrated 5 audio `NSLog` calls to `VLLog(..., "media.audio.playback", ...)`.
   - `MicHandler.swift`: replaced unbounded real-time tap `NSLog` on PCM conversion error (L1073) with 2.0s rate-limited `AppLogger.shared.error`, and migrated Opus encode failure (L802) and first-buffer log (L1080).
   - `ControllerSupport.m`: converted commented-out per-rumble `[G8Rumble]` `NSLog` into fast-path gated `VLLogRateLimited(LOG_T, "input.haptics", ..., 0.5s)`.

---

## 2. Per-Module Coverage & Remediation Matrix

| Module / Category | Prior State | Issues Found | Migrated / Cleaned | New Key Logs Added | DEBUG / TRACE Capability | Hot-Path Risk & Mitigation | Verification Status | Remaining Gaps |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Logger & Bridge** (`Utility/Logger.*`, `Diagnostics/*`) | `#ifdef DEBUG` stripped all `Log(...)`; no storage or runtime UI | Zero Release diagnostics; synchronous `NSLog` only | Replaced `Logger.h/.m` internals; preserved macro compatibility | Full `AppLogger`, `NativeLogBridge`, `LogStorageManager`, `DiagnosticsExporter` | Full runtime global + hierarchical per-module `TRACE`..`ERROR` | Atomic `g_vl_fast_min_level` (~1 ns check) + `@autoclosure` lazy eval; bounded async queues | Static + policy checker + Python tests passed; XCTest pending macOS | None |
| **App Lifecycle & Settings** (`AppDelegate.m`, `SettingsSwiftUI.swift`, `Onboarding.swift`) | Minimal lifecycle logs; no flush hooks; no settings/onboarding logs | Missing launch/background/save/onboarding trails | Added lifecycle & flush hooks | `app.launched`, `app.did_enter_background`, `settings.persist.started`, `onboarding.host_card.*` | `INFO` lifecycle + `DEBUG` settings parameters | Low frequency; flush runs only on background/terminate | Static + policy checker | Fine-grained per-control UI tap logs in `MainFrameViewController.m` remain incremental |
| **Stream Session & Stats** (`StreamFrameViewController.m`, `StreamManager.m`, `Connection.m`) | `Log` stripped in Release; `stderr` in `ClLogMessage`; audio `NSLog`s | Protocol thread blocked by `stderr`; missing session IDs | Migrated `ClLogMessage`, 5 audio `NSLog`s, `StreamFrameViewController` lifecycle | `beginStreamSession`/`endStreamSession`, `stream.session.launching/resuming`, `widget_tool.presentation_*`, CSV metrics hook | Session-correlated `INFO`/`DEBUG` + optional CSV metrics | Rate-limited `video.network_drop` (1s), `audio.sdl.queue_failed` (2s); metrics reuse existing OSD stats | Static + policy checker; device perf benchmark pending | `StreamManager.m` low-level error branches still use legacy `Log` (auto-routed to `stream.session`) |
| **Video Decode & Metal Render** (`MetalVideoRenderer.m`, `VideoDecoderRenderer.m`, `FrameQueue.m`) | `FQLog` hard-disabled; Metal had crash bug + per-frame `LOG_I` | `%@` crash on `OSType`; per-frame BGRA `LOG_I`; 2 decoder `NSLog`s | Fixed L759 crash, L732 BGRA spam, L605/635/709/723/773 rate limits, decoder init `NSLog`s | `metal.texture.*`, `metal.pipeline.format_selected`, `video.decoder.init/config`; `FQLog` routed to `media.video.pacing` `TRACE` | `DEBUG` pipeline/decoder setup; rate-limited `TRACE` texture/pacing | Zero per-frame formatting when `TRACE` is OFF; error paths rate-limited 1–2s | Static + policy checker; GPU/device test pending | `FrameInterpolator` / `MetalViewController` legacy `Log` auto-routed via file map |
| **Microphone Audio** (`MicHandler.swift`) | Heavy `NSLog` usage inside audio tap & setup | Unbounded `NSLog` in real-time PCM conversion callback | Migrated Opus encode failure, PCM conversion error, first-buffer log | `mic.opus.encode_failed`, `mic.pcm.convert_failed`, `mic.capture.first_buffer` | `ERROR`/`DEBUG` under `media.audio.microphone` | 2.0s rate limit on real-time PCM failure callback | Static review | Remaining tvOS/iOS setup `NSLog` calls in `MicHandler.swift` (~35 sites) left for incremental migration |
| **Touch, Joystick, Gestures & Activation** (`TouchOwnershipManager`, `FloatingJoystickController`, `GestureMappingController`, `ButtonActivationController`, `OnScreenWidgetView`, `RelativeTouchHandler`, `ControllerSupport`) | Zero logs in new fork input controllers; 3 raw `print` in `OnScreenWidgetView`; `NSLog` in `RelativeTouchHandler` | Impossible to diagnose touch ownership/gesture/lock/stick bugs | Migrated 3 `print`, `RelativeTouchHandler` `NSLog`, `ControllerSupport` rumble | `touch.owner.*`, `joystick.*`, `gesture.*`, `virtual_input.released_all`, `activation.*`, `haptics.rumble.request` | `DEBUG` full state machine & arbitration; opt-in rate-limited `TRACE` coords/axes | Coordinates gated behind explicit `includeDetailedInputCoordinates` + `traceSamplingIntervalSeconds` | Static + policy checker | Legacy `StreamView.m` & `ControllerSupport.m` device connect `NSLog`s remain incremental |
| **Layout Editor & Profiles** (`GridSnapEngine`, `WidgetSelectionController`, `LayoutUndoManager`, `OSCProfilesManager`, `LayoutOnScreenControlsViewController`) | Almost zero diagnostic logs; 1 `NSLog` in `OSCProfilesManager` | Cannot explain snap math, overlap cycling, undo coalescing, or save persistence | Replaced `OSCProfilesManager` `NSLog` | `layout.snap.position_evaluated`, `layout.selection.resolved`, `layout.undo.*`, `layout.profile.*`, `layout.save.embedding_*` | `DEBUG` selection/undo/profile/save; rate-limited `TRACE` snap math | `GridSnapCalculator.snapPosition` rate-limited by `traceSamplingIntervalSeconds` | Static + policy checker | Drag/pinch gesture recognizer entry logs in `LayoutOnScreenControlsViewController` can be expanded further |
| **Host Discovery, Pairing, HTTP & WoL** (`PairManager.m`, `HttpManager.m`, `WakeOnLanManager.m`) | Plaintext PIN/salt/URL/XML/IP/MAC leaks | High-severity privacy leaks in `INFO`/`DEBUG`/`NSLog` | Fixed all identified leaks across all 3 files | `pairing.*`, `http.request.*`, `http.stream.*`, `wol.target.resolved`, `wol.payload.mac` | Redacted `INFO`/`DEBUG` request/pairing/WoL stages | Low frequency; URL/host redaction guarded behind `vl_log_is_enabled` | Static + policy checker + privacy XCTests | `DiscoveryManager.m` / `HostCardView` still use legacy `Log`/`NSLog` (auto-routed where `Log`) |
| **Auxiliary Legacy Files** (`CommandManager.swift`, `HostSettingsSwiftUI.swift`, `DataManager.m`, etc.) | Mix of `print` / `NSLog` / `Log` | Non-unified calls in lower-risk paths | All `Log(...)` calls automatically upgraded via `Logger.h` | Auto-categorized by source file path | `INFO`/`WARN`/`ERROR` active in Release | Low frequency | Not yet in strict allowlist | Tracked for incremental migration as files are touched (enforced by `AGENTS.md`) |

---

## 3. Verification Status & Unexecuted Items

- **Executed & Verified Locally (Windows Environment)**:
  - `python3 BuildScripts/check-logging-policy.py`
  - `python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v`
  - `VoidLink.xcodeproj/project.pbxproj` syntax/balance validation & EasyTier/ICP anti-regression scan
  - `VoidLink/Localization/Localizable.xcstrings` JSON validity check
- **Not Executed on This Host (Requires macOS + Xcode + Physical iOS/tvOS Device)**:
  - `xcodebuild` compilation for `VoidLink` (iOS 14+ arm64) and `VoidLink TV` (tvOS 16+) Release configurations
  - Execution of `VoidLinkTests/DiagnosticsLoggingTests.swift` via `xcodebuild test`
  - Physical device streaming performance benchmark (pre-change vs post-change Release, Instruments Time Profiler / Allocations)
  - Live UI layout verification (Light/Dark mode, Dynamic Type, tvOS focus navigation, `UIActivityViewController` share sheet)
