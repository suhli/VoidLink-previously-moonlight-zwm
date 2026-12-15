//
//  DiagnosticsBenchmarkTests.swift
//  VoidLinkTests
//
//  Reproducible XCTest micro-benchmarks for the unified logging & diagnostics system.
//  Covers disabled fast-path, enabled DEBUG/TRACE, rate-limit rejection, multi-thread contention,
//  CircularBuffer wraparound, slow-consumer backlog, duplicate aggregation, and concurrent ZIP export.
//  NOTE: Absolute timings vary by host/simulator CPU; run on macOS Simulator or target iOS device
//  and record actual measured values rather than assuming fixed nanosecond bounds.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import XCTest
@testable import VoidLink

private final class NullBenchmarkWriter: LogStorageWriter {
    var artificialDelaySeconds: TimeInterval = 0
    func writeBatch(_ events: [LogEvent]) throws -> Int {
        if artificialDelaySeconds > 0 {
            Thread.sleep(forTimeInterval: artificialDelaySeconds)
        }
        return events.reduce(0) { $0 + $1.estimatedMemoryBytes }
    }
    func flush() throws {}
}

final class DiagnosticsBenchmarkTests: XCTestCase {

    private func makeBenchLogger(writer: LogStorageWriter? = nil, ringCapacity: Int = 512) throws -> AppLogger {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoidLinkBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return AppLogger(
            storageDirectory: dir,
            capacityConfig: .default,
            ringBufferCapacity: ringCapacity,
            syncNativeFastLevel: false,
            customWriter: writer
        )
    }

    func testBenchmarkDisabledDebugAndTraceFastPath() throws {
        let logger = try makeBenchLogger(writer: NullBenchmarkWriter())
        // Default config: DEBUG and TRACE disabled
        measure {
            for i in 0..<20_000 {
                logger.debug(.inputTouch, event: "bench.disabled.debug", "Touch move \(i)", fields: ["idx": .int(Int64(i))])
                logger.trace(.mediaVideoRenderer, event: "bench.disabled.trace", "Frame \(i)")
            }
        }
    }

    func testBenchmarkEnabledSingleModuleDebugThroughput() throws {
        let logger = try makeBenchLogger(writer: NullBenchmarkWriter())
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .info
            cfg.categoryOverrides["input.touch"] = .debug
        }
        measure {
            for i in 0..<1_000 {
                logger.debug(.inputTouch, event: "bench.enabled.debug.\(i % 16)", "Enabled event \(i)")
            }
            logger.flushSync()
        }
    }

    func testBenchmarkTraceRateLimitedRejection() throws {
        let logger = try makeBenchLogger(writer: NullBenchmarkWriter())
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }
        measure {
            for i in 0..<10_000 {
                logger.trace(
                    .inputJoystick,
                    event: "bench.rl.trace",
                    "Axis update \(i)",
                    rateLimitKey: "bench.joystick.left",
                    minInterval: 60.0
                )
            }
        }
    }

    func testBenchmarkCircularBufferWraparoundAndConcurrentSubmission() throws {
        let logger = try makeBenchLogger(writer: NullBenchmarkWriter(), ringCapacity: 128)
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .debug
        }
        measure {
            let group = DispatchGroup()
            for t in 0..<4 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    for i in 0..<250 {
                        logger.debug(.streamSession, event: "bench.mt.\(t).\(i)", "Worker \(t) item \(i)")
                    }
                    group.leave()
                }
            }
            group.wait()
        }
        logger.flushSync()
        XCTAssertLessThanOrEqual(logger.runtimeStats().bufferedCount, 128)
    }

    func testBenchmarkSlowConsumerBacklogStaysNonBlockingAndBounded() throws {
        let slowWriter = NullBenchmarkWriter()
        slowWriter.artificialDelaySeconds = 0.015 // 15 ms per batch
        let cap = LogPipelineCapacityConfig(
            maxQueueEvents: 128,
            maxQueueBytes: 128 * 1024,
            drainBatchSize: 32,
            maxRunMetadataFiles: 10,
            maxExportTempBytes: 8 * 1024 * 1024
        )
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoidLinkSlowBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let logger = AppLogger(
            storageDirectory: dir,
            capacityConfig: cap,
            ringBufferCapacity: 256,
            syncNativeFastLevel: false,
            customWriter: slowWriter
        )
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }

        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<2_000 {
            logger.trace(.mediaVideoPacing, event: "bench.backlog.\(i)", "Burst trace \(i)")
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let stats = logger.storage.pipelineStats()
        XCTAssertLessThanOrEqual(stats.peakQueueEventCount, cap.maxQueueEvents)
        XCTAssertLessThanOrEqual(stats.peakQueueBytes, cap.maxQueueBytes)
        XCTAssertLessThan(elapsed, 2.0, "2000 TRACE events under slow disk must remain bounded and non-blocking")
        slowWriter.artificialDelaySeconds = 0
        logger.flushSync()
    }

    func testBenchmarkDuplicateAggregationAndConcurrentStreamingExport() throws {
        let logger = try makeBenchLogger(writer: nil, ringCapacity: 256)
        for i in 0..<300 {
            logger.info(.diagnostics, event: "bench.seed.\(i)", "Seed log payload \(i)")
        }
        for _ in 0..<200 {
            logger.warn(.networkTransport, event: "bench.dup.storm", "Repeated packet warning", operationId: "op-bench")
        }
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        measure {
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for i in 0..<100 {
                    logger.info(.diagnostics, event: "bench.during.export.\(i)", "Live log during export \(i)")
                }
                group.leave()
            }
            if let zipURL = try? exporter.exportArchiveSync(scope: .allRetainedLogs) {
                try? FileManager.default.removeItem(at: zipURL)
            }
            group.wait()
        }
    }
}
