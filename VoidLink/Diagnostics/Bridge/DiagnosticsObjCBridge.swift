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

    static func sanitizeURL(_ urlString: String) -> String {
        PrivacyRedactor.sanitizeURLString(urlString, salt: AppLogger.shared.appInstanceId)
    }

    static func anonymizeHost(_ value: String) -> String {
        PrivacyRedactor.anonymizeIdentifier(value, prefix: "host", salt: AppLogger.shared.appInstanceId)
    }

    static func anonymizeMAC(_ value: String) -> String {
        PrivacyRedactor.anonymizeIdentifier(value, prefix: "mac", salt: AppLogger.shared.appInstanceId)
    }

    @discardableResult
    static func beginStreamSession(hostIdentifier: String?, appName: String?) -> String {
        let sid = AppLogger.shared.beginStreamSession(hostIdentifier: hostIdentifier, appName: appName)
        DiagnosticsMetricsCollector.shared.beginSession(sessionId: sid)
        return sid
    }

    static func endStreamSession(reason: String) {
        DiagnosticsMetricsCollector.shared.endSession()
        AppLogger.shared.endStreamSession(reason: reason)
    }

    static func flushLogs() {
        AppLogger.shared.flushSync()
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
