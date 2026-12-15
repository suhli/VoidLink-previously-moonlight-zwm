# VoidLink Logging Development Guidelines

This document is the **single authoritative standard** for logging across VoidLink, covering current Swift, Objective-C, and C/C++ development as well as future cross-platform modules (Rust Core, Android/Kotlin, desktop clients).

For current iOS/tvOS implementation details and API wiring, see [`docs/DIAGNOSTICS.md`](DIAGNOSTICS.md).

---

## 1. Fundamental Rules

1. **Unified Logger Only**: All application code MUST use the unified logger (`AppLogger.shared` in Swift, `VLLog` / `VLLogRateLimited` / `VLLogOnce` in ObjC/C). Do NOT add ad-hoc `print(...)`, `debugPrint(...)`, `NSLog(...)`, `printf(...)`, or `fprintf(stderr, ...)`.
2. **English-Only Log Content**: Log messages, Event IDs, category names, and structured field keys MUST be written in English and MUST NOT be localized. (User-facing diagnostics UI labels continue to use `Localizable.xcstrings`.)
3. **Release Runtime Diagnostics**: Release builds MUST retain full runtime `DEBUG`/`TRACE` capability. Never strip necessary logging behind `#ifdef DEBUG` or require a separate Debug IPA to diagnose issues.
4. **Filter & Rate-Limit Before Work**: Level checks, category checks, and rate-limit gates MUST execute before string formatting, interpolation, dictionary allocation, or diagnostic-only computation.
5. **Zero Side Effects**: Log arguments and closures MUST NOT perform required business mutations; disabling or rate-limiting a log must never alter program behavior.
6. **End-to-End Bounded Memory & Non-Blocking Hot Paths**: Every log buffer and disk write queue MUST be strictly bounded in both event count and memory bytes. Producers MUST never transfer bounded batches into unbounded downstream `DispatchQueue` tasks, and stream teardown / UI / real-time audio-video threads MUST never block on synchronous log I/O (`flushSync` / `ioQueue.sync`).
7. **Privacy Always Enforced (Redact Before Truncate)**: No log level — including `TRACE` — may bypass sensitive-data redaction rules. Redaction MUST execute before length truncation so trailing tokens/keys cannot leak in partial form.
8. **Strict Scope & Measured-Only Claims**: Diagnostic exports MUST respect explicit session/time/file scopes without falling back to unrelated sessions or fabricating build metadata for historical logs. Documentation and reviews MUST NOT cite unmeasured performance numbers.

---

## 2. Log Levels & Selection Criteria

| Level | Numeric | Default in Release | Purpose |
| :--- | :---: | :---: | :--- |
| `TRACE` | 0 | OFF | Fine-grained execution steps, calculations, coordinate/axis samples, snap candidate math, and high-frequency transitions (always bounded/rate-limited). |
| `DEBUG` | 1 | OFF | Feature execution flow, branch decisions, arbitration reasons, key parameters, internal state transitions, and non-sensitive config before/after values. |
| `INFO` | 2 | ON | Significant lifecycle milestones, session start/end, user-initiated profile/layout mutations, and key mode changes. |
| `WARN` | 3 | ON | Recoverable anomalies, fallbacks, degradation, unexpected states, rejected duplicate actions, or concerning trends. |
| `ERROR` | 4 | ON | Operation failures, unrecoverable errors, connection/decode/audio failures, and critical resource errors. |

### Good vs. Bad Level Usage

- **Good**:
  - `INFO`: `stream.connection.started` with negotiated resolution, FPS, and transport mode.
  - `DEBUG`: `touch.owner.assigned` with `touch_id`, assigned owner, side, and hit-test flags.
  - `TRACE`: `layout.snap.position_evaluated` (rate-limited) with proposed/snapped coordinates, source, and threshold.
  - `WARN`: `metal.drawable.unavailable` (rate-limited) when `nextDrawable` returns nil.
  - `ERROR`: `audio.engine.start_failed` with error domain/code/description.
- **Bad**:
  - Logging every rendered frame or every touch move at `INFO`.
  - Logging normal button presses or successful config reads at `WARN` or `ERROR`.
  - Logging `"failed"` with no stage, error code, or decision context.

---

## 3. Category, Event ID & Field Naming

### 3.1 Categories
- Format: lowercase dot-separated hierarchy `^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$`.
- Reuse established categories (`app.*`, `ui.*`, `host.*`, `network.*`, `stream.*`, `media.*`, `input.*`, `layout.*`, `storage.*`, `performance`, `diagnostics`). Never create semantically duplicate categories.
- Parent prefixes filter child categories (e.g., setting `input = DEBUG` covers `input.touch`, `input.ownership`, `input.joystick`, etc., unless a child has a more specific override).

### 3.2 Stable Event IDs
- Format: `<domain>.<subject>.<verb_or_state>` in lowercase `snake_case` dot-segments (e.g., `touch.owner.assigned`, `layout.save.embedding_persisted`, `pairing.pin_prepared`).
- Event IDs are part of the diagnostic contract (Schema v1); keep them stable so offline scripts and AI agents can query them reliably.

### 3.3 Structured Fields
- Keys: lowercase `snake_case` (`touch_id`, `bitrate_kbps`, `error_code`).
- Allowed primitive value types: `string`, `int`, `double`, `bool` (no UIKit/Swift-only objects or memory addresses).
- Always attach correlation identifiers when applicable:
  - `connection_attempt_id`: created on connection/launch/resume initiation (`beginConnectionAttempt`) and preserved on connection failure.
  - `session_id`: stream session lifecycle (`beginStreamSession` / `endStreamSession`, logged before clearing ID, guarded against stale callbacks).
  - `diagnostic_session_id`: active diagnostic recording scope (persisted in history after stop/auto-expiry).
  - `operation_id`: cross-step interaction (e.g. `touch-<id>`, pairing attempt, layout save).

---

## 4. Coverage Requirements by Domain

Do NOT mechanically log every function entry/exit. Coverage is judged by **diagnostic value**: `DEBUG` must reconstruct the execution path and branch decisions; `TRACE` must explain detailed calculations and state transitions.

| Domain | Required Coverage |
| :--- | :--- |
| **App Lifecycle & UI** | Launch, foreground/background, modal/panel open & close, duplicate-action rejections (with reason), onboarding trigger/skip/early-end, focus/orientation changes. |
| **Settings & Storage** | Global/host/profile config loads & saves (non-sensitive values), validation/fallback, immediate vs reconnect-required behavior, DB/migration errors, profile import/export. |
| **Touch & Input** | Ownership assignment/promotion/claim/fallback/reset, floating joystick begin/clear & mutual exclusion, gesture recognition/disambiguation/fallback, lock & auto-tap state transitions, virtual input cleanup. |
| **Layout Editor** | Component selection & overlap cycling, snap calculation inputs/outputs (rate-limited TRACE), undo record/coalesce/restore, profile selection resolution, save confirmation & deferred persistence. |
| **Host, Network & Protocol** | Discovery outcomes, address selection, WoL attempts (anonymized), HTTP request type/status/bytes (sanitized URL), pairing stages, RTSP/protocol errors, USB channel lifecycle. |
| **Stream & Media** | Session start/stop/termination codes, negotiated codec/resolution/HDR, decoder/renderer init & format changes, audio engine init/interruption/recovery, bounded/rate-limited frame/packet anomalies. |

---

## 5. Performance Rules by Path Tier

| Path Tier | Requirements & Limits |
| :--- | :--- |
| **1. Normal Business Path** (UI, settings, host ops) | Standard `INFO`/`DEBUG` logging; still guard formatting behind level check. |
| **2. High-Frequency Input & Render** (touch moved, joystick drag, layout drag, Metal frame) | **NEVER** log every frame/move at `INFO` or unbounded `DEBUG`. Must use `TRACE` + rate limiting (`VLLogRateLimited` / `rateLimitKey` + `minInterval`) or log state transitions only. |
| **3. Real-Time Audio / Video Decode Callbacks** | **NEVER** perform synchronous disk I/O, console output (`NSLog`/`stderr`), or acquire slow UI/business locks. Use lock-free atomic fast-path gates, lightweight counters, or bounded rate-limited events handed off to non-real-time queues. |
| **4. Network Protocol & Third-Party Callbacks** | Route through non-blocking bridge (`vl_log_moonlight_c_vprintf`), use conservative severity mapping (never naive substring->ERROR), and avoid blocking protocol threads. |
| **5. Error Storms & Sustained Failures** | Repeated errors MUST be rate-limited or aggregated (preserving first/last timestamps and repeat count) so a broken decoder/network state cannot saturate CPU, RAM, or disk. |

**Separation of Concerns**: Continuous numerical telemetry (FPS, bitrate, RTT, decode latency, queue depth, thermal/memory) belongs in `DiagnosticsMetricsCollector` (CSV time series), **not** as per-second or per-frame text log spam.

---

## 6. Privacy & Security Rules

### Strictly Forbidden at ALL Levels (including `TRACE`)
- Pairing PINs and salts
- Authentication tokens, session keys (`rikey`, `rikeyid`), passwords, private keys, PEM certificates
- Raw keyboard text or sequential keycodes that reconstruct typed user input
- Raw clipboard contents or user file contents
- Raw audio/video buffers or unnecessary persistent device identifiers

### Mandatory Redaction Rules
- **Redact at creation time, BEFORE truncation** (not only at export time):
  - Sanitize URLs with `PrivacyRedactor.sanitizeURLString` / `[VLDiagnosticsBridge sanitizeURL:]` (strips userinfo, anonymizes host, redacts sensitive query values).
  - Anonymize host IPs (IPv4 & IPv6), hostnames, and MAC addresses using ephemeral-key **HMAC-SHA256** (`PrivacyRedactor.anonymizeIdentifier`, never export the ephemeral key).
  - Redact HTTP `Authorization`/`Bearer`/`Cookie`, XML secret tags, JSON secret fields, PEM keys, and local user filesystem paths across messages, fields, `operationId`, markers, and snapshots before truncating to `maxMessageLength`.
  - Never serialize arbitrary `NSError`, `NSURLRequest`, `UserDefaults`, or raw HTTP XML bodies directly into logs.
- **Opt-In Behavioral Data**: Detailed touch coordinates and joystick axis values are OFF by default and gated behind explicit user opt-in (`includeDetailedInputCoordinates`) + rate limiting.

---

## 7. Cross-Platform Semantic Standard (Future Rust Core / Android / Desktop)

To keep logs analyzable across iOS/tvOS, Rust Core, C/C++ protocol layers, and future Android/Kotlin clients:
- Standardize on numeric levels `0..4` (`TRACE..ERROR`), lowercase dot-separated categories, lowercase `snake_case` Event IDs/fields, UTC ISO-8601 timestamps + monotonic milliseconds, and JSON Lines (`schema_version: 1`).
- Core event schemas MUST NOT require platform-specific types (`UIView`, `CGPoint`, `NSError`). Platform-specific diagnostic fields are allowed under an explicit prefix (e.g. `ios_*`, `tvos_*`, `android_*`).

---

## 8. Code Review Checklist

Before merging any feature or bug fix, verify:
- [ ] Uses unified Logger (`AppLogger` / `VLLog*`); no ad-hoc `print` / `NSLog` / `printf` / `stderr`.
- [ ] Log levels and categories match Sections 2–3; Event IDs and field keys are English and stable.
- [ ] `DEBUG` logs capture key branches, state transitions, and decision reasons (not just success/fail).
- [ ] Cross-step operations share `session_id` / `operation_id` where relevant.
- [ ] Zero sensitive data leaks (PIN, tokens, `rikey`, raw URLs, IPs/MACs, clipboard, typed text).
- [ ] High-frequency / real-time paths are fast-path gated, pre-format rate-limited, and never perform synchronous disk I/O (`flushSync` / `ioQueue.sync`).
- [ ] Disabled or rate-limited logs do zero formatting, closure evaluation, or diagnostic-only work.
- [ ] Works in normal Release builds at runtime (no `#ifdef DEBUG` log stripping) and passes `python3 BuildScripts/check-logging-policy.py`.
- [ ] Unit tests (in formal `VoidLinkTests` target) and `docs/DIAGNOSTICS.md` / `docs/LOGGING_GUIDELINES.md` updated if architecture or contracts changed.
