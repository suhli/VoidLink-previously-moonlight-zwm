# VoidLink Diagnostics & Runtime Logging Implementation

This document describes the architecture, runtime configuration, storage lifecycle, performance metrics collection, in-app diagnostics UI, export format, and verification procedures of VoidLink's unified logging and runtime diagnostics system.

For long-term engineering rules, level semantics, privacy rules, and code review requirements, see [`docs/LOGGING_GUIDELINES.md`](LOGGING_GUIDELINES.md).

---

## 1. Architecture & Module Responsibilities

The diagnostics subsystem lives in `VoidLink/Diagnostics/` as a decoupled infrastructure module (zero third-party runtime dependencies; core/storage/metrics/export layers do not depend on UIKit):

```text
VoidLink/Diagnostics/
├── Core/
│   ├── LogCoreTypes.swift        # DiagnosticsLogLevel, LogCategory, LogEvent (schema v1), DiagnosticMarker, PrivacyRedactor
│   ├── LogConfiguration.swift    # Immutable LogConfigurationSnapshot, LogConfigurationStore, temporary auto-expiry timer
│   └── AppLogger.swift           # Unified logger: @autoclosure lazy evaluation, rate limiter, dedup aggregator, bounded queues
├── Storage/
│   └── LogStorageManager.swift   # Bounded async JSONL writer, rotation, backup exclusion, crash-tail recovery, cleanup
├── Bridge/
│   ├── NativeLogBridge.h         # Pure C ABI + ObjC format helpers (C/C++/ObjC & future Rust FFI entry point)
│   ├── NativeLogBridge.mm        # Lock-free atomic fast-path min-level gate, Moonlight Common C vprintf bridge
│   └── DiagnosticsObjCBridge.swift # @objc VLDiagnosticsBridge facade for ObjC callers & metrics samples
├── Metrics/
│   └── DiagnosticsMetrics.swift  # Separated bounded time-series metrics (network, video, audio, input, thermal, memory) -> CSV
├── Export/
│   └── DiagnosticsExporter.swift # Zero-dep PKZIP writer + async diagnostic bundle exporter (reuses AppMetadataLoader)
└── UI/
    ├── DiagnosticsSettingsView.swift   # Runtime toggles, hierarchical module overrides, advanced sampling, export confirmation
    ├── DiagnosticsLogViewerView.swift  # Throttled live viewer, pause scroll, background filtering, detail modal, history & markers
    └── DiagnosticsViewController.swift # UIKit host (full Settings mode + compact in-stream Toolbox quick mode)
```

---

## 2. Data Flow

```text
Swift (AppLogger.shared) ──► @autoclosure gate (snapshot check)
ObjC / C (VLLog / Log)   ──► atomic fast-path gate (vl_log_is_enabled) ──► NativeLogBridge.mm ──► VLDiagnosticsBridge
Moonlight Common C       ──► ClLogMessage ──► vl_log_moonlight_c_vprintf ──┘
                                                                             │
                                                                             ▼
                                                     PrivacyRedactor (creation-time redaction)
                                                                             │
                                                                             ▼
                                             Rate Limiter & Consecutive Duplicate Aggregator
                                                                             │
                                       ┌─────────────────────────────────────┴─────────────────────────────────────┐
                                       ▼                                                                           ▼
                       Bounded Ring Buffer (2000 events)                                          Bounded Disk Queue (1024 events)
                                       │                                                           (drops low-priority before WARN/ERROR)
                                       ▼                                                                           │
                       Throttled UI Notification (~4 Hz)                                                           ▼
                       (Live Log Viewer / Settings Stats)                                     Async Serial Writer -> JSONL Rotation
```

---

## 3. Runtime Configuration Mechanism

- **Normal Release Defaults**:
  - `INFO`, `WARN`, and `ERROR` are enabled in all Release builds (`Logger.h` no longer strips `Log(...)` under `#ifdef DEBUG`).
  - `DEBUG`, `TRACE`, performance metrics sampling, and detailed input coordinates are **OFF** by default.
- **No Restart Required**: All changes in `LogConfigurationStore` atomically replace an immutable `LogConfigurationSnapshot` protected by `os_unfair_lock` and immediately sync `vl_log_set_fast_min_level(...)` for C/ObjC fast-path rejection.
- **Non-Persistent Detailed Mode**: Detailed `DEBUG` / `TRACE` configuration is held in memory only and automatically reverts to normal mode on app restart so users cannot accidentally leave high-verbosity diagnostics enabled permanently.
- **Temporary Auto-Disable**: `enableTemporaryDiagnostics(durationSeconds:level:)` schedules a `DispatchSourceTimer` that automatically resets to normal mode upon expiration.
- **Precedence**:
  1. If `detailedDiagnosticsEnabled == false`, any effective minimum level below `INFO` is clamped to `INFO`.
  2. Otherwise: exact child category override (e.g. `input.joystick`) > parent chain override (e.g. `input`) > `globalMinimumLevel`.

---

## 4. Language Integration & API Examples

### Swift

```swift
// Lazy @autoclosure: neither message nor fields are evaluated when disabled.
AppLogger.shared.debug(
    .inputOwnership,
    event: "touch.owner.assigned",
    "Touch ownership assigned",
    fields: [
        "touch_id": .int(Int64(touchId)),
        "owner": .string("leftFloatingJoystick"),
    ],
    operationId: "touch-\(touchId)"
)

// Rate-limited TRACE on high-frequency paths:
AppLogger.shared.trace(
    .layoutSnap,
    event: "layout.snap.position_evaluated",
    "Evaluated snap position",
    fields: ["snapped_x": .double(x), "snapped_y": .double(y)],
    rateLimitKey: "layout.snap.position",
    minInterval: AppLogger.shared.configurationStore.snapshot.traceSamplingIntervalSeconds
)
```

### Objective-C

```objc
// Fast-path checked before formatting NSString arguments:
VLLog(LOG_D, "ui.presentation", @"widget_tool.presentation_accepted",
      @"Accepted widget tool presentation");

// Rate-limited on hot paths (max 1 event per 1.0s per key):
VLLogRateLimited(LOG_W, "media.video.renderer", @"metal.drawable.unavailable",
                 @"metal.next_drawable_nil", 1.0, @"Failed to get nextDrawable");

// Legacy Log(...) / LogTag(...) / LogOnce(...) remain source-compatible and
// auto-map source file paths to standard categories via vl_category_for_source_file(__FILE__).
```

### C / C++ & Moonlight Common C

- `NativeLogBridge.h` exposes a pure C ABI (`vl_log_is_enabled`, `vl_log_emit_c`, `vl_log_emit_c_rate_limited`, `vl_log_moonlight_c_vprintf`).
- `Connection.m`'s `ClLogMessage` routes Moonlight Common C messages through `vl_log_moonlight_c_vprintf`, using stack buffers and conservative severity mapping instead of synchronous `vfprintf(stderr, ...)`.

### Future Rust Core Integration

Future Rust core modules can link directly against the pure-C symbols declared in `VoidLink/Diagnostics/Bridge/NativeLogBridge.h`:
- Query `vl_log_is_enabled(level, category_utf8)` before formatting in Rust.
- Submit structured events with `vl_log_emit_c(level, category, event, message, json_fields, operation_id, file, line)` or `vl_log_emit_c_rate_limited(...)`.
- Level integers (`0=TRACE, 1=DEBUG, 2=INFO, 3=WARN, 4=ERROR`), category strings, and JSONL schema v1 are platform-independent.

---

## 5. Log Storage & Lifecycle

- **Location**: `Library/Application Support/VoidLinkDiagnostics/` with `NSURLIsExcludedFromBackupKey = true` (excluded from iCloud backups).
- **Retention Defaults (`LogRetentionPolicy.default`)**:
  - Max single file: **2 MB**
  - Max log files: **10 files**
  - Max total storage cap (logs + temporary export archives): **24 MB**
  - Max retention age: **7 days**
- **Flush & Crash Handling**:
  - Flushed on app background (`applicationDidEnterBackground:`), termination (`applicationWillTerminate:`), and stream disconnect (`connectionTerminated:`).
  - Partial/truncated final JSONL lines after an abrupt crash are skipped gracefully on read without discarding valid preceding events.
  - Internal disk write errors increment self-diagnostic counters and never recurse into `AppLogger`.

---

## 6. Buffering, Rate Limiting, Sampling & Deduplication

- **Ring Buffer**: 2,000 most recent events in memory for instant Live Log Viewer inspection.
- **Disk Batch Queue**: Bounded at 1,024 events. Under overload, low-priority (`TRACE`/`DEBUG`/`INFO`) events are dropped before `WARN`/`ERROR`, and drop counters (`droppedLowPriority`, `droppedHighPriority`) are surfaced in the UI and export `manifest.json`.
- **Rate Limiting**: Per-key monotonic interval check drops excessive repeats while tracking suppressed counts.
- **Consecutive Duplicate Aggregation**: Identical consecutive `(level, category, event, message)` bursts within a 1.5s window are collapsed into a single summary event preserving first/last timestamps and repeat count.

---

## 7. Performance Metrics Collection

- Separated from event logs in `DiagnosticsMetricsCollector` (`VoidLink/Diagnostics/Metrics/DiagnosticsMetrics.swift`).
- Disabled by default (`metricsCollectionEnabled == false`).
- When enabled during streaming, `StreamManager.getStatsOverlayText:` forwards its already-computed stats snapshot (`receivedFps`, `renderedFps`, `interpolatedFps`, `avgBitrateMbps`, `peakBitrateMbps`, `rttMs`, `rttVarianceMs`, `networkDropRatio`, `pacingDropRatio`, `decodeAvgMs`, `frameQueueAvg`) without duplicating counters, augmented with `ProcessInfo.thermalState` and `task_vm_info` memory footprint MB.
- Exported as CSV files (`metrics/network.csv`, `metrics/video.csv`, `metrics/audio.csv`, `metrics/input.csv`); files with no samples are omitted and documented in `manifest.json`.

---

## 8. In-App Diagnostics UI, Sessions & Markers

- **Settings Entry**: Settings -> **Others** -> **Logs & Diagnostics** (`DiagnosticsViewController(inStreamMode: false)`).
- **In-Stream Entry**: Toolbox -> **Logs & Diagnostics** (`DiagnosticsViewController(inStreamMode: true)`). Resets active touch/virtual inputs safely before presenting without tearing down or recreating the stream.
- **Diagnostic Sessions**: Starting a recording captures a redacted state snapshot (app version, build commit, active stream flag, non-sensitive settings, diagnostics config) and tags the timeline.
- **Markers**: Preset markers (`Start Reproduction`, `Touch Anomaly`, `Stutter / Frame Drop`, `Stuck Key`, `UI Anomaly`, `End Reproduction`) or custom notes with timestamps and active stream session ID.
- **Live Viewer**: Pauses UI auto-scroll independently of background recording; filters by level, module group, stream session, and background-queue keyword search.

---

## 9. Diagnostic Export Format (Schema Version 1)

Exports produce a local PKZIP archive (`VoidLink-Diagnostics-<timestamp>.zip`) generated asynchronously with zero external dependencies (`MinimalZipWriter`), reusing `AppMetadataLoader` for build provenance:

```text
diagnostics/
├── manifest.json            # schema_version=1, scope, event/drop/marker counts, omitted files, limitations
├── build-info.json          # AppMetadataLoader release version, commit SHA, branch, Xcode/SDK, native deps
├── device-info.json         # Device model, OS version, thermal state, memory footprint
├── session-info.json        # App instance ID, active stream/diagnostic session IDs
├── settings-redacted.json   # Allowlisted non-sensitive settings snapshot
├── diagnostics-config.json  # Effective runtime levels, overrides, sampling & rate-limit settings
├── markers.json             # Diagnostic markers recorded during the run
├── metrics-summary.json     # Summary of collected time-series samples (when enabled)
├── logs/
│   ├── events.jsonl         # Structured JSON Lines (schema_version=1)
│   └── readable.log         # Human-readable plain text log
└── metrics/                 # Included only when metrics samples exist
    ├── network.csv
    ├── video.csv
    ├── audio.csv
    └── input.csv
```

---

## 10. Verification & Reproducible Performance Testing Guide

### Automated Checks (Executable Everywhere)
- Policy & regression checker: `python3 BuildScripts/check-logging-policy.py`
- Build script & policy unit tests: `python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v`
- Swift unit tests (`VoidLinkTests/DiagnosticsLoggingTests.swift`, run on macOS/Xcode): covers filtering, hierarchy precedence, lazy `@autoclosure`, concurrency, rotation/corruption recovery, ZIP archive integrity, and privacy redaction.

### Reproducible iOS Device Performance Benchmark Protocol
To validate Release streaming overhead on physical iOS hardware (same device, host, network, game scene, 1080p/60 or 120 FPS, 5-minute runs each):
1. **Baseline**: Pre-change Release IPA.
2. **Release (Diagnostics OFF)**: Post-change Release IPA with default settings (`INFO`/`WARN`/`ERROR` only, metrics OFF).
3. **Release (Single-Module DEBUG)**: Enable `DEBUG` for `input` or `media.video` only.
4. **Release (Single-Module TRACE)**: Enable `TRACE` for `input.joystick` or `layout.snap` with default 250ms rate limit.
5. **Release (Multi-Module + Metrics)**: Enable `DEBUG` across `stream` + `input` + `media` with 1.0s metrics sampling.

Compare using Xcode Instruments (Time Profiler + Allocations) and exported `metrics/*.csv`: average/P95/P99 frame time, decode/render time, rendered FPS, network/pacing drops, audio queue glitches, CPU %, memory footprint, storage growth rate, and drop counts.

---

## 11. Current Limitations

- Log entries still buffered in memory at the exact instant of an abrupt OS kill (`SIGKILL` / `Jetsam`) cannot be guaranteed flushed to disk.
- Events emitted at `DEBUG` / `TRACE` *before* detailed diagnostics were enabled cannot be recovered retroactively (only prior `INFO`/`WARN`/`ERROR` logs are retained).
- On tvOS, `UIActivityViewController` sharing is unavailable; exported archives are saved locally and reported by filename.
- Legacy unmigrated `NSLog` / `print` calls outside high-priority/governed paths remain documented in [`docs/audits/LOGGING_AUDIT.md`](audits/LOGGING_AUDIT.md) for incremental follow-up.
