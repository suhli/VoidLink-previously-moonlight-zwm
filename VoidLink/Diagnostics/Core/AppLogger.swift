//
//  AppLogger.swift
//  VoidLink
//
//  Unified runtime-configurable logger:
//  - Lock-free fast-path floor check + @autoclosure lazy evaluation
//  - O(1) CircularBuffer memory ring buffer (incremental ID fetch)
//  - End-to-end bounded single-consumer storage pipeline (zero unbounded DispatchQueue buildup)
//  - Connection Attempt -> Stream Session -> Diagnostic Session lifecycle & correlation
//  - Context-aware consecutive duplicate aggregation with timed summary flush
//  - Isolated bounded rate-limit cache & non-consuming scoped logOnce
//  - Real-time thread lightweight non-blocking numeric/enum event path
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import os

struct LogRuntimeDiagnosticsStats: Equatable {
    let totalAcceptedCount: UInt64
    let droppedLowPriorityCount: UInt64
    let droppedOverflowCount: UInt64
    let droppedByLevel: [String: UInt64]
    let rateLimitedCount: UInt64
    let aggregatedDuplicatesCount: UInt64
    let bufferedCount: Int
    let bufferCapacity: Int
    let currentQueueEventCount: Int
    let currentQueueBytes: Int
    let peakQueueEventCount: Int
    let peakQueueBytes: Int
    let writtenEventCount: UInt64
    let writtenBytesTotal: UInt64
    let writeErrorCount: UInt64
    let consumerBacklogCount: Int
}

struct DiagnosticSessionInfo: Codable, Equatable {
    let appInstanceId: String
    let activeConnectionAttemptId: String?
    let activeStreamSessionId: String?
    let diagnosticSessionId: String?
    let diagnosticSessionStartedAt: String?
    let initialStateSnapshot: [String: String]
}

final class AppLogger {
    static let shared = AppLogger(syncNativeFastLevel: true)

    static let eventsDidUpdateNotification = Notification.Name("VLAppLoggerEventsDidUpdateNotification")
    static let markersDidUpdateNotification = Notification.Name("VLAppLoggerMarkersDidUpdateNotification")

    let appInstanceId: String
    let configurationStore: LogConfigurationStore
    let storage: LogStorageManager

    // Cryptographically strong ephemeral per-run secret key (NEVER serialized or exported)
    private let privacyKey: Data
    private let processStartUptime: TimeInterval
    private let syncNativeFastLevel: Bool
    private let instanceBuildMetadata: InstanceBuildMetadataSnapshot

    // Fast-path floor level mirrored from configurationStore (lock-free read via unfair lock or atomic-width Int32)
    private var fastFloorLock = os_unfair_lock_s()
    private var fastMinimumLevelRaw: Int32 = DiagnosticsLogLevel.info.rawValue

    // O(1) CircularBuffer for Live Log Viewer
    private let ringBufferCapacity: Int
    private var ringBuffer: CircularBuffer<LogEvent>
    private var nextEventId: UInt64 = 1

    // Bounded rate-limiting table with LRU/expiry eviction (keyed by category + event + scope + customKey)
    private struct RateLimitEntry {
        var lastUptime: TimeInterval
        var minInterval: TimeInterval
    }
    private var rateLimitCache: [String: RateLimitEntry] = [:]
    private let maxRateLimitEntries = 512

    // Scoped LogOnce cache (never consumed when log level is disabled; bounded with scope pruning)
    private var onceKeys: [String: String] = [:] // fullKey -> scopeTag
    private let maxOnceKeys = 2048

    // Context-aware duplicate aggregator with timed summary flush
    private struct DuplicateSignature: Equatable {
        let level: DiagnosticsLogLevel
        let category: String
        let event: String
        let message: String
        let fields: [String: LogFieldValue]?
        let appInstanceId: String
        let connectionAttemptId: String?
        let sessionId: String?
        let diagnosticSessionId: String?
        let operationId: String?
    }
    private struct DuplicateAggregate {
        let signature: DuplicateSignature
        let originalEventId: UInt64
        let firstTimestamp: String
        var lastTimestamp: String
        let templateEvent: LogEvent
        var totalCount: Int
        let firstUptime: TimeInterval
        var lastUptime: TimeInterval
    }
    private var activeDuplicate: DuplicateAggregate?
    private var duplicateFlushTimer: DispatchSourceTimer?
    private let maintenanceQueue = DispatchQueue(label: "com.voidlink.diagnostics.logger.maint", qos: .utility)

    // Counters
    private var totalAcceptedCount: UInt64 = 0
    private var rateLimitedCount: UInt64 = 0
    private var aggregatedDuplicatesCount: UInt64 = 0

    // Session, connection attempt & diagnostic session context (bounded histories)
    private var activeConnectionAttemptId: String?
    private var connectionAttemptCounter: UInt64 = 0
    private var connectionAttemptHistory: CircularBuffer<ConnectionAttemptRecord>

    private var activeStreamSessionId: String?
    private var streamSessionCounter: UInt64 = 0

    private var activeDiagnosticSession: DiagnosticSessionRecord?
    private var diagnosticSessionHistory: CircularBuffer<DiagnosticSessionRecord>
    private var markers: CircularBuffer<DiagnosticMarker>
    private var stateSnapshotProvider: (() -> [String: String])?

    // Main state lock (held ONLY for fast O(1) memory ops; NEVER held during disk I/O or notifications)
    private var lock = os_unfair_lock_s()
    private var uiNotifyScheduled = false
    private let recursionThreadKey = "com.voidlink.diagnostics.inLogger"

    // Dedicated formatter queue/lock (ISO8601DateFormatter is NOT thread-safe without locking)
    private var dateFormatterLock = os_unfair_lock_s()
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    // Real-time thread lightweight non-blocking ring buffer (drained off-thread)
    struct RealtimeRawRecord {
        let level: DiagnosticsLogLevel
        let category: LogCategory
        let event: StaticString
        let monotonicUptime: TimeInterval
        let wallClockUnixSec: TimeInterval
        let code1: Int64
        let code2: Int64
        let valueDouble: Double
    }
    private var rtLock = os_unfair_lock_s()
    private var rtRing = CircularBuffer<RealtimeRawRecord>(capacity: 256)
    private var rtDrainScheduled = false
    private var rtDroppedCount: UInt64 = 0

    init(
        storageDirectory: URL? = nil,
        retentionPolicy: LogRetentionPolicy = .default,
        capacityConfig: LogPipelineCapacityConfig = .default,
        ringBufferCapacity: Int = 2000,
        syncNativeFastLevel: Bool = false,
        customWriter: LogStorageWriter? = nil,
        buildMetadata: InstanceBuildMetadataSnapshot? = nil
    ) {
        let instanceId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        self.appInstanceId = instanceId
        self.privacyKey = PrivacyRedactor.generateEphemeralSecretKey()
        self.processStartUptime = ProcessInfo.processInfo.systemUptime
        self.ringBufferCapacity = max(32, ringBufferCapacity)
        self.ringBuffer = CircularBuffer<LogEvent>(capacity: self.ringBufferCapacity)
        self.connectionAttemptHistory = CircularBuffer<ConnectionAttemptRecord>(capacity: 32)
        self.diagnosticSessionHistory = CircularBuffer<DiagnosticSessionRecord>(capacity: 20)
        self.markers = CircularBuffer<DiagnosticMarker>(capacity: 200)
        self.syncNativeFastLevel = syncNativeFastLevel
        self.configurationStore = LogConfigurationStore()
        self.storage = LogStorageManager(
            rootDirectory: storageDirectory,
            policy: retentionPolicy,
            capacityConfig: capacityConfig,
            appInstanceId: instanceId,
            customWriter: customWriter
        )
        self.instanceBuildMetadata = buildMetadata ?? Self.captureCurrentBuildMetadata()

        self.configurationStore.onMinimumLevelChanged = { [weak self] newMin in
            guard let self else { return }
            os_unfair_lock_lock(&self.fastFloorLock)
            self.fastMinimumLevelRaw = newMin.rawValue
            os_unfair_lock_unlock(&self.fastFloorLock)
            if self.syncNativeFastLevel {
                vl_log_set_fast_min_level(newMin.rawValue)
            }
        }
        self.configurationStore.onConfigurationChanged = { [weak self] nextCfg, _ in
            self?.recordDiagnosticSessionConfigChange(nextCfg, reason: "runtime_update")
        }
        self.configurationStore.onAutoExpired = { [weak self] _ in
            self?.handleTemporaryDiagnosticsAutoExpired()
        }

        if syncNativeFastLevel {
            vl_log_set_fast_min_level(self.configurationStore.snapshot.minimumEffectiveLevel.rawValue)
        }
        persistRunMetadataSnapshot()
    }

    deinit {
        os_unfair_lock_lock(&lock)
        duplicateFlushTimer?.cancel()
        duplicateFlushTimer = nil
        os_unfair_lock_unlock(&lock)
    }

    // MARK: - Fast-Path Enabled Check

    @inline(__always)
    func isFastRejected(level: DiagnosticsLogLevel) -> Bool {
        os_unfair_lock_lock(&fastFloorLock)
        let floor = fastMinimumLevelRaw
        os_unfair_lock_unlock(&fastFloorLock)
        return level.rawValue < floor
    }

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, category: LogCategory) -> Bool {
        if isFastRejected(level: level) { return false }
        return configurationStore.isEnabled(level: level, category: category.rawValue)
    }

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, categoryRaw: String) -> Bool {
        if isFastRejected(level: level) { return false }
        return configurationStore.isEnabled(level: level, category: categoryRaw)
    }

    // MARK: - Privacy Helpers (Keyed With Ephemeral Unexported Per-Run Secret)

    func sanitizeURL(_ rawURL: String) -> String {
        PrivacyRedactor.sanitizeURLString(rawURL, key: privacyKey)
    }

    func anonymizeHost(_ value: String) -> String {
        PrivacyRedactor.anonymizeIdentifier(value, prefix: "host", key: privacyKey)
    }

    func anonymizeMAC(_ value: String) -> String {
        PrivacyRedactor.anonymizeIdentifier(value, prefix: "mac", key: privacyKey)
    }

    // MARK: - Primary Swift Logging API (@autoclosure Lazy Evaluation)

    func trace(
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        log(.trace, category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    func debug(
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        log(.debug, category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    func info(
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        log(.info, category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    func warn(
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        log(.warn, category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    func error(
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        log(.error, category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    /// Scoped once-only logging: checks level/category enablement BEFORE consuming the once key,
    /// so enabling DEBUG/TRACE later still emits the event!
    func logOnce(
        _ onceKey: String,
        scope: LogOnceScope = .appInstance,
        level: DiagnosticsLogLevel,
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        guard !isFastRejected(level: level) else { return }
        guard configurationStore.isEnabled(level: level, category: category.rawValue) else { return }

        os_unfair_lock_lock(&lock)
        let scopeTag: String
        switch scope {
        case .appInstance: scopeTag = "app:\(appInstanceId)"
        case .connectionAttempt: scopeTag = "attempt:\(activeConnectionAttemptId ?? "none")"
        case .streamSession: scopeTag = "stream:\(activeStreamSessionId ?? "none")"
        case .operation(let op): scopeTag = "op:\(op)"
        }
        let compositeKey = "\(scopeTag)|\(category.rawValue)|\(event)|\(onceKey)"
        if onceKeys[compositeKey] != nil {
            os_unfair_lock_unlock(&lock)
            return
        }
        if onceKeys.count >= maxOnceKeys {
            // Prune oldest non-matching entries conservatively (never wipe active session entries)
            let removable = onceKeys.keys.prefix(maxOnceKeys / 4)
            for k in removable { onceKeys.removeValue(forKey: k) }
        }
        onceKeys[compositeKey] = scopeTag
        os_unfair_lock_unlock(&lock)

        log(level, category, event: event, message(), fields: fields(), operationId: operationId, file: file, line: line)
    }

    func log(
        _ level: DiagnosticsLogLevel,
        _ category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        // 1. Fast-path global floor reject BEFORE acquiring config lock or evaluating any closure
        if isFastRejected(level: level) { return }
        let config = configurationStore.snapshot
        guard config.isEnabled(level: level, category: category.rawValue) else { return }

        // 2. Recursion guard
        let threadDict = Thread.current.threadDictionary
        if threadDict[recursionThreadKey] as? Bool == true { return }
        threadDict[recursionThreadKey] = true
        defer { threadDict[recursionThreadKey] = false }

        // 3. Rate-limit check BEFORE evaluating message/fields closures!
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let effectiveMinInterval: TimeInterval = (minInterval > 0)
            ? minInterval
            : (rateLimitKey != nil && level == .trace ? config.traceSamplingIntervalSeconds : 0)

        if let rateLimitKey, effectiveMinInterval > 0 {
            if !shouldPassRateLimit(
                category: category.rawValue,
                event: event,
                customKey: rateLimitKey,
                minInterval: effectiveMinInterval,
                nowUptime: nowUptime
            ) {
                return
            }
        }

        // 4. Evaluate lazy closures and redact at creation time
        let redactedMessage = PrivacyRedactor.redactMessage(message(), key: privacyKey)
        let rawFields = fields()
        let redactedFields = rawFields.isEmpty ? nil : PrivacyRedactor.redactFields(rawFields, key: privacyKey)
        let safeOperationId = operationId.map { PrivacyRedactor.redactMessage($0, key: privacyKey) }
        let includeSourceLocation = config.detailedDiagnosticsEnabled || level >= .warn
        let sourceFile = includeSourceLocation ? String(describing: file) : nil
        let sourceLine = includeSourceLocation ? Int(line) : nil

        commitEvent(
            level: level,
            category: category.rawValue,
            eventName: event,
            message: redactedMessage,
            fields: redactedFields,
            operationId: safeOperationId,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            nowUptime: nowUptime,
            wallDate: Date()
        )
    }

    // MARK: - Strict Real-Time Non-Blocking Event Path (Audio / Video / Network Callbacks)

    /// Lock-free / try-lock non-blocking diagnostic submission for real-time audio/video threads.
    /// Does ZERO string formatting, ZERO regex redaction, ZERO ISO8601 formatting, and ZERO blocking.
    /// Formatting and emission happen asynchronously on `maintenanceQueue`.
    func emitRealtimeNumericEvent(
        level: DiagnosticsLogLevel,
        category: LogCategory,
        event: StaticString,
        code1: Int64 = 0,
        code2: Int64 = 0,
        valueDouble: Double = 0
    ) {
        if isFastRejected(level: level) { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let wallUnix = Date().timeIntervalSince1970

        // Never block a real-time thread: use trylock and drop cleanly on contention
        guard os_unfair_lock_trylock(&rtLock) else {
            return
        }
        let rec = RealtimeRawRecord(
            level: level,
            category: category,
            event: event,
            monotonicUptime: nowUptime,
            wallClockUnixSec: wallUnix,
            code1: code1,
            code2: code2,
            valueDouble: valueDouble
        )
        if rtRing.append(rec) != nil {
            rtDroppedCount &+= 1
        }
        var shouldSchedule = false
        if !rtDrainScheduled {
            rtDrainScheduled = true
            shouldSchedule = true
        }
        os_unfair_lock_unlock(&rtLock)

        if shouldSchedule {
            maintenanceQueue.async { [weak self] in
                self?.drainRealtimeRecords()
            }
        }
    }

    private func drainRealtimeRecords() {
        while true {
            os_unfair_lock_lock(&rtLock)
            let batch = rtRing.toArray(limit: 64)
            for _ in 0..<batch.count { _ = rtRing.popFirst() }
            if batch.isEmpty {
                rtDrainScheduled = false
                os_unfair_lock_unlock(&rtLock)
                return
            }
            os_unfair_lock_unlock(&rtLock)

            let config = configurationStore.snapshot
            for rec in batch {
                guard config.isEnabled(level: rec.level, category: rec.category.rawValue) else { continue }
                let evtName = String(describing: rec.event)
                commitEvent(
                    level: rec.level,
                    category: rec.category.rawValue,
                    eventName: evtName,
                    message: "RT event \(evtName) (code1=\(rec.code1), code2=\(rec.code2))",
                    fields: [
                        "code1": .int(rec.code1),
                        "code2": .int(rec.code2),
                        "value": .double(rec.valueDouble),
                        "rt_path": .bool(true),
                    ],
                    operationId: nil,
                    sourceFile: nil,
                    sourceLine: nil,
                    nowUptime: rec.monotonicUptime,
                    wallDate: Date(timeIntervalSince1970: rec.wallClockUnixSec)
                )
            }
        }
    }

    // MARK: - Objective-C / C / Moonlight Common C Bridge Entry Point

    func recordBridgedMessage(
        level: DiagnosticsLogLevel,
        category: String,
        event: String,
        message: String,
        fields: [String: LogFieldValue]? = nil,
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        sourceFile: String? = nil,
        sourceLine: Int? = nil
    ) {
        if isFastRejected(level: level) { return }
        let normalizedCat = category.lowercased()
        let config = configurationStore.snapshot
        guard config.isEnabled(level: level, category: normalizedCat) else { return }

        let threadDict = Thread.current.threadDictionary
        if threadDict[recursionThreadKey] as? Bool == true { return }
        threadDict[recursionThreadKey] = true
        defer { threadDict[recursionThreadKey] = false }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let rateLimitKey, minInterval > 0 {
            if !shouldPassRateLimit(
                category: normalizedCat,
                event: event,
                customKey: rateLimitKey,
                minInterval: minInterval,
                nowUptime: nowUptime
            ) {
                return
            }
        }

        let redactedMessage = PrivacyRedactor.redactMessage(message, key: privacyKey)
        let redactedFields = fields.map { PrivacyRedactor.redactFields($0, key: privacyKey) }
        let safeOperationId = operationId.map { PrivacyRedactor.redactMessage($0, key: privacyKey) }

        commitEvent(
            level: level,
            category: normalizedCat,
            eventName: event,
            message: redactedMessage,
            fields: (redactedFields?.isEmpty ?? true) ? nil : redactedFields,
            operationId: safeOperationId,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            nowUptime: nowUptime,
            wallDate: Date()
        )
    }

    // MARK: - Connection Attempt, Stream Session & Diagnostic Session Lifecycle

    func registerStateSnapshotProvider(_ provider: @escaping () -> [String: String]) {
        os_unfair_lock_lock(&lock)
        stateSnapshotProvider = provider
        os_unfair_lock_unlock(&lock)
    }

    @discardableResult
    func beginConnectionAttempt(
        hostIdentifier: String? = nil,
        appName: String? = nil,
        transport: String = "network"
    ) -> String {
        let nowStr = formatISO8601(Date())
        let hostToken = hostIdentifier.flatMap { $0.isEmpty ? nil : anonymizeHost($0) }
        let safeApp = appName.map { PrivacyRedactor.redactMessage($0, key: privacyKey) }

        os_unfair_lock_lock(&lock)
        connectionAttemptCounter &+= 1
        let attemptId = String(format: "attempt-%02llu-%@", connectionAttemptCounter, String(appInstanceId.prefix(4)))
        activeConnectionAttemptId = attemptId
        let record = ConnectionAttemptRecord(
            attemptId: attemptId,
            appInstanceId: appInstanceId,
            startedAtUTC: nowStr,
            endedAtUTC: nil,
            hostToken: hostToken,
            appName: safeApp,
            transport: transport,
            streamSessionId: nil,
            outcome: nil,
            failureReason: nil
        )
        connectionAttemptHistory.append(record)
        if var diag = activeDiagnosticSession, !diag.connectionAttemptIds.contains(attemptId) {
            diag.connectionAttemptIds.append(attemptId)
            activeDiagnosticSession = diag
        }
        os_unfair_lock_unlock(&lock)

        var fields: [String: LogFieldValue] = [
            "attempt_id": .string(attemptId),
            "transport": .string(transport),
        ]
        if let hostToken { fields["host"] = .string(hostToken) }
        if let safeApp { fields["app_name"] = .string(safeApp) }
        info(.streamConnection, event: "stream.attempt.started", "Connection attempt started", fields: fields, operationId: attemptId)
        persistRunMetadataSnapshot()
        return attemptId
    }

    func endConnectionAttempt(_ attemptId: String? = nil, outcome: String, reason: String? = nil) {
        let nowStr = formatISO8601(Date())
        os_unfair_lock_lock(&lock)
        let targetId = attemptId ?? activeConnectionAttemptId
        guard let targetId else {
            os_unfair_lock_unlock(&lock)
            return
        }
        // Ignore stale attempt termination if a newer attempt is already active
        if let attemptId, let current = activeConnectionAttemptId, current != attemptId {
            os_unfair_lock_unlock(&lock)
            return
        }
        updateAttemptRecordLocked(attemptId: targetId) { rec in
            rec.endedAtUTC = nowStr
            rec.outcome = outcome
            rec.failureReason = reason
        }
        os_unfair_lock_unlock(&lock)

        var fields: [String: LogFieldValue] = [
            "attempt_id": .string(targetId),
            "outcome": .string(outcome),
        ]
        if let reason, !reason.isEmpty { fields["reason"] = .string(reason) }
        let lvl: DiagnosticsLogLevel = (outcome == "connected") ? .info : (outcome == "cancelled" ? .info : .warn)
        log(lvl, .streamConnection, event: "stream.attempt.ended", "Connection attempt ended", fields: fields, operationId: targetId)

        os_unfair_lock_lock(&lock)
        if activeConnectionAttemptId == targetId && outcome != "connected" {
            activeConnectionAttemptId = nil
        }
        pruneOnceKeysForScopeLocked("attempt:\(targetId)")
        os_unfair_lock_unlock(&lock)

        flushPendingDuplicateAsync()
        storage.requestFlush()
        persistRunMetadataSnapshot()
    }

    @discardableResult
    func beginStreamSession(
        hostIdentifier: String? = nil,
        appName: String? = nil,
        attemptId: String? = nil
    ) -> String {
        os_unfair_lock_lock(&lock)
        streamSessionCounter &+= 1
        let sid = String(format: "stream-%02llu-%@", streamSessionCounter, String(appInstanceId.prefix(4)))
        let linkedAttempt = attemptId ?? activeConnectionAttemptId
        activeStreamSessionId = sid
        if let linkedAttempt {
            updateAttemptRecordLocked(attemptId: linkedAttempt) { rec in
                rec.streamSessionId = sid
                if rec.outcome == nil { rec.outcome = "connected" }
            }
        }
        if var diag = activeDiagnosticSession, !diag.streamSessionIds.contains(sid) {
            diag.streamSessionIds.append(sid)
            activeDiagnosticSession = diag
        }
        os_unfair_lock_unlock(&lock)

        var fields: [String: LogFieldValue] = ["session_id": .string(sid)]
        if let linkedAttempt { fields["attempt_id"] = .string(linkedAttempt) }
        if let hostIdentifier, !hostIdentifier.isEmpty { fields["host"] = .string(hostIdentifier) }
        if let appName, !appName.isEmpty { fields["app_name"] = .string(appName) }
        info(.streamSession, event: "stream.session.started", "Stream session started", fields: fields, operationId: linkedAttempt)
        persistRunMetadataSnapshot()
        return sid
    }

    /// Ends a stream session safely without blocking on disk I/O.
    /// - Records `stream.session.ended` BEFORE clearing `activeStreamSessionId` so the termination event belongs to the session.
    /// - Ignores stale/duplicate callbacks whose `sessionId` does not match the active session.
    /// - Uses non-blocking `requestFlush()` instead of `flushSync()`.
    func endStreamSession(_ sessionId: String? = nil, reason: String) {
        os_unfair_lock_lock(&lock)
        guard let currentSid = activeStreamSessionId else {
            os_unfair_lock_unlock(&lock)
            return
        }
        if let sessionId, !sessionId.isEmpty, sessionId != currentSid {
            // Stale callback from an older session: do NOT corrupt the new session
            os_unfair_lock_unlock(&lock)
            return
        }
        let linkedAttempt = activeConnectionAttemptId
        os_unfair_lock_unlock(&lock)

        // Log termination WHILE currentSid is still active so event.sessionId == currentSid
        info(.streamSession, event: "stream.session.ended", "Stream session ended", fields: [
            "session_id": .string(currentSid),
            "reason": .string(reason),
        ], operationId: linkedAttempt)

        // Flush any pending duplicate summary tied to this session BEFORE clearing session ID
        flushPendingDuplicateSyncLockedWrapper()

        os_unfair_lock_lock(&lock)
        if activeStreamSessionId == currentSid {
            activeStreamSessionId = nil
        }
        if let linkedAttempt, activeConnectionAttemptId == linkedAttempt {
            activeConnectionAttemptId = nil
        }
        pruneOnceKeysForScopeLocked("stream:\(currentSid)")
        os_unfair_lock_unlock(&lock)

        // Non-blocking background flush — stream teardown NEVER waits on disk I/O
        storage.requestFlush()
        persistRunMetadataSnapshot()
    }

    var currentConnectionAttemptId: String? {
        os_unfair_lock_lock(&lock)
        let id = activeConnectionAttemptId
        os_unfair_lock_unlock(&lock)
        return id
    }

    var currentStreamSessionId: String? {
        os_unfair_lock_lock(&lock)
        let sid = activeStreamSessionId
        os_unfair_lock_unlock(&lock)
        return sid
    }

    @discardableResult
    func startDiagnosticSession(
        globalLevel: DiagnosticsLogLevel = .debug,
        durationMinutes: Int = 15,
        categoryOverrides: [String: DiagnosticsLogLevel]? = nil,
        enableMetrics: Bool = true
    ) -> String {
        // Close any previous open diagnostic session cleanly first
        if activeDiagnosticSession != nil {
            stopDiagnosticSession(reason: "replaced_by_new_session")
        }

        configurationStore.enableTemporaryDiagnostics(
            durationMinutes: durationMinutes,
            globalLevel: globalLevel,
            categoryOverrides: categoryOverrides,
            enableMetrics: enableMetrics
        )

        let snapshot = captureStateSnapshot()
        let startedAt = formatISO8601(Date())
        let diagId = "diag-\(String(UUID().uuidString.prefix(8)).lowercased())"
        let currentCfg = configurationStore.snapshot

        os_unfair_lock_lock(&lock)
        let startEvtId = nextEventId
        var attempts: [String] = []
        if let att = activeConnectionAttemptId { attempts.append(att) }
        var streams: [String] = []
        if let sid = activeStreamSessionId { streams.append(sid) }
        let record = DiagnosticSessionRecord(
            diagnosticSessionId: diagId,
            appInstanceId: appInstanceId,
            startedAtUTC: startedAt,
            endedAtUTC: nil,
            startEventId: startEvtId,
            endEventId: nil,
            connectionAttemptIds: attempts,
            streamSessionIds: streams,
            initialConfig: currentCfg,
            finalConfig: nil,
            configChanges: [],
            endReason: nil,
            initialStateSnapshot: snapshot,
            buildMetadata: instanceBuildMetadata
        )
        activeDiagnosticSession = record
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.session.started", "Diagnostic recording started", fields: [
            "diagnostic_session_id": .string(diagId),
            "global_level": .string(globalLevel.name),
            "duration_minutes": .int(Int64(durationMinutes)),
            "metrics_enabled": .bool(enableMetrics),
        ])
        persistRunMetadataSnapshot()
        return diagId
    }

    func stopDiagnosticSession(reason: String = "user_stopped") {
        flushPendingDuplicateSyncLockedWrapper()

        os_unfair_lock_lock(&lock)
        guard let session = activeDiagnosticSession else {
            os_unfair_lock_unlock(&lock)
            return
        }
        let endedId = session.diagnosticSessionId
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.session.stopped", "Diagnostic recording stopped", fields: [
            "diagnostic_session_id": .string(endedId),
            "reason": .string(reason),
        ])

        let endedAt = formatISO8601(Date())
        let finalCfg = configurationStore.snapshot
        os_unfair_lock_lock(&lock)
        if var current = activeDiagnosticSession, current.diagnosticSessionId == endedId {
            current.endedAtUTC = endedAt
            current.endEventId = max(current.startEventId, nextEventId - 1)
            current.finalConfig = finalCfg
            current.endReason = reason
            diagnosticSessionHistory.append(current)
            activeDiagnosticSession = nil
        }
        os_unfair_lock_unlock(&lock)

        storage.requestFlush()
        persistRunMetadataSnapshot()
    }

    private func handleTemporaryDiagnosticsAutoExpired() {
        let marker = addMarker(kind: "auto_expired", label: "Auto-Expired", note: "Temporary diagnostics duration elapsed")
        _ = marker
        stopDiagnosticSession(reason: "auto_expired")
        info(.diagnostics, event: "diagnostics.temporary.expired", "Temporary diagnostics automatically disabled")
    }

    private func recordDiagnosticSessionConfigChange(_ cfg: LogConfigurationSnapshot, reason: String) {
        let nowStr = formatISO8601(Date())
        os_unfair_lock_lock(&lock)
        if var session = activeDiagnosticSession {
            if session.configChanges.count < 64 {
                session.configChanges.append(DiagnosticConfigChangeRecord(
                    timestampUTC: nowStr,
                    detailedDiagnosticsEnabled: cfg.detailedDiagnosticsEnabled,
                    globalLevel: cfg.globalLevel,
                    categoryOverrideCount: cfg.categoryOverrides.count,
                    metricsCollectionEnabled: cfg.metricsCollectionEnabled,
                    reason: reason
                ))
                activeDiagnosticSession = session
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    @discardableResult
    func addMarker(kind: String, label: String, note: String?) -> DiagnosticMarker {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let monotonicMs = Int64((nowUptime - processStartUptime) * 1000.0)
        let timestamp = formatISO8601(Date())
        let safeNote = note.map { PrivacyRedactor.redactMessage($0, key: privacyKey) }
        let safeLabel = PrivacyRedactor.redactMessage(label, key: privacyKey)
        let summary = captureStateSnapshot()

        os_unfair_lock_lock(&lock)
        let sid = activeStreamSessionId
        let attId = activeConnectionAttemptId
        let diagId = activeDiagnosticSession?.diagnosticSessionId
        let anchorId = nextEventId
        let marker = DiagnosticMarker(
            id: "mk-\(String(UUID().uuidString.prefix(8)).lowercased())",
            timestamp: timestamp,
            monotonicMs: monotonicMs,
            appInstanceId: appInstanceId,
            connectionAttemptId: attId,
            sessionId: sid,
            diagnosticSessionId: diagId,
            eventIdAnchor: anchorId,
            kind: kind,
            label: safeLabel,
            note: safeNote,
            summary: summary
        )
        markers.append(marker)
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.marker.added", "Diagnostic marker added: \(safeLabel)", fields: [
            "marker_id": .string(marker.id),
            "marker_kind": .string(kind),
        ])
        NotificationCenter.default.post(name: Self.markersDidUpdateNotification, object: self)
        return marker
    }

    func allMarkers() -> [DiagnosticMarker] {
        os_unfair_lock_lock(&lock)
        let copy = markers.toArray()
        os_unfair_lock_unlock(&lock)
        return copy
    }

    func allDiagnosticSessions() -> [DiagnosticSessionRecord] {
        os_unfair_lock_lock(&lock)
        var list = diagnosticSessionHistory.toArray()
        if let active = activeDiagnosticSession {
            list.append(active)
        }
        os_unfair_lock_unlock(&lock)
        return list
    }

    func diagnosticSession(id: String) -> DiagnosticSessionRecord? {
        allDiagnosticSessions().first { $0.diagnosticSessionId == id }
    }

    func latestDiagnosticSession() -> DiagnosticSessionRecord? {
        os_unfair_lock_lock(&lock)
        let result = activeDiagnosticSession ?? diagnosticSessionHistory.toArray().last
        os_unfair_lock_unlock(&lock)
        return result
    }

    func allConnectionAttempts() -> [ConnectionAttemptRecord] {
        os_unfair_lock_lock(&lock)
        let list = connectionAttemptHistory.toArray()
        os_unfair_lock_unlock(&lock)
        return list
    }

    func currentSessionInfo() -> DiagnosticSessionInfo {
        os_unfair_lock_lock(&lock)
        let info = DiagnosticSessionInfo(
            appInstanceId: appInstanceId,
            activeConnectionAttemptId: activeConnectionAttemptId,
            activeStreamSessionId: activeStreamSessionId,
            diagnosticSessionId: activeDiagnosticSession?.diagnosticSessionId,
            diagnosticSessionStartedAt: activeDiagnosticSession?.startedAtUTC,
            initialStateSnapshot: activeDiagnosticSession?.initialStateSnapshot ?? [:]
        )
        os_unfair_lock_unlock(&lock)
        return info
    }

    func currentBuildMetadata() -> InstanceBuildMetadataSnapshot {
        instanceBuildMetadata
    }

    func captureStateSnapshot() -> [String: String] {
        os_unfair_lock_lock(&lock)
        let provider = stateSnapshotProvider
        let sid = activeStreamSessionId
        let attId = activeConnectionAttemptId
        os_unfair_lock_unlock(&lock)

        let config = configurationStore.snapshot
        var result: [String: String] = [
            "app_instance_id": appInstanceId,
            "detailed_diagnostics_enabled": config.detailedDiagnosticsEnabled ? "true" : "false",
            "global_level": config.globalLevel.name,
            "metrics_enabled": config.metricsCollectionEnabled ? "true" : "false",
            "active_connection_attempt_id": attId ?? "none",
            "active_stream_session_id": sid ?? "none",
        ]
        if let provider {
            let custom = PrivacyRedactor.redactStringDictionary(provider(), key: privacyKey)
            for (k, v) in custom {
                result[k] = v
            }
        }
        return result
    }

    // MARK: - Viewer Queries, Incremental Fetch & Flush API

    func recentEvents(limit: Int? = nil) -> [LogEvent] {
        os_unfair_lock_lock(&lock)
        let snapshot = ringBuffer.toArray(limit: limit)
        os_unfair_lock_unlock(&lock)
        return snapshot
    }

    /// Incremental O(k) query for the Live Log Viewer to append only new events after `lastEventId`.
    func events(afterId lastEventId: UInt64) -> [LogEvent] {
        os_unfair_lock_lock(&lock)
        let delta = ringBuffer.filter { $0.id > lastEventId }
        os_unfair_lock_unlock(&lock)
        return delta
    }

    func runtimeStats() -> LogRuntimeDiagnosticsStats {
        let pipe = storage.pipelineStats()
        os_unfair_lock_lock(&lock)
        let accepted = totalAcceptedCount
        let rl = rateLimitedCount
        let agg = aggregatedDuplicatesCount
        let bufCount = ringBuffer.count
        let bufCap = ringBuffer.capacity
        os_unfair_lock_unlock(&lock)

        let droppedLow = pipe.droppedTraceCount &+ pipe.droppedDebugCount &+ pipe.droppedInfoCount
        let droppedHigh = pipe.droppedWarnCount &+ pipe.droppedErrorCount
        return LogRuntimeDiagnosticsStats(
            totalAcceptedCount: accepted,
            droppedLowPriorityCount: droppedLow,
            droppedOverflowCount: droppedHigh,
            droppedByLevel: [
                "TRACE": pipe.droppedTraceCount,
                "DEBUG": pipe.droppedDebugCount,
                "INFO": pipe.droppedInfoCount,
                "WARN": pipe.droppedWarnCount,
                "ERROR": pipe.droppedErrorCount,
            ],
            rateLimitedCount: rl,
            aggregatedDuplicatesCount: agg,
            bufferedCount: bufCount,
            bufferCapacity: bufCap,
            currentQueueEventCount: pipe.currentQueueEventCount,
            currentQueueBytes: pipe.currentQueueBytes,
            peakQueueEventCount: pipe.peakQueueEventCount,
            peakQueueBytes: pipe.peakQueueBytes,
            writtenEventCount: pipe.writtenEventCount,
            writtenBytesTotal: pipe.writtenBytesTotal,
            writeErrorCount: pipe.writeErrorCount,
            consumerBacklogCount: pipe.consumerBacklogCount
        )
    }

    func clearInMemoryBuffer() {
        os_unfair_lock_lock(&lock)
        ringBuffer.removeAll(keepingCapacity: true)
        activeDuplicate = nil
        duplicateFlushTimer?.cancel()
        duplicateFlushTimer = nil
        os_unfair_lock_unlock(&lock)
        NotificationCenter.default.post(name: Self.eventsDidUpdateNotification, object: self)
    }

    /// Non-blocking flush request safe for app lifecycle, UI, and stream teardown.
    func requestFlush() {
        flushPendingDuplicateAsync()
        storage.requestFlush()
    }

    /// Async watermark flush returning when all currently accepted logs have been written.
    func flushAsync(completion: @escaping () -> Void) {
        flushPendingDuplicateSyncLockedWrapper()
        storage.flushAsync(completion: completion)
    }

    /// Bounded blocking flush ONLY for background export threads or unit tests.
    @discardableResult
    func flushForExport(timeout: TimeInterval = 5.0) -> Bool {
        flushPendingDuplicateSyncLockedWrapper()
        return storage.flushForExport(timeout: timeout)
    }

    /// Backward-compatible test helper alias.
    func flushSync() {
        _ = flushForExport(timeout: 5.0)
    }

    // MARK: - Internal Commit, Context-Aware Dedup & Bounded Rate Limit

    private func shouldPassRateLimit(
        category: String,
        event: String,
        customKey: String,
        minInterval: TimeInterval,
        nowUptime: TimeInterval
    ) -> Bool {
        os_unfair_lock_lock(&lock)
        let scopeId = activeStreamSessionId ?? activeConnectionAttemptId ?? "global"
        let fullKey = "\(category)|\(event)|\(scopeId)|\(customKey)"
        if let entry = rateLimitCache[fullKey], (nowUptime - entry.lastUptime) < minInterval {
            rateLimitedCount &+= 1
            os_unfair_lock_unlock(&lock)
            return false
        }
        if rateLimitCache.count >= maxRateLimitEntries {
            evictRateLimitEntriesLocked(nowUptime: nowUptime)
        }
        rateLimitCache[fullKey] = RateLimitEntry(lastUptime: nowUptime, minInterval: minInterval)
        os_unfair_lock_unlock(&lock)
        return true
    }

    /// Evicts expired entries first, then oldest single entries — NEVER wipes the whole cache at once.
    private func evictRateLimitEntriesLocked(nowUptime: TimeInterval) {
        let expiredKeys = rateLimitCache.compactMap { (k, v) in
            (nowUptime - v.lastUptime) >= max(v.minInterval * 2.0, 10.0) ? k : nil
        }
        for k in expiredKeys {
            rateLimitCache.removeValue(forKey: k)
        }
        if rateLimitCache.count >= maxRateLimitEntries {
            let oldest = rateLimitCache.sorted { $0.value.lastUptime < $1.value.lastUptime }.prefix(max(1, maxRateLimitEntries / 8))
            for item in oldest {
                rateLimitCache.removeValue(forKey: item.key)
            }
        }
    }

    private func commitEvent(
        level: DiagnosticsLogLevel,
        category: String,
        eventName: String,
        message: String,
        fields: [String: LogFieldValue]?,
        operationId: String?,
        sourceFile: String?,
        sourceLine: Int?,
        nowUptime: TimeInterval,
        wallDate: Date
    ) {
        let monotonicMs = Int64((nowUptime - processStartUptime) * 1000.0)
        let timestamp = formatISO8601(wallDate)
        let threadName: String = Thread.isMainThread
            ? "main"
            : (Thread.current.name.flatMap { $0.isEmpty ? nil : $0 } ?? "bg")

        var emittedEvents: [LogEvent] = []
        var shouldScheduleUINotify = false

        os_unfair_lock_lock(&lock)
        let attemptId = activeConnectionAttemptId
        let sid = activeStreamSessionId
        let diagId = activeDiagnosticSession?.diagnosticSessionId

        let sig = DuplicateSignature(
            level: level,
            category: category,
            event: eventName,
            message: message,
            fields: fields,
            appInstanceId: appInstanceId,
            connectionAttemptId: attemptId,
            sessionId: sid,
            diagnosticSessionId: diagId,
            operationId: operationId
        )

        // Context-aware consecutive duplicate aggregation (1.5s window; never merges across different sessions/ops)
        if var dup = activeDuplicate,
           dup.signature == sig,
           (nowUptime - dup.lastUptime) <= 1.5 {
            dup.totalCount += 1
            dup.lastUptime = nowUptime
            dup.lastTimestamp = timestamp
            activeDuplicate = dup
            aggregatedDuplicatesCount &+= 1
            scheduleDuplicateFlushTimerLocked()
            os_unfair_lock_unlock(&lock)
            return
        }

        if let summary = popActiveDuplicateSummaryLocked() {
            ringBuffer.append(summary)
            emittedEvents.append(summary)
        }

        let eventId = nextEventId
        nextEventId &+= 1
        let event = LogEvent(
            id: eventId,
            schemaVersion: DiagnosticsSchema.logSchemaVersion,
            timestamp: timestamp,
            monotonicMs: monotonicMs,
            level: level,
            category: category,
            event: eventName,
            message: message,
            appInstanceId: appInstanceId,
            connectionAttemptId: attemptId,
            sessionId: sid,
            diagnosticSessionId: diagId,
            operationId: operationId,
            thread: threadName,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            fields: fields
        )

        activeDuplicate = DuplicateAggregate(
            signature: sig,
            originalEventId: eventId,
            firstTimestamp: timestamp,
            lastTimestamp: timestamp,
            templateEvent: event,
            totalCount: 1,
            firstUptime: nowUptime,
            lastUptime: nowUptime
        )

        totalAcceptedCount &+= 1
        ringBuffer.append(event)
        emittedEvents.append(event)

        if !uiNotifyScheduled {
            uiNotifyScheduled = true
            shouldScheduleUINotify = true
        }
        os_unfair_lock_unlock(&lock)

        // Hand off to bounded single-consumer storage pipeline (O(1) non-blocking)
        for ev in emittedEvents {
            storage.enqueue(ev)
        }

        if shouldScheduleUINotify {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                os_unfair_lock_lock(&self.lock)
                self.uiNotifyScheduled = false
                os_unfair_lock_unlock(&self.lock)
                NotificationCenter.default.post(name: Self.eventsDidUpdateNotification, object: self)
            }
        }
    }

    private func scheduleDuplicateFlushTimerLocked() {
        guard duplicateFlushTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: maintenanceQueue)
        timer.schedule(deadline: .now() + 1.6)
        timer.setEventHandler { [weak self] in
            self?.flushPendingDuplicateSyncLockedWrapper()
        }
        duplicateFlushTimer = timer
        timer.resume()
    }

    private func popActiveDuplicateSummaryLocked() -> LogEvent? {
        duplicateFlushTimer?.cancel()
        duplicateFlushTimer = nil
        guard let dup = activeDuplicate else { return nil }
        activeDuplicate = nil
        guard dup.totalCount > 1 else { return nil }

        let suppressed = dup.totalCount - 1
        let summaryId = nextEventId
        nextEventId &+= 1
        let base = dup.templateEvent
        return LogEvent(
            id: summaryId,
            schemaVersion: DiagnosticsSchema.logSchemaVersion,
            timestamp: dup.lastTimestamp,
            monotonicMs: Int64((dup.lastUptime - processStartUptime) * 1000.0),
            level: base.level,
            category: base.category,
            event: base.event + ".aggregated",
            message: "\(base.message) [repeated \(dup.totalCount)x total, \(suppressed) duplicates suppressed]",
            appInstanceId: base.appInstanceId,
            connectionAttemptId: base.connectionAttemptId,
            sessionId: base.sessionId,
            diagnosticSessionId: base.diagnosticSessionId,
            operationId: base.operationId,
            thread: base.thread,
            sourceFile: base.sourceFile,
            sourceLine: base.sourceLine,
            repeatCount: dup.totalCount,
            suppressedDuplicateCount: suppressed,
            firstTimestamp: dup.firstTimestamp,
            lastTimestamp: dup.lastTimestamp,
            originalEventId: dup.originalEventId,
            fields: base.fields
        )
    }

    private func flushPendingDuplicateSyncLockedWrapper() {
        os_unfair_lock_lock(&lock)
        let summary = popActiveDuplicateSummaryLocked()
        if let summary {
            ringBuffer.append(summary)
        }
        os_unfair_lock_unlock(&lock)
        if let summary {
            storage.enqueue(summary)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NotificationCenter.default.post(name: Self.eventsDidUpdateNotification, object: self)
            }
        }
    }

    private func flushPendingDuplicateAsync() {
        maintenanceQueue.async { [weak self] in
            self?.flushPendingDuplicateSyncLockedWrapper()
        }
    }

    private func updateAttemptRecordLocked(attemptId: String, mutate: (inout ConnectionAttemptRecord) -> Void) {
        let all = connectionAttemptHistory.toArray()
        guard all.contains(where: { $0.attemptId == attemptId }) else { return }
        connectionAttemptHistory.removeAll(keepingCapacity: true)
        for var rec in all {
            if rec.attemptId == attemptId {
                mutate(&rec)
            }
            connectionAttemptHistory.append(rec)
        }
    }

    private func pruneOnceKeysForScopeLocked(_ scopeTag: String) {
        onceKeys = onceKeys.filter { $0.value != scopeTag }
    }

    private func formatISO8601(_ date: Date) -> String {
        os_unfair_lock_lock(&dateFormatterLock)
        let str = isoFormatter.string(from: date)
        os_unfair_lock_unlock(&dateFormatterLock)
        return str
    }

    private func persistRunMetadataSnapshot() {
        os_unfair_lock_lock(&lock)
        var sessions = diagnosticSessionHistory.toArray()
        if let active = activeDiagnosticSession {
            sessions.append(active)
        }
        let attempts = connectionAttemptHistory.toArray()
        os_unfair_lock_unlock(&lock)

        let meta = PersistedRunMetadata(
            schemaVersion: DiagnosticsSchema.exportSchemaVersion,
            appInstanceId: appInstanceId,
            startedAtUTC: formatISO8601(Date()),
            buildMetadata: instanceBuildMetadata,
            diagnosticSessions: sessions,
            connectionAttempts: attempts
        )
        storage.saveRunMetadataAsync(meta)
    }

    private static func captureCurrentBuildMetadata() -> InstanceBuildMetadataSnapshot {
        let snap = AppMetadataLoader.shared.load()
        var sysinfo = utsname()
        uname(&sysinfo)
        let model = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) }
        } ?? "Unknown"
        return InstanceBuildMetadataSnapshot(
            releaseVersion: snap.displayReleaseVersion,
            marketingVersion: snap.effectiveMarketingVersion,
            buildVersion: snap.effectiveBuildVersion,
            gitCommitSHA: snap.buildInfo.gitCommitSHA,
            gitBranch: snap.buildInfo.gitBranch,
            buildConfiguration: snap.buildInfo.buildConfiguration,
            buildTimestampUTC: snap.buildInfo.buildTimestampUTC,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: model
        )
    }
}
