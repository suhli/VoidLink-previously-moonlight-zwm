//
//  AppLogger.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

struct LogRuntimeDiagnosticsStats: Equatable {
    let totalAcceptedCount: UInt64
    let droppedLowPriorityCount: UInt64
    let droppedOverflowCount: UInt64
    let rateLimitedCount: UInt64
    let aggregatedDuplicatesCount: UInt64
    let bufferedCount: Int
    let bufferCapacity: Int
}

struct DiagnosticSessionInfo: Codable, Equatable {
    let appInstanceId: String
    let activeStreamSessionId: String?
    let diagnosticSessionId: String?
    let diagnosticSessionStartedAt: String?
    let initialStateSnapshot: [String: String]
}

/// Unified, thread-safe, UIKit-free application logger & diagnostic coordinator.
///
/// Key performance guarantees:
/// - Fast-path level/category check executes BEFORE `@autoclosure` message or field evaluation.
/// - Bounded pending queue drops low-priority events when saturated instead of blocking callers.
/// - Async batch disk persistence via `LogStorageManager` never blocks real-time audio/video/network threads.
/// - Re-entrancy guard prevents recursive logging if the storage/bridge subsystem reports an error.
final class AppLogger {
    static let shared = AppLogger()

    static let eventsDidUpdateNotification = Notification.Name("VLAppLoggerEventsDidUpdateNotification")
    static let markersDidUpdateNotification = Notification.Name("VLAppLoggerMarkersDidUpdateNotification")

    let appInstanceId: String
    let configurationStore: LogConfigurationStore
    let storage: LogStorageManager

    private let processStartUptime: TimeInterval
    private let privacySalt: String

    // Bounded in-memory ring buffer for live viewer & instant diagnostics
    private let ringBufferCapacity: Int
    private var ringBuffer: [LogEvent] = []
    private var nextEventId: UInt64 = 1

    // Bounded pending queue for async batched disk writes
    private let maxPendingBatchSize: Int
    private var pendingDiskBatch: [LogEvent] = []
    private var diskFlushScheduled = false
    private let dispatchQueue = DispatchQueue(label: "com.voidlink.diagnostics.logger.worker", qos: .utility)

    // Lightweight rate limiter, LogOnce tracker, and duplicate aggregator
    private var rateLimitTimestamps: [String: TimeInterval] = [:]
    private var onceKeys: Set<String> = []
    private struct DuplicateAggregate {
        var templateEvent: LogEvent
        var count: Int
        var firstUptime: TimeInterval
        var lastUptime: TimeInterval
    }
    private var activeDuplicate: DuplicateAggregate?

    // Counters
    private var totalAcceptedCount: UInt64 = 0
    private var droppedLowPriorityCount: UInt64 = 0
    private var droppedOverflowCount: UInt64 = 0
    private var rateLimitedCount: UInt64 = 0
    private var aggregatedDuplicatesCount: UInt64 = 0

    // Session & diagnostic context
    private var activeStreamSessionId: String?
    private var streamSessionCounter: UInt64 = 0
    private var diagnosticSessionId: String?
    private var diagnosticSessionStartedAt: String?
    private var initialStateSnapshot: [String: String] = [:]
    private var markers: [DiagnosticMarker] = []
    private var stateSnapshotProvider: (() -> [String: String])?

    // Lock for O(1) memory-only mutations (never held during disk I/O or UI notifications)
    private var lock = os_unfair_lock_s()
    private var uiNotifyScheduled = false
    private let recursionThreadKey = "com.voidlink.diagnostics.inLogger"

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(
        storageDirectory: URL? = nil,
        retentionPolicy: LogRetentionPolicy = .default,
        ringBufferCapacity: Int = 2000,
        maxPendingBatchSize: Int = 1024
    ) {
        let instanceId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        self.appInstanceId = instanceId
        self.privacySalt = instanceId
        self.processStartUptime = ProcessInfo.processInfo.systemUptime
        self.ringBufferCapacity = max(64, ringBufferCapacity)
        self.maxPendingBatchSize = max(64, maxPendingBatchSize)
        self.configurationStore = LogConfigurationStore()
        self.storage = LogStorageManager(rootDirectory: storageDirectory, policy: retentionPolicy, appInstanceId: instanceId)
        self.ringBuffer.reserveCapacity(min(512, self.ringBufferCapacity))
        self.pendingDiskBatch.reserveCapacity(min(256, self.maxPendingBatchSize))

        self.configurationStore.onMinimumLevelChanged = { [weak self] newMin in
            guard let self else { return }
            if self === AppLogger.shared {
                vl_log_set_fast_min_level(newMin.rawValue)
            }
        }
        self.configurationStore.onAutoExpired = { [weak self] in
            self?.info(.diagnostics, event: "diagnostics.temporary.expired", "Temporary diagnostics automatically disabled")
        }
        if self === AppLogger.shared {
            vl_log_set_fast_min_level(self.configurationStore.snapshot.minimumEffectiveLevel.rawValue)
        }
    }

    // MARK: - Fast-Path Enabled Check

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, category: LogCategory) -> Bool {
        configurationStore.isEnabled(level: level, category: category.rawValue)
    }

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, categoryRaw: String) -> Bool {
        configurationStore.isEnabled(level: level, category: categoryRaw)
    }

    // MARK: - Unified Swift Logging API (Lazy @autoclosure Evaluation)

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
        log(.trace, category: category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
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
        log(.debug, category: category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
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
        log(.info, category: category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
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
        log(.warn, category: category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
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
        log(.error, category: category, event: event, message(), fields: fields(), operationId: operationId, rateLimitKey: rateLimitKey, minInterval: minInterval, file: file, line: line)
    }

    func logOnce(
        _ level: DiagnosticsLogLevel,
        category: LogCategory,
        onceKey: String,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        guard isEnabled(level: level, category: category) else { return }
        os_unfair_lock_lock(&lock)
        let inserted = onceKeys.insert(onceKey).inserted
        os_unfair_lock_unlock(&lock)
        guard inserted else { return }
        log(level, category: category, event: event, message(), fields: fields(), file: file, line: line)
    }

    func log(
        _ level: DiagnosticsLogLevel,
        category: LogCategory,
        event: String,
        _ message: @autoclosure () -> String,
        fields: @autoclosure () -> [String: LogFieldValue] = [:],
        operationId: String? = nil,
        rateLimitKey: String? = nil,
        minInterval: TimeInterval = 0,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        let config = configurationStore.snapshot
        guard config.isEnabled(level: level, category: category.rawValue) else { return }

        // Prevent recursive logging on the same thread
        let threadDict = Thread.current.threadDictionary
        if (threadDict[recursionThreadKey] as? Bool) == true { return }
        threadDict[recursionThreadKey] = true
        defer { threadDict.removeObject(forKey: recursionThreadKey) }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let effectiveMinInterval: TimeInterval
        if minInterval > 0 {
            effectiveMinInterval = minInterval
        } else if level == .trace && rateLimitKey != nil {
            effectiveMinInterval = TimeInterval(config.traceSamplingIntervalMs) / 1000.0
        } else {
            effectiveMinInterval = 0
        }

        if let rateLimitKey, effectiveMinInterval > 0 {
            os_unfair_lock_lock(&lock)
            if let last = rateLimitTimestamps[rateLimitKey], (nowUptime - last) < effectiveMinInterval {
                rateLimitedCount &+= 1
                os_unfair_lock_unlock(&lock)
                return
            }
            rateLimitTimestamps[rateLimitKey] = nowUptime
            if rateLimitTimestamps.count > 512 {
                rateLimitTimestamps.removeAll(keepingCapacity: true)
            }
            os_unfair_lock_unlock(&lock)
        }

        // Evaluate lazy message and fields only after level & rate-limit pass
        let redactedMessage = PrivacyRedactor.redactMessage(message(), salt: privacySalt)
        let rawFields = fields()
        let redactedFields = rawFields.isEmpty ? nil : PrivacyRedactor.redactFields(rawFields, salt: privacySalt)
        let includeSourceLocation = config.detailedDiagnosticsEnabled || level >= .warn
        let sourceFile = includeSourceLocation ? String(describing: file) : nil
        let sourceLine = includeSourceLocation ? Int(line) : nil

        commitEvent(
            level: level,
            category: category.rawValue,
            eventName: event,
            message: redactedMessage,
            fields: redactedFields,
            operationId: operationId,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            nowUptime: nowUptime
        )
    }

    /// Entry point for Objective-C / C / C++ / future Rust C ABI bridge (already checked fast-path filter).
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
        let config = configurationStore.snapshot
        guard config.isEnabled(level: level, category: category) else { return }

        let threadDict = Thread.current.threadDictionary
        if (threadDict[recursionThreadKey] as? Bool) == true { return }
        threadDict[recursionThreadKey] = true
        defer { threadDict.removeObject(forKey: recursionThreadKey) }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let rateLimitKey, minInterval > 0 {
            os_unfair_lock_lock(&lock)
            if let last = rateLimitTimestamps[rateLimitKey], (nowUptime - last) < minInterval {
                rateLimitedCount &+= 1
                os_unfair_lock_unlock(&lock)
                return
            }
            rateLimitTimestamps[rateLimitKey] = nowUptime
            os_unfair_lock_unlock(&lock)
        }

        let redactedMessage = PrivacyRedactor.redactMessage(message, salt: privacySalt)
        let redactedFields = fields.map { PrivacyRedactor.redactFields($0, salt: privacySalt) }
        commitEvent(
            level: level,
            category: category.lowercased(),
            eventName: event,
            message: redactedMessage,
            fields: (redactedFields?.isEmpty ?? true) ? nil : redactedFields,
            operationId: operationId,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            nowUptime: nowUptime
        )
    }

    // MARK: - Session, Snapshot & Marker Management

    func registerStateSnapshotProvider(_ provider: @escaping () -> [String: String]) {
        os_unfair_lock_lock(&lock)
        stateSnapshotProvider = provider
        os_unfair_lock_unlock(&lock)
    }

    @discardableResult
    func beginStreamSession(hostIdentifier: String? = nil, appName: String? = nil) -> String {
        os_unfair_lock_lock(&lock)
        streamSessionCounter &+= 1
        let sid = String(format: "stream-%02llu-%@", streamSessionCounter, String(appInstanceId.prefix(4)))
        activeStreamSessionId = sid
        os_unfair_lock_unlock(&lock)

        var fields: [String: LogFieldValue] = ["session_id": .string(sid)]
        if let hostIdentifier, !hostIdentifier.isEmpty {
            fields["host"] = .string(hostIdentifier)
        }
        if let appName, !appName.isEmpty {
            fields["app_name"] = .string(appName)
        }
        info(.streamSession, event: "stream.session.started", "Stream session started", fields: fields)
        return sid
    }

    func endStreamSession(reason: String) {
        os_unfair_lock_lock(&lock)
        let endedSid = activeStreamSessionId
        activeStreamSessionId = nil
        os_unfair_lock_unlock(&lock)

        if let endedSid {
            info(.streamSession, event: "stream.session.ended", "Stream session ended", fields: [
                "session_id": .string(endedSid),
                "reason": .string(reason),
            ])
        }
        flushSync()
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
        configurationStore.enableTemporaryDiagnostics(
            durationMinutes: durationMinutes,
            globalLevel: globalLevel,
            categoryOverrides: categoryOverrides,
            enableMetrics: enableMetrics
        )

        let snapshot = captureStateSnapshot()
        let startedAt = isoFormatter.string(from: Date())
        let diagId = "diag-\(String(UUID().uuidString.prefix(8)).lowercased())"

        os_unfair_lock_lock(&lock)
        diagnosticSessionId = diagId
        diagnosticSessionStartedAt = startedAt
        initialStateSnapshot = snapshot
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.session.started", "Diagnostic recording started", fields: [
            "diagnostic_session_id": .string(diagId),
            "global_level": .string(globalLevel.name),
            "duration_minutes": .intValue(durationMinutes),
            "metrics_enabled": .bool(enableMetrics),
        ])
        addMarker(kind: "session_start", label: "Diagnostics Started", note: nil)
        return diagId
    }

    func stopDiagnosticSession() {
        addMarker(kind: "session_end", label: "Diagnostics Stopped", note: nil)
        configurationStore.disableDetailedDiagnostics()

        os_unfair_lock_lock(&lock)
        let endedId = diagnosticSessionId
        diagnosticSessionId = nil
        diagnosticSessionStartedAt = nil
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.session.stopped", "Diagnostic recording stopped", fields: [
            "diagnostic_session_id": .string(endedId ?? "none"),
        ])
        flushSync()
    }

    @discardableResult
    func addMarker(kind: String, label: String, note: String?) -> DiagnosticMarker {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let monotonicMs = Int64((nowUptime - processStartUptime) * 1000.0)
        let timestamp = isoFormatter.string(from: Date())
        let safeNote = note.map { PrivacyRedactor.redactMessage($0, salt: privacySalt) }
        let summary = captureStateSnapshot()

        os_unfair_lock_lock(&lock)
        let sid = activeStreamSessionId
        let marker = DiagnosticMarker(
            id: "mk-\(String(UUID().uuidString.prefix(8)).lowercased())",
            timestamp: timestamp,
            monotonicMs: monotonicMs,
            sessionId: sid,
            kind: kind,
            label: label,
            note: safeNote,
            summary: summary
        )
        markers.append(marker)
        if markers.count > 200 {
            markers.removeFirst(markers.count - 200)
        }
        os_unfair_lock_unlock(&lock)

        info(.diagnostics, event: "diagnostics.marker.added", "Diagnostic marker added: \(label)", fields: [
            "marker_id": .string(marker.id),
            "marker_kind": .string(kind),
        ])
        NotificationCenter.default.post(name: Self.markersDidUpdateNotification, object: nil)
        return marker
    }

    func allMarkers() -> [DiagnosticMarker] {
        os_unfair_lock_lock(&lock)
        let copy = markers
        os_unfair_lock_unlock(&lock)
        return copy
    }

    func currentSessionInfo() -> DiagnosticSessionInfo {
        os_unfair_lock_lock(&lock)
        let info = DiagnosticSessionInfo(
            appInstanceId: appInstanceId,
            activeStreamSessionId: activeStreamSessionId,
            diagnosticSessionId: diagnosticSessionId,
            diagnosticSessionStartedAt: diagnosticSessionStartedAt,
            initialStateSnapshot: initialStateSnapshot
        )
        os_unfair_lock_unlock(&lock)
        return info
    }

    func captureStateSnapshot() -> [String: String] {
        os_unfair_lock_lock(&lock)
        let provider = stateSnapshotProvider
        let sid = activeStreamSessionId
        os_unfair_lock_unlock(&lock)

        let config = configurationStore.snapshot
        var result: [String: String] = [
            "app_instance_id": appInstanceId,
            "detailed_diagnostics": config.detailedDiagnosticsEnabled ? "enabled" : "disabled",
            "global_level": config.globalLevel.name,
            "metrics_enabled": config.metricsCollectionEnabled ? "true" : "false",
            "trace_sampling_ms": "\(config.traceSamplingIntervalMs)",
            "active_stream_session": sid ?? "none",
            "thermal_state": Self.thermalStateLabel(ProcessInfo.processInfo.thermalState),
        ]
        if let extra = provider?() {
            for (k, v) in extra {
                result[k] = PrivacyRedactor.redactMessage(v, salt: privacySalt)
            }
        }
        return result
    }

    // MARK: - Live Buffer Inspection & Flushing

    func recentEvents(limit: Int? = nil) -> [LogEvent] {
        os_unfair_lock_lock(&lock)
        flushActiveDuplicateLocked(force: true)
        let snapshot: [LogEvent]
        if let limit, ringBuffer.count > limit {
            snapshot = Array(ringBuffer.suffix(limit))
        } else {
            snapshot = ringBuffer
        }
        os_unfair_lock_unlock(&lock)
        return snapshot
    }

    func runtimeStats() -> LogRuntimeDiagnosticsStats {
        os_unfair_lock_lock(&lock)
        let stats = LogRuntimeDiagnosticsStats(
            totalAcceptedCount: totalAcceptedCount,
            droppedLowPriorityCount: droppedLowPriorityCount,
            droppedOverflowCount: droppedOverflowCount,
            rateLimitedCount: rateLimitedCount,
            aggregatedDuplicatesCount: aggregatedDuplicatesCount,
            bufferedCount: ringBuffer.count,
            bufferCapacity: ringBufferCapacity
        )
        os_unfair_lock_unlock(&lock)
        return stats
    }

    func clearInMemoryBuffer() {
        os_unfair_lock_lock(&lock)
        ringBuffer.removeAll(keepingCapacity: true)
        activeDuplicate = nil
        markers.removeAll()
        os_unfair_lock_unlock(&lock)
        NotificationCenter.default.post(name: Self.eventsDidUpdateNotification, object: nil)
        NotificationCenter.default.post(name: Self.markersDidUpdateNotification, object: nil)
    }

    func flushSync() {
        os_unfair_lock_lock(&lock)
        flushActiveDuplicateLocked(force: true)
        let batch = pendingDiskBatch
        pendingDiskBatch.removeAll(keepingCapacity: true)
        diskFlushScheduled = false
        os_unfair_lock_unlock(&lock)

        if !batch.isEmpty {
            storage.appendBatch(batch)
        }
        storage.flushSync()
    }

    // MARK: - Private Core Commit, Aggregation & Throttled Batching

    private func commitEvent(
        level: DiagnosticsLogLevel,
        category: String,
        eventName: String,
        message: String,
        fields: [String: LogFieldValue]?,
        operationId: String?,
        sourceFile: String?,
        sourceLine: Int?,
        nowUptime: TimeInterval
    ) {
        let monotonicMs = Int64((nowUptime - processStartUptime) * 1000.0)
        let timestamp = isoFormatter.string(from: Date())
        let threadName: String = Thread.isMainThread ? "main" : (Thread.current.name.flatMap { $0.isEmpty ? nil : $0 } ?? "bg")

        var shouldScheduleDiskFlush = false
        var shouldScheduleUINotify = false

        os_unfair_lock_lock(&lock)

        // Coalesce identical consecutive events occurring within 1.5s to suppress storms
        if var dup = activeDuplicate,
           dup.templateEvent.level == level,
           dup.templateEvent.category == category,
           dup.templateEvent.event == eventName,
           dup.templateEvent.message == message,
           dup.templateEvent.fields == fields,
           (nowUptime - dup.lastUptime) <= 1.5,
           dup.count < 500 {
            dup.count += 1
            dup.lastUptime = nowUptime
            activeDuplicate = dup
            aggregatedDuplicatesCount &+= 1
            os_unfair_lock_unlock(&lock)
            return
        }

        flushActiveDuplicateLocked(force: true)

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
            sessionId: activeStreamSessionId,
            operationId: operationId,
            thread: threadName,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            repeatCount: nil,
            fields: fields
        )

        activeDuplicate = DuplicateAggregate(
            templateEvent: event,
            count: 1,
            firstUptime: nowUptime,
            lastUptime: nowUptime
        )

        enqueueCommittedEventLocked(event)

        if !diskFlushScheduled {
            diskFlushScheduled = true
            shouldScheduleDiskFlush = true
        }
        if !uiNotifyScheduled {
            uiNotifyScheduled = true
            shouldScheduleUINotify = true
        }

        os_unfair_lock_unlock(&lock)

        if shouldScheduleDiskFlush {
            dispatchQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.drainPendingDiskBatch()
            }
        }
        if shouldScheduleUINotify {
            // Throttle live UI refresh notifications to at most ~4 Hz
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                os_unfair_lock_lock(&self.lock)
                self.uiNotifyScheduled = false
                os_unfair_lock_unlock(&self.lock)
                NotificationCenter.default.post(name: Self.eventsDidUpdateNotification, object: nil)
            }
        }
    }

    private func flushActiveDuplicateLocked(force: Bool) {
        guard let dup = activeDuplicate else { return }
        if !force && dup.count <= 1 { return }
        activeDuplicate = nil
        guard dup.count > 1 else { return }

        let summaryId = nextEventId
        nextEventId &+= 1
        let base = dup.templateEvent
        let summaryEvent = LogEvent(
            id: summaryId,
            schemaVersion: base.schemaVersion,
            timestamp: isoFormatter.string(from: Date()),
            monotonicMs: Int64((dup.lastUptime - processStartUptime) * 1000.0),
            level: base.level,
            category: base.category,
            event: "\(base.event).aggregated",
            message: "\(base.message) (repeated \(dup.count) times)",
            appInstanceId: base.appInstanceId,
            sessionId: base.sessionId,
            operationId: base.operationId,
            thread: base.thread,
            sourceFile: base.sourceFile,
            sourceLine: base.sourceLine,
            repeatCount: dup.count,
            fields: base.fields
        )
        enqueueCommittedEventLocked(summaryEvent)
    }

    private func enqueueCommittedEventLocked(_ event: LogEvent) {
        totalAcceptedCount &+= 1

        if ringBuffer.count >= ringBufferCapacity {
            ringBuffer.removeFirst(ringBuffer.count - ringBufferCapacity + 1)
        }
        ringBuffer.append(event)

        if pendingDiskBatch.count >= maxPendingBatchSize {
            // Drop low-priority events first before evicting WARN/ERROR
            if event.level < .warn {
                droppedLowPriorityCount &+= 1
                return
            }
            if let lowIdx = pendingDiskBatch.firstIndex(where: { $0.level < .warn }) {
                pendingDiskBatch.remove(at: lowIdx)
                droppedLowPriorityCount &+= 1
            } else {
                pendingDiskBatch.removeFirst()
                droppedOverflowCount &+= 1
            }
        }
        pendingDiskBatch.append(event)
    }

    private func drainPendingDiskBatch() {
        os_unfair_lock_lock(&lock)
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let dup = activeDuplicate, (nowUptime - dup.lastUptime) > 1.5 {
            flushActiveDuplicateLocked(force: true)
        }
        let batch = pendingDiskBatch
        pendingDiskBatch.removeAll(keepingCapacity: true)
        diskFlushScheduled = false
        os_unfair_lock_unlock(&lock)

        if !batch.isEmpty {
            storage.appendBatch(batch)
        }
    }

    private static func thermalStateLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
