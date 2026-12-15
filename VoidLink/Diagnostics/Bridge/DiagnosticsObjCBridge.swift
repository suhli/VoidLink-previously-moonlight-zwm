//
//  DiagnosticsObjCBridge.swift
//  VoidLink
//
//  Objective-C / C bridge facade exposing AppLogger & DiagnosticsMetrics to ObjC/C++ callers.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

@objcMembers
final class VLDiagnosticsBridge: NSObject {

    static func isEnabled(level: Int32, category: String) -> Bool {
        guard let mapped = DiagnosticsLogLevel(rawValue: level) else { return false }
        return AppLogger.shared.isEnabled(level: mapped, categoryRaw: category)
    }

    static func emit(
        level: Int32,
        category: String,
        event: String,
        message: String,
        jsonFields: String?,
        operationId: String?,
        rateLimitKey: String?,
        minIntervalSeconds: Double,
        sourceFile: String?,
        sourceLine: Int32
    ) {
        let mapped = DiagnosticsLogLevel(rawValue: level) ?? .info
        var parsedFields: [String: LogFieldValue]? = nil
        if let jsonFields, let data = jsonFields.data(using: .utf8),
           let rawDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var dict: [String: LogFieldValue] = [:]
            for (k, v) in rawDict {
                if let b = v as? Bool { dict[k] = .bool(b) }
                else if let i = v as? Int64 { dict[k] = .int(i) }
                else if let i = v as? Int { dict[k] = .int(Int64(i)) }
                else if let d = v as? Double { dict[k] = .double(d) }
                else { dict[k] = .string(String(describing: v)) }
            }
            parsedFields = dict
        }
        AppLogger.shared.recordBridgedMessage(
            level: mapped,
            category: category,
            event: event,
            message: message,
            fields: parsedFields,
            operationId: operationId,
            rateLimitKey: rateLimitKey,
            minInterval: minIntervalSeconds,
            sourceFile: sourceFile,
            sourceLine: sourceLine > 0 ? Int(sourceLine) : nil
        )
    }

    static func emitRealtimeNumeric(
        level: Int32,
        category: String,
        event: String,
        code1: Int64,
        code2: Int64,
        valueDouble: Double
    ) {
        guard let mapped = DiagnosticsLogLevel(rawValue: level) else { return }
        AppLogger.shared.recordBridgedMessage(
            level: mapped,
            category: category,
            event: event,
            message: "RT \(event) (code1=\(code1), code2=\(code2))",
            fields: [
                "code1": .int(code1),
                "code2": .int(code2),
                "value": .double(valueDouble),
                "rt_path": .bool(true),
            ]
        )
    }

    static func sanitizeURL(_ urlString: String) -> String {
        AppLogger.shared.sanitizeURL(urlString)
    }

    static func anonymizeHost(_ value: String) -> String {
        AppLogger.shared.anonymizeHost(value)
    }

    static func anonymizeMAC(_ value: String) -> String {
        AppLogger.shared.anonymizeMAC(value)
    }

    @discardableResult
    static func beginConnectionAttempt(hostIdentifier: String?, appName: String?, transport: String) -> String {
        AppLogger.shared.beginConnectionAttempt(
            hostIdentifier: hostIdentifier,
            appName: appName,
            transport: transport
        )
    }

    static func endConnectionAttempt(_ attemptId: String?, outcome: String, reason: String?) {
        AppLogger.shared.endConnectionAttempt(attemptId, outcome: outcome, reason: reason)
    }

    @discardableResult
    static func beginStreamSession(hostIdentifier: String?, appName: String?, attemptId: String?) -> String {
        let sid = AppLogger.shared.beginStreamSession(
            hostIdentifier: hostIdentifier,
            appName: appName,
            attemptId: attemptId
        )
        DiagnosticsMetricsCollector.shared.beginSession(sessionId: sid)
        return sid
    }

    @discardableResult
    static func beginStreamSession(hostIdentifier: String?, appName: String?) -> String {
        beginStreamSession(hostIdentifier: hostIdentifier, appName: appName, attemptId: nil)
    }

    static func endStreamSession(_ sessionId: String?, reason: String) {
        DiagnosticsMetricsCollector.shared.endSession()
        AppLogger.shared.endStreamSession(sessionId, reason: reason)
    }

    static func endStreamSession(reason: String) {
        endStreamSession(nil, reason: reason)
    }

    /// Non-blocking flush request safe for app lifecycle, UI, and stream teardown.
    static func requestFlushLogs() {
        AppLogger.shared.requestFlush()
    }

    /// Asynchronous flush completion (e.g. for UIApplication background task completion).
    static func flushLogsAsync(_ completion: @escaping () -> Void) {
        AppLogger.shared.flushAsync(completion: completion)
    }

    /// Kept for backward compatibility; now non-blocking by default to prevent UI/stream stalls.
    static func flushLogs() {
        AppLogger.shared.requestFlush()
    }

    static func isMetricsCollectionEnabled() -> Bool {
        AppLogger.shared.configurationStore.snapshot.metricsCollectionEnabled
    }

    static func recordVideoAndNetworkSample(
        receivedFps: Double,
        renderedFps: Double,
        interpolatedFps: Double,
        avgBitrateMbps: Double,
        peakBitrateMbps: Double,
        rttMs: Double,
        rttVarianceMs: Double,
        networkDropRatio: Double,
        pacingDropRatio: Double,
        decodeAvgMs: Double,
        frameQueueAvg: Double
    ) {
        DiagnosticsMetricsCollector.shared.recordStreamStatsSample(
            receivedFps: receivedFps,
            renderedFps: renderedFps,
            interpolatedFps: interpolatedFps,
            avgBitrateMbps: avgBitrateMbps,
            peakBitrateMbps: peakBitrateMbps,
            rttMs: rttMs,
            rttVarianceMs: rttVarianceMs,
            networkDropRatio: networkDropRatio,
            pacingDropRatio: pacingDropRatio,
            decodeAvgMs: decodeAvgMs,
            frameQueueAvg: frameQueueAvg
        )
    }

    static func recordAudioSample(queueFrames: Int, underrunCount: Int, errorCount: Int) {
        DiagnosticsMetricsCollector.shared.recordAudioSample(
            queueFrames: queueFrames,
            underrunCount: underrunCount,
            errorCount: errorCount
        )
    }

    static func recordInputSample(touchEventsPerSec: Int, joystickUpdatesPerSec: Int, processingAvgMs: Double) {
        DiagnosticsMetricsCollector.shared.recordInputSample(
            touchEventsPerSec: touchEventsPerSec,
            joystickUpdatesPerSec: joystickUpdatesPerSec,
            processingAvgMs: processingAvgMs
        )
    }
}
