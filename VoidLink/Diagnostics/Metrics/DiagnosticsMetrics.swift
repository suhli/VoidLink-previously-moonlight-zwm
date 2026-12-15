//
//  DiagnosticsMetrics.swift
//  VoidLink
//
//  Dedicated, bounded performance metrics collector separated from text event logs.
//  Reuses StreamManager / BandwidthTracker / VideoDecoderRenderer stats on a configurable interval.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import Darwin

struct NetworkMetricSample: Equatable {
    let timestamp: String
    let sessionId: String
    let avgBitrateMbps: Double
    let peakBitrateMbps: Double
    let rttMs: Double
    let rttVarianceMs: Double
    let networkDropRatio: Double
}

struct VideoMetricSample: Equatable {
    let timestamp: String
    let sessionId: String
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
    let sessionId: String
    let queueFrames: Int
    let underrunCount: Int
    let errorCount: Int
}

struct InputMetricSample: Equatable {
    let timestamp: String
    let sessionId: String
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

/// Bounded in-memory time-series metrics store (exports to CSV in diagnostic archives).
/// Collects samples ONLY when `metricsCollectionEnabled` is active in `AppLogger.configurationStore`.
final class DiagnosticsMetricsCollector {
    static let shared = DiagnosticsMetricsCollector()

    private let maxSamplesPerSeries: Int
    private var lock = os_unfair_lock_s()

    private var activeSessionId: String = "none"
    private var lastStreamSampleUptime: TimeInterval = 0
    private var lastAudioSampleUptime: TimeInterval = 0
    private var lastInputSampleUptime: TimeInterval = 0

    private var networkSamples: [NetworkMetricSample] = []
    private var videoSamples: [VideoMetricSample] = []
    private var audioSamples: [AudioMetricSample] = []
    private var inputSamples: [InputMetricSample] = []

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(maxSamplesPerSeries: Int = 3600) {
        self.maxSamplesPerSeries = max(30, maxSamplesPerSeries)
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
        networkSamples.removeAll(keepingCapacity: false)
        videoSamples.removeAll(keepingCapacity: false)
        audioSamples.removeAll(keepingCapacity: false)
        inputSamples.removeAll(keepingCapacity: false)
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
        let config = AppLogger.shared.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let minPeriod = config.metricsSampleIntervalSeconds

        os_unfair_lock_lock(&lock)
        if !force && lastStreamSampleUptime > 0 && (now - lastStreamSampleUptime) < minPeriod {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastStreamSampleUptime = now
        let sid = activeSessionId
        os_unfair_lock_unlock(&lock)

        let ts = isoFormatter.string(from: Date())
        let thermal = Self.thermalLabel(ProcessInfo.processInfo.thermalState)
        let memMB = Self.currentMemoryFootprintMB()

        let net = NetworkMetricSample(
            timestamp: ts,
            sessionId: sid,
            avgBitrateMbps: avgBitrateMbps,
            peakBitrateMbps: peakBitrateMbps,
            rttMs: rttMs,
            rttVarianceMs: rttVarianceMs,
            networkDropRatio: networkDropRatio
        )
        let vid = VideoMetricSample(
            timestamp: ts,
            sessionId: sid,
            receivedFps: receivedFps,
            renderedFps: renderedFps,
            interpolatedFps: interpolatedFps,
            decodeAvgMs: decodeAvgMs,
            frameQueueAvg: frameQueueAvg,
            pacingDropRatio: pacingDropRatio,
            thermalState: thermal,
            memoryFootprintMB: memMB
        )

        os_unfair_lock_lock(&lock)
        appendBounded(&networkSamples, net)
        appendBounded(&videoSamples, vid)
        os_unfair_lock_unlock(&lock)
    }

    func recordAudioSample(queueFrames: Int, underrunCount: Int, errorCount: Int, force: Bool = false) {
        let config = AppLogger.shared.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime

        os_unfair_lock_lock(&lock)
        if !force && lastAudioSampleUptime > 0 && (now - lastAudioSampleUptime) < config.metricsSampleIntervalSeconds {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastAudioSampleUptime = now
        let sid = activeSessionId
        let sample = AudioMetricSample(
            timestamp: isoFormatter.string(from: Date()),
            sessionId: sid,
            queueFrames: queueFrames,
            underrunCount: underrunCount,
            errorCount: errorCount
        )
        appendBounded(&audioSamples, sample)
        os_unfair_lock_unlock(&lock)
    }

    func recordInputSample(touchEventsPerSec: Int, joystickUpdatesPerSec: Int, processingAvgMs: Double, force: Bool = false) {
        let config = AppLogger.shared.configurationStore.snapshot
        guard force || config.metricsCollectionEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime

        os_unfair_lock_lock(&lock)
        if !force && lastInputSampleUptime > 0 && (now - lastInputSampleUptime) < config.metricsSampleIntervalSeconds {
            os_unfair_lock_unlock(&lock)
            return
        }
        lastInputSampleUptime = now
        let sid = activeSessionId
        let sample = InputMetricSample(
            timestamp: isoFormatter.string(from: Date()),
            sessionId: sid,
            touchEventsPerSec: touchEventsPerSec,
            joystickUpdatesPerSec: joystickUpdatesPerSec,
            processingAvgMs: processingAvgMs
        )
        appendBounded(&inputSamples, sample)
        os_unfair_lock_unlock(&lock)
    }

    func summary() -> DiagnosticsMetricsSummary {
        os_unfair_lock_lock(&lock)
        let s = DiagnosticsMetricsSummary(
            networkSampleCount: networkSamples.count,
            videoSampleCount: videoSamples.count,
            audioSampleCount: audioSamples.count,
            inputSampleCount: inputSamples.count,
            latestRenderedFps: videoSamples.last?.renderedFps,
            latestAvgBitrateMbps: networkSamples.last?.avgBitrateMbps,
            latestRttMs: networkSamples.last?.rttMs,
            latestMemoryFootprintMB: videoSamples.last?.memoryFootprintMB,
            latestThermalState: videoSamples.last?.thermalState ?? Self.thermalLabel(ProcessInfo.processInfo.thermalState)
        )
        os_unfair_lock_unlock(&lock)
        return s
    }

    func exportCSVFiles() -> [String: String] {
        os_unfair_lock_lock(&lock)
        let net = networkSamples
        let vid = videoSamples
        let aud = audioSamples
        let inp = inputSamples
        os_unfair_lock_unlock(&lock)

        var files: [String: String] = [:]
        if !net.isEmpty {
            var lines = ["timestamp,session_id,avg_bitrate_mbps,peak_bitrate_mbps,rtt_ms,rtt_variance_ms,network_drop_ratio"]
            for r in net {
                lines.append(String(format: "%@,%@,%.3f,%.3f,%.3f,%.3f,%.5f",
                                    r.timestamp, r.sessionId, r.avgBitrateMbps, r.peakBitrateMbps, r.rttMs, r.rttVarianceMs, r.networkDropRatio))
            }
            files["metrics/network.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !vid.isEmpty {
            var lines = ["timestamp,session_id,received_fps,rendered_fps,interpolated_fps,decode_avg_ms,frame_queue_avg,pacing_drop_ratio,thermal_state,memory_mb"]
            for r in vid {
                lines.append(String(format: "%@,%@,%.2f,%.2f,%.2f,%.3f,%.3f,%.5f,%@,%.2f",
                                    r.timestamp, r.sessionId, r.receivedFps, r.renderedFps, r.interpolatedFps, r.decodeAvgMs, r.frameQueueAvg, r.pacingDropRatio, r.thermalState, r.memoryFootprintMB))
            }
            files["metrics/video.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !aud.isEmpty {
            var lines = ["timestamp,session_id,queue_frames,underrun_count,error_count"]
            for r in aud {
                lines.append("\(r.timestamp),\(r.sessionId),\(r.queueFrames),\(r.underrunCount),\(r.errorCount)")
            }
            files["metrics/audio.csv"] = lines.joined(separator: "\n") + "\n"
        }
        if !inp.isEmpty {
            var lines = ["timestamp,session_id,touch_events_per_sec,joystick_updates_per_sec,processing_avg_ms"]
            for r in inp {
                lines.append(String(format: "%@,%@,%d,%d,%.3f",
                                    r.timestamp, r.sessionId, r.touchEventsPerSec, r.joystickUpdatesPerSec, r.processingAvgMs))
            }
            files["metrics/input.csv"] = lines.joined(separator: "\n") + "\n"
        }
        return files
    }

    private func appendBounded<T>(_ array: inout [T], _ item: T) {
        if array.count >= maxSamplesPerSeries {
            array.removeFirst(array.count - maxSamplesPerSeries + 1)
        }
        array.append(item)
    }

    static func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    private static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
