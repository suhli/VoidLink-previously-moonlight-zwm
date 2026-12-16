//
//  DiagnosticsMetrics.swift
//  VoidLink
//
//  O(1) circular-buffered time-series performance metrics separated from event logs,
//  strictly tagged with appInstanceId, connectionAttemptId, streamSessionId, and
//  diagnosticSessionId so exports filter metrics identically to logs.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import MachO
import os

struct NetworkMetricSample: Equatable {
    let timestamp: String
    let date: Date
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String
    let diagnosticSessionId: String?
    let avgBitrateMbps: Double
    let peakBitrateMbps: Double
    let rttMs: Double
    let rttVarianceMs: Double
    let networkDropRatio: Double
}

struct VideoMetricSample: Equatable {
    let timestamp: String
    let date: Date
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String
    let diagnosticSessionId: String?
    let receivedFps: Double
    let renderedFps: Double
    let interpolatedFps: Double
    let decodeAvgMs: Double
    let frameQueueAvg: Double
    let pacingDropRatio: Double
    let thermalState: String
    let memoryFootprintMB: Double
}

struct AudioMetricSample: Equatable {
    let timestamp: String
    let date: Date
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String
    let diagnosticSessionId: String?
    let queueFrames: Int
    let underrunCount: Int
    let errorCount: Int
}

struct InputMetricSample: Equatable {
    let timestamp: String
    let date: Date
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String
    let diagnosticSessionId: String?
    let touchEventsPerSec: Int
    let joystickUpdatesPerSec: Int
    let processingAvgMs: Double
}

struct DiagnosticsMetricsSummary: Codable, Equatable {
    let networkSampleCount: Int
    let videoSampleCount: Int
    let audioSampleCount: Int
    let inputSampleCount: Int
    let latestRenderedFps: Double?
    let latestAvgBitrateMbps: Double?
    let latestRttMs: Double?
    let latestMemoryFootprintMB: Double?
    let latestThermalState: String
}

/// Thread-safe, bounded time-series metrics collector using O(1) CircularBuffer storage.
/// Injectable `logger` allows completely isolated unit tests without touching global state.
final class DiagnosticsMetricsCollector {
    static let shared = DiagnosticsMetricsCollector(logger: .shared)

    private weak var logger: AppLogger?
    private var lock = os_unfair_lock_s()
    private let maxSamplesPerSeries: Int

    private var networkSamples: CircularBuffer<NetworkMetricSample>
    private var videoSamples: CircularBuffer<VideoMetricSample>
    private var audioSamples: CircularBuffer<AudioMetricSample>
    private var inputSamples: CircularBuffer<InputMetricSample>

    private var activeSessionId: String = "none"
    private var lastStreamSampleUptime: TimeInterval = 0
    private var lastAudioSampleUptime: TimeInterval = 0
    private var lastInputSampleUptime: TimeInterval = 0

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(logger: AppLogger = .shared, maxSamplesPerSeries: Int = 1800) {
        self.logger = logger
        self.maxSamplesPerSeries = max(16, maxSamplesPerSeries)
        self.networkSamples = CircularBuffer(capacity: self.maxSamplesPerSeries)
        self.videoSamples = CircularBuffer(capacity: self.maxSamplesPerSeries)
        self.audioSamples = CircularBuffer(capacity: self.maxSamplesPerSeries)
        self.inputSamples = CircularBuffer(capacity: self.maxSamplesPerSeries)
    }

    func beginSession(sessionId: String) {
        os_unfair_lock_lock(&lock)
        activeSessionId = sessionId
        lastStreamSampleUptime = 0
        lastAudioSampleUptime = 0
        lastInputSampleUptime = 0
        os_unfair_lock_unlock(&lock)
    }

    func endSession() {
        os_unfair_lock_lock(&lock)
        activeSessionId = "none"
        os_unfair_lock_unlock(&lock)
    }

    func clearAll() {
        os_unfair_lock_lock(&lock)
        networkSamples.removeAll(keepingCapacity: true)
        videoSamples.removeAll(keepingCapacity: true)
        audioSamples.removeAll(keepingCapacity: true)
        inputSamples.removeAll(keepingCapacity: true)
        os_unfair_lock_unlock(&lock)
    }

    func recordStreamStatsSample(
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
        frameQueueAvg: Double,
        force: Bool = false
    ) {
        let logInstance = logger ?? AppLogger.shared
        let config = logInstance.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let minPeriod = config.metricsSampleIntervalSeconds
        let nowDate = Date()
        let sessionInfo = logInstance.currentSessionInfo()

        os_unfair_lock_lock(&lock)
        if !force && (nowUptime - lastStreamSampleUptime) < minPeriod {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastStreamSampleUptime = nowUptime
        let sid = sessionInfo.activeStreamSessionId ?? activeSessionId
        let attId = sessionInfo.activeConnectionAttemptId
        let diagId = sessionInfo.diagnosticSessionId
        let ts = isoFormatter.string(from: nowDate)
        let thermal = Self.thermalLabel(ProcessInfo.processInfo.thermalState)
        let memMB = Self.currentMemoryFootprintMB()

        networkSamples.append(NetworkMetricSample(
            timestamp: ts,
            date: nowDate,
            appInstanceId: logInstance.appInstanceId,
            connectionAttemptId: attId,
            sessionId: sid,
            diagnosticSessionId: diagId,
            avgBitrateMbps: avgBitrateMbps,
            peakBitrateMbps: peakBitrateMbps,
            rttMs: rttMs,
            rttVarianceMs: rttVarianceMs,
            networkDropRatio: networkDropRatio
        ))
        videoSamples.append(VideoMetricSample(
            timestamp: ts,
            date: nowDate,
            appInstanceId: logInstance.appInstanceId,
            connectionAttemptId: attId,
            sessionId: sid,
            diagnosticSessionId: diagId,
            receivedFps: receivedFps,
            renderedFps: renderedFps,
            interpolatedFps: interpolatedFps,
            decodeAvgMs: decodeAvgMs,
            frameQueueAvg: frameQueueAvg,
            pacingDropRatio: pacingDropRatio,
            thermalState: thermal,
            memoryFootprintMB: memMB
        ))
        os_unfair_lock_unlock(&lock)
    }

    func recordAudioSample(queueFrames: Int, underrunCount: Int, errorCount: Int, force: Bool = false) {
        let logInstance = logger ?? AppLogger.shared
        let config = logInstance.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()
        let sessionInfo = logInstance.currentSessionInfo()

        os_unfair_lock_lock(&lock)
        if !force && (nowUptime - lastAudioSampleUptime) < config.metricsSampleIntervalSeconds {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastAudioSampleUptime = nowUptime
        let sample = AudioMetricSample(
            timestamp: isoFormatter.string(from: nowDate),
            date: nowDate,
            appInstanceId: logInstance.appInstanceId,
            connectionAttemptId: sessionInfo.activeConnectionAttemptId,
            sessionId: sessionInfo.activeStreamSessionId ?? activeSessionId,
            diagnosticSessionId: sessionInfo.diagnosticSessionId,
            queueFrames: queueFrames,
            underrunCount: underrunCount,
            errorCount: errorCount
        )
        audioSamples.append(sample)
        os_unfair_lock_unlock(&lock)
    }

    func recordInputSample(touchEventsPerSec: Int, joystickUpdatesPerSec: Int, processingAvgMs: Double, force: Bool = false) {
        let logInstance = logger ?? AppLogger.shared
        let config = logInstance.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()
        let sessionInfo = logInstance.currentSessionInfo()

        os_unfair_lock_lock(&lock)
        if !force && (nowUptime - lastInputSampleUptime) < config.metricsSampleIntervalSeconds {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastInputSampleUptime = nowUptime
        let sample = InputMetricSample(
            timestamp: isoFormatter.string(from: nowDate),
            date: nowDate,
            appInstanceId: logInstance.appInstanceId,
            connectionAttemptId: sessionInfo.activeConnectionAttemptId,
            sessionId: sessionInfo.activeStreamSessionId ?? activeSessionId,
            diagnosticSessionId: sessionInfo.diagnosticSessionId,
            touchEventsPerSec: touchEventsPerSec,
            joystickUpdatesPerSec: joystickUpdatesPerSec,
            processingAvgMs: processingAvgMs
        )
        inputSamples.append(sample)
        os_unfair_lock_unlock(&lock)
    }

    /// Exports metrics summary & CSV files strictly filtered by the provided scope predicate.
    func exportScopedMetrics(
        matches: (String, String?, String, String?, Date) -> Bool
    ) -> (summary: DiagnosticsMetricsSummary, csvFiles: [String: String]) {
        os_unfair_lock_lock(&lock)
        let net = networkSamples.filter { matches($0.appInstanceId, $0.connectionAttemptId, $0.sessionId, $0.diagnosticSessionId, $0.date) }
        let vid = videoSamples.filter { matches($0.appInstanceId, $0.connectionAttemptId, $0.sessionId, $0.diagnosticSessionId, $0.date) }
        let aud = audioSamples.filter { matches($0.appInstanceId, $0.connectionAttemptId, $0.sessionId, $0.diagnosticSessionId, $0.date) }
        let inp = inputSamples.filter { matches($0.appInstanceId, $0.connectionAttemptId, $0.sessionId, $0.diagnosticSessionId, $0.date) }
        os_unfair_lock_unlock(&lock)

        let summary = DiagnosticsMetricsSummary(
            networkSampleCount: net.count,
            videoSampleCount: vid.count,
            audioSampleCount: aud.count,
            inputSampleCount: inp.count,
            latestRenderedFps: vid.last?.renderedFps,
            latestAvgBitrateMbps: net.last?.avgBitrateMbps,
            latestRttMs: net.last?.rttMs,
            latestMemoryFootprintMB: vid.last?.memoryFootprintMB ?? Self.currentMemoryFootprintMB(),
            latestThermalState: vid.last?.thermalState ?? Self.thermalLabel(ProcessInfo.processInfo.thermalState)
        )

        var files: [String: String] = [:]
        if !net.isEmpty {
            var lines = ["timestamp,attempt_id,session_id,diagnostic_session_id,avg_bitrate_mbps,peak_bitrate_mbps,rtt_ms,rtt_variance_ms,network_drop_ratio"]
            lines.reserveCapacity(net.count + 1)
            for s in net {
                lines.append(String(
                    format: "%@,%@,%@,%@,%.3f,%.3f,%.2f,%.2f,%.4f",
                    s.timestamp, s.connectionAttemptId ?? "", s.sessionId, s.diagnosticSessionId ?? "",
                    s.avgBitrateMbps, s.peakBitrateMbps, s.rttMs, s.rttVarianceMs, s.networkDropRatio
                ))
            }
            files["network.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !vid.isEmpty {
            var lines = ["timestamp,attempt_id,session_id,diagnostic_session_id,received_fps,rendered_fps,interpolated_fps,decode_avg_ms,frame_queue_avg,pacing_drop_ratio,thermal_state,memory_mb"]
            lines.reserveCapacity(vid.count + 1)
            for s in vid {
                lines.append(String(
                    format: "%@,%@,%@,%@,%.2f,%.2f,%.2f,%.3f,%.2f,%.4f,%@,%.2f",
                    s.timestamp, s.connectionAttemptId ?? "", s.sessionId, s.diagnosticSessionId ?? "",
                    s.receivedFps, s.renderedFps, s.interpolatedFps, s.decodeAvgMs, s.frameQueueAvg,
                    s.pacingDropRatio, s.thermalState, s.memoryFootprintMB
                ))
            }
            files["video.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !aud.isEmpty {
            var lines = ["timestamp,attempt_id,session_id,diagnostic_session_id,queue_frames,underrun_count,error_count"]
            lines.reserveCapacity(aud.count + 1)
            for s in aud {
                lines.append("\(s.timestamp),\(s.connectionAttemptId ?? ""),\(s.sessionId),\(s.diagnosticSessionId ?? ""),\(s.queueFrames),\(s.underrunCount),\(s.errorCount)")
            }
            files["audio.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !inp.isEmpty {
            var lines = ["timestamp,attempt_id,session_id,diagnostic_session_id,touch_events_per_sec,joystick_updates_per_sec,processing_avg_ms"]
            lines.reserveCapacity(inp.count + 1)
            for s in inp {
                lines.append(String(
                    format: "%@,%@,%@,%@,%d,%d,%.3f",
                    s.timestamp, s.connectionAttemptId ?? "", s.sessionId, s.diagnosticSessionId ?? "",
                    s.touchEventsPerSec, s.joystickUpdatesPerSec, s.processingAvgMs
                ))
            }
            files["input.csv"] = lines.joined(separator: "\n") + "\n"
        }
        return (summary, files)
    }

    func summary() -> DiagnosticsMetricsSummary {
        exportScopedMetrics { _, _, _, _, _ in true }.summary
    }

    func exportCSVFiles() -> [String: String] {
        exportScopedMetrics { _, _, _, _, _ in true }.csvFiles
    }

    static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0.0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
