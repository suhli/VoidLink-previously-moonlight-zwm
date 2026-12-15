# VoidLink Diagnostics & Runtime Logging Implementation

This document describes the current architecture, runtime configuration, end-to-end bounded storage pipeline, real-time hot-path isolation, strict export scoping, privacy protections, in-app UI, and verification procedures of VoidLink's unified logging and runtime diagnostics system on `dev`.

For long-term engineering rules, level semantics, privacy rules, and code review requirements, see [`docs/LOGGING_GUIDELINES.md`](LOGGING_GUIDELINES.md). For the second-review remediation audit trail, see [`docs/audits/LOGGING_FOLLOWUP_AUDIT.md`](audits/LOGGING_FOLLOWUP_AUDIT.md).

---

## 1. Architecture & Module Responsibilities

The diagnostics subsystem lives in `VoidLink/Diagnostics/` as a decoupled, zero-third-party-dependency module (core, storage, metrics, and export layers have no UIKit dependency):

```text
VoidLink/Diagnostics/
├── Core/
│   ├── LogCoreTypes.swift        # CircularBuffer<T>, DiagnosticsLogLevel, LogCategory, LogEvent (schema v1),
│   │                             # DiagnosticSessionRecord, ConnectionAttemptRecord, InstanceBuildMetadataSnapshot,
│   │                             # LogOnceScope, HMAC-SHA256 PrivacyRedactor (CommonCrypto)
│   ├── LogConfiguration.swift    # Immutable LogConfigurationSnapshot, serialized generation-guarded
│   │                             # LogConfigurationStore & timer lifecycle
│   └── AppLogger.swift           # Unified logger: fast floor rejection, @autoclosure lazy evaluation,
│                                 # O(1) CircularBuffer, context-aware dedup + timed flush, isolated bounded
│                                 # rate-limit cache, non-consuming scoped logOnce, RT numeric ring path
├── Storage/
│   └── LogStorageManager.swift   # End-to-end bounded single-consumer storage pipeline (event + byte caps),
│                                 # LogStorageWriter injection, priority backpressure, watermark flush barriers,
│                                 # per-run metadata persistence, backup exclusion, crash-tail recovery
├── Bridge/
│   ├── NativeLogBridge.h         # Pure C ABI (fast floor gate, pre-format rate limiter, RT numeric POD path,
│   │                             # Moonlight C bridge, future Rust FFI entry point)
│   ├── NativeLogBridge.mm        # Lock-free atomic fast-path min-level gate, fixed-slot native rate limiter,
│   │                             # trylock 128-slot RT POD ring, pre-format Moonlight C classifier
│   └── DiagnosticsObjCBridge.swift # @objc VLDiagnosticsBridge facade for ObjC callers & lifecycle hooks
├── Metrics/
│   └── DiagnosticsMetrics.swift  # O(1) CircularBuffer time-series metrics (network, video, audio, input,
│                                 # thermal, memory) tagged with appInstanceId/attemptId/sessionId/diagId -> CSV
├── Export/
│   └── DiagnosticsExporter.swift # Strictly scoped exporter + StreamingFileZipWriter (64 KB chunk streaming PKZIP)
└── UI/
    ├── DiagnosticsSettingsView.swift   # Runtime toggles, hierarchical overrides, pipeline stats, scoped export + pre-context
    ├── DiagnosticsLogViewerView.swift  # Visible-only incremental viewer (events(afterId:)), pause scroll, history & markers
    └── DiagnosticsViewController.swift # UIKit host (full Settings mode + compact in-stream Toolbox quick mode)
```

---

## 2. End-to-End Bounded Data Flow

```text
Swift (AppLogger.shared)     ──► fast floor check ──► snapshot check ──► pre-eval rate limit ──► @autoclosure eval
ObjC / C (VLLog / VLLogRL)   ──► atomic floor + fixed-slot rate limit (BEFORE format!) ──► NativeLogBridge.mm
RT Audio/Video/Net Callbacks ──► emitRealtimeNumericEvent / vl_log_emit_rt_numeric (trylock POD ring, 0 heap/I/O)
Moonlight Common C           ──► ClLogMessage ──► vl_log_moonlight_c_vprintf (pre-classify before vsnprintf)
                                                                                 │
                                                                                 ▼
                                                            HMAC-SHA256 PrivacyRedactor (redact BEFORE truncate)
                                                                                 │
                                                                                 ▼
                                                     Context-Aware Duplicate Aggregator (+ 1.6s timed summary flush)
                                                                                 │
                                        ┌────────────────────────────────────────┴────────────────────────────────────────┐
                                        ▼                                                                                 ▼
                      O(1) CircularBuffer (2000 events)                                          End-to-End Bounded Single-Consumer Queue
                                        │                                                        (cap: 1024 events / 2 MB; <= 1 ioQueue task;
                                        ▼                                                         priority drop: TRACE -> DEBUG -> INFO -> WARN/ERROR)
                      Throttled UI Notification (~4 Hz)                                                                   │
                      (visible-only incremental events(afterId:))                                                         ▼
                                                                                                 Single Consumer Drain (batch 128) -> JSONL Rotation
```

---

## 3. Runtime Configuration & Timer Concurrency

- **Normal Release Defaults**:
  - `INFO`, `WARN`, and `ERROR` are enabled in all Release builds (`Logger.h` never strips `Log(...)` under `#ifdef DEBUG`).
  - `DEBUG`, `TRACE`, performance metrics sampling, and detailed input coordinates are **OFF** by default.
- **Serialized Generation-Guarded Updates (`LogConfigurationStore`)**:
  - Configuration snapshot reads/writes, `expirationTimer` creation/replacement/cancellation, and monotonic `generation` increments execute atomically under `os_unfair_lock`.
  - Timer callbacks verify their captured `generation == activeTimerGeneration` before mutating state so stale timers can never disable a newly started diagnostic session.
  - Notifications and callbacks (`onMinimumLevelChanged`, `onConfigurationChanged`, `onAutoExpired`) are dispatched **outside** the lock on a dedicated serial `notifyQueue`, preventing deadlocks and out-of-order delivery.
  - Auto-expiration invokes `AppLogger.stopDiagnosticSession(reason: "auto_expired")` and records an `auto_expired` diagnostic marker rather than merely toggling the log level.
- **Precedence**:
  1. When `detailedDiagnosticsEnabled == false`, any effective minimum level below `INFO` is clamped to `INFO`.
  2. Otherwise: exact child category override (e.g. `input.joystick`) > parent chain override (e.g. `input`) > `globalLevel`.

---

## 4. Lifecycle Correlation & Session Model

VoidLink explicitly separates and correlates four lifecycle scopes:

1. **App Instance (`appInstanceId`)**: Per-process ID with persisted per-run build metadata (`runs/run-<id>.json`).
2. **Connection Attempt (`connectionAttemptId`)**: Created via `beginConnectionAttempt(...)` when initiating launch/resume — covers host/address selection, HTTP launch/resume, RTSP handshake, and negotiation. Preserved even when connection fails before streaming starts.
3. **Stream Session (`sessionId`)**: Created via `beginStreamSession(..., attemptId:)` once streaming begins and linked to its parent `connectionAttemptId`. On termination, `endStreamSession(_:reason:)` logs `stream.session.ended` **before** clearing `activeStreamSessionId`, ignores stale callbacks whose `sessionId` does not match the active session, and issues a non-blocking `requestFlush()`.
4. **Diagnostic Session (`diagnosticSessionId`)**: Created via `startDiagnosticSession(...)`, persisted in `DiagnosticSessionRecord` (start/end UTC timestamps, start/end event IDs, linked attempts/sessions, initial/final config, config change timeline, end reason, and build metadata snapshot). Retained in history after `stopDiagnosticSession(reason:)` so completed sessions remain accurately exportable.

---

## 5. Flush Semantics & Non-Blocking Guarantees

| API | Semantics | Allowed Call Sites |
| :--- | :--- | :--- |
| `requestFlush()` | Non-blocking nudge to wake the single storage consumer and flush pending duplicate summaries asynchronously. | Stream teardown (`endStreamSession`), UI actions, app termination. |
| `flushAsync(completion:)` | Registers a watermark barrier (`lastEnqueuedEventId`) and invokes `completion` once the consumer drains past it. | App background transition (wrapped in `UIApplication.beginBackgroundTaskWithName:`), async UI workflows. |
| `flushForExport(timeout:)` | Bounded watermark wait on the background export worker queue (`exportQueue`) without pausing logging or streaming. | `DiagnosticsExporter` background export thread only. |
| `flushSync()` | Bounded synchronous wait for deterministic verification. | Unit tests and explicit non-UI/non-RT background contexts only. |

**Prohibited**: Never call `flushSync()`, `ioQueue.sync`, or synchronous disk/console I/O from audio callbacks, video decode/render callbacks, network callbacks, input hot paths, or stream teardown.

---

## 6. Buffering, Backpressure, Rate Limiting, Dedup & LogOnce

- **In-Memory Viewer Buffer**: Fixed-capacity O(1) `CircularBuffer<LogEvent>` (default `2,000` events). Overwriting oldest events requires zero `Array.removeFirst()` element shifts. The Live Log Viewer fetches incremental deltas via `events(afterId:)` only while visible.
- **End-to-End Bounded Disk Pipeline (`LogPipelineCapacityConfig.default`)**:
  - Pending write queue hard limits: **`1,024` events** and **`2 MB`** estimated in-memory bytes.
  - Single-consumer drain (`isConsumerScheduled` guarantees at most **1** scheduled work item on `ioQueue`; drains in batches of up to `128` events).
  - Under saturation, producers **never block**; eviction drops `TRACE` first, then `DEBUG`, then `INFO`, and only drops oldest `WARN`/`ERROR` as a last resort.
  - Tracks current/peak queue events & bytes, per-level dropped counts, written counts/bytes, write error counts, and backlog depth — surfaced in `DiagnosticsSettingsView` and `manifest.json`.
- **Pre-Evaluation Rate Limiting**:
  - Swift checks rate limit **before** evaluating `@autoclosure` message/fields expressions.
  - Objective-C/C (`VLLogRateLimited`, `FQLog`) checks `vl_log_should_emit_rate_limited(...)` (fixed-slot zero-heap table) **before** formatting `NSString` arguments or calling `FQLogPrefix()`.
  - Rate-limit keys include category, event, active scope, and custom key so distinct modules/sessions never suppress one another; the Swift table is bounded (`512` entries) with expiry + oldest-entry eviction rather than clearing all entries at once.
- **Context-Aware Duplicate Aggregation**:
  - Signatures include `(level, category, event, message, fields, appInstanceId, connectionAttemptId, sessionId, diagnosticSessionId, operationId)` so distinct touches/operations/sessions are never merged.
  - Summary events record `repeatCount` (total occurrences), `suppressedDuplicateCount` (`total - 1`), `firstTimestamp`, `lastTimestamp`, and `originalEventId`.
  - A `1.6s` `DispatchSourceTimer` plus lifecycle boundaries (`stopDiagnosticSession`, `endStreamSession`, `flushAsync`) commit summaries reliably without waiting for another unrelated log event.
- **Non-Consuming Scoped `logOnce`**:
  - Both Swift `logOnce(_:scope:...)` and Objective-C `VLLogOnce` / `LogOnce` verify level/category enablement **before** consuming the once token, so enabling `DEBUG`/`TRACE` later still captures the event.
  - Supports `.appInstance`, `.connectionAttempt`, `.streamSession`, and `.operation(String)` scopes with automatic pruning on session/attempt teardown.

---

## 7. Real-Time Paths & Moonlight Common C Bridge

- **Strict Real-Time Numeric Path**: `AppLogger.emitRealtimeNumericEvent(...)` (Swift) and `vl_log_emit_rt_numeric(...)` (C/ObjC) perform a fast floor check and `os_unfair_lock_trylock` enqueue into a fixed-size ring (`256` Swift / `128` C POD slots) with zero heap allocation, zero formatting, zero regex, and zero blocking. Contention drops cleanly; formatting runs off-thread.
- **Moonlight Common C (`vl_log_moonlight_c_vprintf`)**:
  - Performs pre-format severity classification (`vl_preclassify_moonlight_format`) on the constant format string **before** calling `vsnprintf`.
  - Rejects disabled levels before formatting and applies a `0.25s` rate limit to repetitive protocol `DEBUG` chatter.
  - *Known limitation*: `voidlink-c`'s `ClLogMessage(const char *format, ...)` callback does not supply an explicit numeric severity parameter; unknown format strings still format safely into a stack buffer before conservative post-classification so genuine protocol errors are never silently dropped.

---

## 8. Storage Retention & Privacy Protection

- **Directory & Platform Protection**: `Library/Application Support/VoidLinkDiagnostics/` (`logs/`, `runs/`, `metrics/`, `exports/`) with `isExcludedFromBackup = true` and `FileProtectionType.completeUntilFirstUserAuthentication`.
- **Retention & Workspace Caps**:
  - Logs + run metadata + metrics total cap: **24 MB** (`maxSingleFileBytes = 2 MB`, `maxFileCount = 10`, `maxFileAgeDays = 7`, `maxRunMetadataFiles = 20`).
  - Dedicated export workspace (`exports/`) bounded separately at **16 MB** (`maxExportTempBytes`), with stale temporary files swept automatically so crashed exports cannot grow disk usage unboundedly.
- **Privacy & Security (`PrivacyRedactor`)**:
  - Uses **HMAC-SHA256** (`CommonCrypto`) with an unexported 256-bit ephemeral per-run secret key (`SecRandomCopyBytes`) for host/IP/MAC anonymization (`prefix#<12-hex>`) — preventing offline brute-force reversal of small LAN address spaces while remaining deterministic within a run.
  - Redacts IPv4, IPv6 (standard, compressed `::`, and `[ipv6]:port`), MAC addresses, URL userinfo/host/sensitive query params, HTTP `Authorization` / `Bearer` / `Cookie`, XML secret tags (`<rikey>`, `<plaincert>`, etc.), JSON secret fields, PEM blocks, and local filesystem user paths (`/Users/...`, `/var/mobile/Containers/...`, `C:\Users\...`).
  - **Redact-before-truncate**: Redaction runs across the bounded scan window (`8192` chars) **before** truncating messages to `1024` chars, ensuring secrets near or past the truncation boundary cannot leak in partial form.
  - Applied uniformly to messages, structured fields, `operationId`, diagnostic markers, and state snapshots at creation time, with defensive re-verification on export.

---

## 9. Strictly Scoped Diagnostic Export (Schema Version 1)

`DiagnosticsExporter` exports a local PKZIP archive (`VoidLink-Diagnostics-<scope>-<timestamp>.zip`) via `StreamingFileZipWriter` (zero third-party deps, streams 64 KB chunks from temporary files directly into the `.zip` archive so large logs are not duplicated in RAM):

- **Supported Scopes**: `.diagnosticSession(id:includePreContextSeconds:)`, `.currentDiagnosticSession(includePreContextSeconds:)`, `.streamSession(id)`, `.connectionAttempt(id)`, `.specificFile(url)`, `.timeRange(since:until:)`, `.allRetainedLogs`.
- **Unified Filtering**: Logs (`events.jsonl`, `readable.log`), `markers.json`, `metrics/*.csv`, `metrics-summary.json`, `session-info.json`, `diagnostics-config.json`, and `build-info.json` all follow the exact same scope.
- **No Silent Fallback**: If a scope matches zero events, the exporter emits 0 events and records `emptyReason` in `manifest.json` — it **never** falls back to `recentEvents()` or another session.
- **Opt-In Pre-Context**: Diagnostic session exports allow optionally attaching prior `INFO`/`WARN`/`ERROR` logs (e.g., 60s window), explicitly tagged `[PRE-CONTEXT]` in `readable.log` and counted in `manifest.json` (`preContextEventCount`).
- **Historical Build Metadata Accuracy**: Exports resolve saved per-run metadata (`runs/run-<appInstanceId>.json`). If historical metadata is missing, `build-info.json` and `manifest.json` report `"Unknown"` (`buildMetadataSource = "unknown_historical_missing"`) rather than attributing the current app's Git SHA or release version.

---

## 10. Verification & Performance Benchmarking

### Automated Checks
- **Python tests & logging policy** (executable on Linux / macOS / Windows with Python 3; enforced in `.github/workflows/test.yml` and `.github/workflows/build.yml`):
  ```bash
  python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v
  python3 BuildScripts/check-logging-policy.py
  ```
- **Swift XCTest & micro-benchmarks** (formal `VoidLinkTests` target in `VoidLink.xcodeproj` and `VoidLink.xcscheme`, automated on `macos-26` iOS Simulator `arm64` via `.github/workflows/test.yml`):
  - [`VoidLinkTests/DiagnosticsLoggingTests.swift`](../VoidLinkTests/DiagnosticsLoggingTests.swift)
  - [`VoidLinkTests/DiagnosticsBenchmarkTests.swift`](../VoidLinkTests/DiagnosticsBenchmarkTests.swift)

### Performance Claims Policy & Device Benchmark Protocol
- This document intentionally contains **no unmeasured latency figures** (such as guessed nanosecond estimates). Any published performance numbers MUST cite the exact commit SHA, device/simulator model, Xcode/iOS SDK version, build configuration (`Release` vs `Debug`), and measured data from `DiagnosticsBenchmarkTests` or physical-device Instruments runs.
- Physical iOS streaming benchmark matrix (same device, host, network, 1080p/60 or 120 FPS, 5-minute runs):
  1. Release (Diagnostics OFF — default `INFO`/`WARN`/`ERROR`, metrics OFF)
  2. Release (Single-Module `DEBUG` — e.g. `input` or `media.video`)
  3. Release (Single-Module `TRACE` — e.g. `input.joystick` or `layout.snap` with default 250ms rate limit)
  4. Release (Multi-Module `DEBUG` + 1.0s metrics sampling)
  5. Export & slow-storage stress test during active streaming.

---

## 11. Current Limitations

- Logs still sitting in memory at the exact instant of an abrupt OS kill (`SIGKILL` / Jetsam) cannot be guaranteed flushed to disk.
- `DEBUG` / `TRACE` events that were disabled before diagnostics were turned on cannot be recovered retroactively (only prior `INFO`/`WARN`/`ERROR` events are retained).
- `voidlink-c`'s `ClLogMessage` callback provides format strings without an explicit numeric severity level; unknown format strings still require stack-buffer formatting before conservative severity classification.
- On tvOS, `UIActivityViewController` is unavailable; exported archives are saved locally and reported by filename.
- Real-device Release streaming benchmarks and macOS iOS Simulator XCTest runs require macOS/Xcode/iOS hardware and must be verified on CI or local macOS (not verified from Windows hosts).
