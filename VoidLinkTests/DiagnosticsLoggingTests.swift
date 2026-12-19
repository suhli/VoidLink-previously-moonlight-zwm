//
//  DiagnosticsLoggingTests.swift
//  VoidLinkTests
//
//  Comprehensive unit & regression tests for the unified logging & diagnostics system:
//  - Level/module filtering, precedence, lazy evaluation, pre-format rate-limit gating
//  - End-to-end bounded single-consumer storage pipeline (event+byte caps, priority eviction,
//    slow/blocking writer, disk-full error recovery, non-blocking producers)
//  - O(1) CircularBuffer wraparound & incremental viewer queries
//  - Non-blocking stream teardown & async watermark flush
//  - Strict scoped export (no wrong fallback, session isolation, opt-in pre-context,
//    historical Unknown build metadata, streaming PKZIP verification)
//  - Connection Attempt -> Stream Session -> Diagnostic Session lifecycle & stale callback guard
//  - Context-aware duplicate aggregation & timed summary flush
//  - Non-consuming scoped logOnce
//  - Concurrent LogConfigurationStore updates, generation-guarded timers & auto-expiry
//  - HMAC-SHA256 privacy redaction (IPv4/IPv6/URL/Auth/XML/JSON/paths/redact-before-truncate)
//  - Strict real-time non-blocking numeric event path
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit
import XCTest
@testable import VoidLink

// MARK: - Test Doubles & Helpers

private final class BlockingMockStorageWriter: LogStorageWriter {
    enum WriterError: Error {
        case diskFull
    }

    private let lock = NSLock()
    private var shouldFail = false
    private var writtenEvents: [LogEvent] = []
    private var batchCallCount = 0
    private var blockSemaphore: DispatchSemaphore?
    var onBatchEntered: (() -> Void)?

    func setFail(_ fail: Bool) {
        lock.lock()
        shouldFail = fail
        lock.unlock()
    }

    func setBlockSemaphore(_ sem: DispatchSemaphore?) {
        lock.lock()
        blockSemaphore = sem
        lock.unlock()
    }

    var allWrittenEvents: [LogEvent] {
        lock.lock()
        defer { lock.unlock() }
        return writtenEvents
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return batchCallCount
    }

    func writeBatch(_ events: [LogEvent]) throws -> Int {
        lock.lock()
        batchCallCount += 1
        let sem = blockSemaphore
        let fail = shouldFail
        lock.unlock()

        onBatchEntered?()
        sem?.wait()

        if fail {
            throw WriterError.diskFull
        }

        lock.lock()
        writtenEvents.append(contentsOf: events)
        lock.unlock()
        return events.reduce(0) { $0 + $1.estimatedMemoryBytes }
    }

    func flush() throws {
        lock.lock()
        let fail = shouldFail
        lock.unlock()
        if fail {
            throw WriterError.diskFull
        }
    }
}

/// Minimal Store-method (method 0) PKZIP parser for verifying exported archive entries in unit tests.
private func extractStoredZipEntries(from archiveData: Data) -> [String: Data] {
    var result: [String: Data] = [:]
    let bytes = [UInt8](archiveData)
    var offset = 0

    func readUInt16(_ idx: Int) -> UInt16 {
        UInt16(bytes[idx]) | (UInt16(bytes[idx + 1]) << 8)
    }
    func readUInt32(_ idx: Int) -> UInt32 {
        UInt32(bytes[idx])
            | (UInt32(bytes[idx + 1]) << 8)
            | (UInt32(bytes[idx + 2]) << 16)
            | (UInt32(bytes[idx + 3]) << 24)
    }

    while offset + 30 <= bytes.count {
        let sig = readUInt32(offset)
        if sig != 0x04034B50 { break }
        let compressedSize = Int(readUInt32(offset + 18))
        let nameLen = Int(readUInt16(offset + 26))
        let extraLen = Int(readUInt16(offset + 28))
        let nameStart = offset + 30
        let dataStart = nameStart + nameLen + extraLen
        let dataEnd = dataStart + compressedSize
        guard dataEnd <= bytes.count else { break }
        let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
        result[name] = Data(bytes[dataStart..<dataEnd])
        offset = dataEnd
    }
    return result
}

// MARK: - Test Suite

final class DiagnosticsLoggingTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoidLinkDiagTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedLogger(
        capacityConfig: LogPipelineCapacityConfig = .default,
        retentionPolicy: LogRetentionPolicy = LogRetentionPolicy(
            maxSingleFileBytes: 4096,
            maxFileCount: 3,
            maxTotalBytes: 24576,
            maxFileAgeDays: 7
        ),
        ringBufferCapacity: Int = 64,
        customWriter: LogStorageWriter? = nil,
        buildMetadata: InstanceBuildMetadataSnapshot? = nil
    ) throws -> (AppLogger, URL) {
        let dir = try makeTempDirectory()
        let logger = AppLogger(
            storageDirectory: dir,
            retentionPolicy: retentionPolicy,
            capacityConfig: capacityConfig,
            ringBufferCapacity: ringBufferCapacity,
            syncNativeFastLevel: false,
            customWriter: customWriter,
            buildMetadata: buildMetadata
        )
        return (logger, dir)
    }

    // MARK: - 1. Filtering, Precedence & Lazy Evaluation

    func testDefaultConfigEnablesInfoAndBlocksDebugTrace() {
        let snap = LogConfigurationSnapshot.default
        XCTAssertFalse(snap.detailedDiagnosticsEnabled)
        XCTAssertTrue(snap.isEnabled(level: .info, category: "stream.session"))
        XCTAssertTrue(snap.isEnabled(level: .warn, category: "input.touch"))
        XCTAssertTrue(snap.isEnabled(level: .error, category: "network.http"))
        XCTAssertFalse(snap.isEnabled(level: .debug, category: "input.touch"))
        XCTAssertFalse(snap.isEnabled(level: .trace, category: "layout.snap"))
    }

    func testHierarchicalParentAndChildPrecedence() {
        var snap = LogConfigurationSnapshot.default
        snap.detailedDiagnosticsEnabled = true
        snap.globalLevel = .info
        snap.categoryOverrides["input"] = .debug
        snap.categoryOverrides["input.joystick"] = .trace
        snap.categoryOverrides["input.haptics"] = .warn

        XCTAssertEqual(snap.effectiveLevel(for: "input.touch"), .debug)
        XCTAssertEqual(snap.effectiveLevel(for: "input.joystick"), .trace)
        XCTAssertEqual(snap.effectiveLevel(for: "input.haptics"), .warn)
        XCTAssertEqual(snap.effectiveLevel(for: "stream.session"), .info)
        XCTAssertTrue(snap.isEnabled(level: .trace, category: "input.joystick"))
        XCTAssertFalse(snap.isEnabled(level: .trace, category: "input.touch"))
        XCTAssertFalse(snap.isEnabled(level: .info, category: "input.haptics"))
    }

    func testDetailedToggleFalseClampsDebugOverridesToInfo() {
        var snap = LogConfigurationSnapshot.default
        snap.detailedDiagnosticsEnabled = false
        snap.globalLevel = .trace
        snap.categoryOverrides["input"] = .trace
        XCTAssertEqual(snap.effectiveLevel(for: "input.touch"), .info)
        XCTAssertFalse(snap.isEnabled(level: .debug, category: "input.touch"))
        XCTAssertTrue(snap.isEnabled(level: .info, category: "input.touch"))
    }

    func testDisabledAndRateLimitedLogsDoNotEvaluateAutoclosures() throws {
        let (logger, _) = try makeIsolatedLogger()
        var messageEvaluations = 0
        var fieldsEvaluations = 0

        // Disabled DEBUG/TRACE must evaluate 0 times
        logger.debug(
            .inputTouch,
            event: "test.lazy.debug",
            { () -> String in messageEvaluations += 1; return "Should not evaluate" }(),
            fields: { () -> [String: LogFieldValue] in fieldsEvaluations += 1; return ["x": .int(1)] }()
        )
        logger.trace(
            .layoutSnap,
            event: "test.lazy.trace",
            { () -> String in messageEvaluations += 1; return "Should not evaluate trace" }(),
            fields: { () -> [String: LogFieldValue] in fieldsEvaluations += 1; return ["y": .int(2)] }()
        )
        XCTAssertEqual(messageEvaluations, 0)
        XCTAssertEqual(fieldsEvaluations, 0)

        // Enabled TRACE with rate limit: first evaluates, subsequent suppressed calls MUST NOT evaluate closures
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }
        for i in 0..<10 {
            logger.trace(
                .layoutSnap,
                event: "test.lazy.ratelimit",
                { () -> String in messageEvaluations += 1; return "Eval \(i)" }(),
                fields: { () -> [String: LogFieldValue] in fieldsEvaluations += 1; return ["i": .int(Int64(i))] }(),
                rateLimitKey: "lazy.rl.key",
                minInterval: 30.0
            )
        }
        XCTAssertEqual(messageEvaluations, 1, "Rate-limited calls must reject before evaluating message closure")
        XCTAssertEqual(fieldsEvaluations, 1, "Rate-limited calls must reject before evaluating fields closure")
    }

    // MARK: - 2. End-to-End Bounded Single-Consumer Storage Pipeline & Backpressure

    func testSlowWriterEnforcesBoundedEventAndByteCapsWithPriorityEviction() throws {
        let writer = BlockingMockStorageWriter()
        let firstEntered = expectation(description: "Consumer entered blocked writeBatch")
        let enteredOnce = NSLock()
        var signaled = false
        writer.onBatchEntered = {
            enteredOnce.lock()
            defer { enteredOnce.unlock() }
            if !signaled {
                signaled = true
                firstEntered.fulfill()
            }
        }
        let gate = DispatchSemaphore(value: 0)
        writer.setBlockSemaphore(gate)

        let cap = LogPipelineCapacityConfig(
            maxQueueEvents: 24,
            maxQueueBytes: 16 * 1024,
            drainBatchSize: 8,
            maxRunMetadataFiles: 10,
            maxExportTempBytes: 4 * 1024 * 1024
        )
        let (logger, _) = try makeIsolatedLogger(capacityConfig: cap, ringBufferCapacity: 64, customWriter: writer)
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }

        // Trigger the consumer and wait until it blocks inside writeBatch
        logger.info(.diagnostics, event: "test.pipe.prime", "Prime consumer")
        wait(for: [firstEntered], timeout: 3.0)

        // Flood with mixed TRACE, DEBUG, INFO, and ERROR events while consumer is blocked
        let submitStart = Date()
        for i in 0..<100 {
            logger.trace(.inputTouch, event: "test.pipe.trace.\(i)", "Trace payload \(String(repeating: "T", count: 80))")
            logger.debug(.inputTouch, event: "test.pipe.debug.\(i)", "Debug payload \(String(repeating: "D", count: 80))")
        }
        for i in 0..<10 {
            logger.error(.streamConnection, event: "test.pipe.error.\(i)", "Critical error \(i)")
        }
        let submitElapsed = Date().timeIntervalSince(submitStart)
        XCTAssertLessThan(submitElapsed, 1.5, "Producers must NEVER block waiting for a stalled disk writer")

        let midStats = logger.storage.pipelineStats()
        XCTAssertLessThanOrEqual(midStats.currentQueueEventCount, cap.maxQueueEvents)
        XCTAssertLessThanOrEqual(midStats.currentQueueBytes, cap.maxQueueBytes)
        XCTAssertLessThanOrEqual(midStats.activeScheduledConsumers, 1, "Single-consumer model must schedule at most 1 task")
        XCTAssertGreaterThan(midStats.droppedTraceCount + midStats.droppedDebugCount, 0, "Low-priority TRACE/DEBUG must be evicted first")
        XCTAssertEqual(midStats.droppedErrorCount, 0, "High-priority ERROR events must be preserved ahead of TRACE/DEBUG")

        // Unblock writer and drain cleanly
        writer.setBlockSemaphore(nil)
        gate.signal()
        logger.flushSync()

        let finalStats = logger.storage.pipelineStats()
        XCTAssertEqual(finalStats.currentQueueEventCount, 0)
        XCTAssertEqual(finalStats.currentQueueBytes, 0)
        let persistedErrors = writer.allWrittenEvents.filter { $0.event.hasPrefix("test.pipe.error.") }
        XCTAssertEqual(persistedErrors.count, 10, "All 10 ERROR events must survive priority eviction and flush")
    }

    func testFailingStorageWriterRecoversWithoutRecursionOrDeadlock() throws {
        let writer = BlockingMockStorageWriter()
        writer.setFail(true)

        let (logger, _) = try makeIsolatedLogger(customWriter: writer)
        for i in 0..<20 {
            logger.warn(.networkTransport, event: "test.fail.\(i)", "Event during disk full \(i)")
        }
        logger.flushSync()

        let failedStats = logger.storage.pipelineStats()
        XCTAssertGreaterThan(failedStats.writeErrorCount, 0)
        XCTAssertEqual(failedStats.currentQueueEventCount, 0, "Failed batches must not cause infinite retry spin")

        // Recover writer and verify subsequent events persist normally
        writer.setFail(false)
        logger.info(.diagnostics, event: "test.recovered", "Disk recovered")
        logger.flushSync()

        XCTAssertTrue(writer.allWrittenEvents.contains { $0.event == "test.recovered" })
    }

    // MARK: - 3. CircularBuffer O(1) Wraparound & Incremental Viewer Queries

    func testCircularBufferWraparoundOrderAndIncrementalFetch() throws {
        var buf = CircularBuffer<Int>(capacity: 4)
        XCTAssertNil(buf.append(1))
        XCTAssertNil(buf.append(2))
        XCTAssertNil(buf.append(3))
        XCTAssertNil(buf.append(4))
        XCTAssertEqual(buf.toArray(), [1, 2, 3, 4])
        XCTAssertEqual(buf.append(5), 1)
        XCTAssertEqual(buf.append(6), 2)
        XCTAssertEqual(buf.toArray(), [3, 4, 5, 6])
        XCTAssertEqual(buf.toArray(limit: 2), [5, 6])

        let (logger, _) = try makeIsolatedLogger(ringBufferCapacity: 32)
        for i in 0..<50 {
            logger.info(.diagnostics, event: "test.ring.\(i)", "Ring item \(i)")
        }
        let all = logger.recentEvents()
        XCTAssertEqual(all.count, 32)
        // Strictly increasing IDs
        for idx in 1..<all.count {
            XCTAssertGreaterThan(all[idx].id, all[idx - 1].id)
        }
        let pivotId = all[all.count - 5].id
        let delta = logger.events(afterId: pivotId)
        XCTAssertEqual(delta.count, 4)
        XCTAssertEqual(delta.first?.id, all[all.count - 4].id)
    }

    // MARK: - 4. Non-Blocking Stream Teardown & Async Flush

    func testEndStreamSessionDoesNotBlockOnStalledWriter() throws {
        let writer = BlockingMockStorageWriter()
        let blocked = expectation(description: "Writer blocked")
        let once = NSLock()
        var hit = false
        writer.onBatchEntered = {
            once.lock()
            defer { once.unlock() }
            if !hit { hit = true; blocked.fulfill() }
        }
        let gate = DispatchSemaphore(value: 0)
        writer.setBlockSemaphore(gate)

        let (logger, _) = try makeIsolatedLogger(customWriter: writer)
        let sid = logger.beginStreamSession(hostIdentifier: "192.168.1.20", appName: "Steam")
        wait(for: [blocked], timeout: 3.0)

        let start = Date()
        logger.endStreamSession(sid, reason: "user_disconnect")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "endStreamSession must use non-blocking requestFlush and never block on disk I/O")

        // Unblock and verify async flush delivers completion
        let flushed = expectation(description: "Async flush completed")
        logger.flushAsync {
            flushed.fulfill()
        }
        writer.setBlockSemaphore(nil)
        gate.signal()
        wait(for: [flushed], timeout: 3.0)

        let endedEvent = writer.allWrittenEvents.first { $0.event == "stream.session.ended" }
        XCTAssertEqual(endedEvent?.sessionId, sid, "stream.session.ended must carry the ending session's ID")
    }

    // MARK: - 5. Connection Attempt -> Stream Session Lifecycle & Stale Callback Guard

    func testConnectionAttemptAndStreamSessionCorrelationAndStaleCallbackProtection() throws {
        let (logger, _) = try makeIsolatedLogger()

        // 1) Failed connection attempt retains attemptId with no stream sessionId
        let failedAttempt = logger.beginConnectionAttempt(hostIdentifier: "10.0.0.8", appName: "Cyberpunk", transport: "network")
        logger.error(.networkRtsp, event: "test.rtsp.failed", "Handshake failed")
        logger.endConnectionAttempt(failedAttempt, outcome: "failed", reason: "rtsp_timeout")

        let failedEvents = logger.recentEvents().filter { $0.connectionAttemptId == failedAttempt }
        XCTAssertGreaterThanOrEqual(failedEvents.count, 3)
        XCTAssertTrue(failedEvents.allSatisfy { $0.sessionId == nil })
        XCTAssertEqual(logger.allConnectionAttempts().first(where: { $0.attemptId == failedAttempt })?.outcome, "failed")

        // 2) Successful attempt -> Stream Session 1 -> Stream Session 2; stale end(sid1) must NOT end sid2
        let okAttempt = logger.beginConnectionAttempt(hostIdentifier: "10.0.0.8", appName: "Desktop", transport: "network")
        let sid1 = logger.beginStreamSession(hostIdentifier: "10.0.0.8", appName: "Desktop", attemptId: okAttempt)
        logger.endStreamSession(sid1, reason: "normal_exit")

        let sid2 = logger.beginStreamSession(hostIdentifier: "10.0.0.8", appName: "Desktop")
        logger.endStreamSession(sid1, reason: "stale_delayed_callback")
        XCTAssertEqual(logger.currentStreamSessionId, sid2, "Stale callback for old session must not clear active new session")
        logger.endStreamSession(sid2, reason: "cleanup")
        XCTAssertNil(logger.currentStreamSessionId)
    }

    // MARK: - 6. Strict Diagnostic Export Scope, Isolation & Historical Metadata

    func testEmptyScopeExportNeverFallsBackToUnrelatedEvents() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(.diagnostics, event: "test.unrelated.event", "Unrelated app log")
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let url = try exporter.exportArchiveSync(scope: .streamSession("session-does-not-exist"))
        defer { try? FileManager.default.removeItem(at: url) }

        let entries = extractStoredZipEntries(from: try Data(contentsOf: url))
        let manifestData = try XCTUnwrap(entries["diagnostics/manifest.json"])
        let manifest = try JSONDecoder().decode(DiagnosticsManifest.self, from: manifestData)
        XCTAssertEqual(manifest.exportedEventCount, 0, "Empty scope must export 0 events, never fallback to recentEvents")
        XCTAssertNotNil(manifest.emptyReason)

        let eventsData = try XCTUnwrap(entries["diagnostics/logs/events.jsonl"])
        let eventsText = String(data: eventsData, encoding: .utf8) ?? ""
        XCTAssertFalse(eventsText.contains("test.unrelated.event"))
    }

    func testDiagnosticSessionScopeIsolationAndOptInPreContext() throws {
        let (logger, _) = try makeIsolatedLogger()
        let metrics = DiagnosticsMetricsCollector(logger: logger)

        // Pre-context INFO event before session 1
        logger.info(.appLifecycle, event: "test.precontext.info", "App launched before diag")

        let diag1 = logger.startDiagnosticSession(globalLevel: .debug, durationMinutes: 5, enableMetrics: true)
        logger.debug(.inputTouch, event: "test.diag1.only", "Inside session 1")
        _ = logger.addMarker(kind: "touch", label: "Marker 1", note: nil)
        metrics.recordStreamStatsSample(
            receivedFps: 60,
            renderedFps: 60,
            interpolatedFps: 0,
            avgBitrateMbps: 25,
            peakBitrateMbps: 30,
            rttMs: 12.0,
            rttVarianceMs: 1.0,
            networkDropRatio: 0,
            pacingDropRatio: 0,
            decodeAvgMs: 2.1,
            frameQueueAvg: 1.0,
            force: true
        )
        logger.stopDiagnosticSession(reason: "done_1")

        _ = logger.startDiagnosticSession(globalLevel: .debug, durationMinutes: 5, enableMetrics: true)
        logger.debug(.inputTouch, event: "test.diag2.only", "Inside session 2")
        _ = logger.addMarker(kind: "stutter", label: "Marker 2", note: nil)
        logger.stopDiagnosticSession(reason: "done_2")
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: metrics)

        // Export diag1 WITHOUT pre-context
        let url1 = try exporter.exportArchiveSync(scope: .diagnosticSession(id: diag1, includePreContextSeconds: 0))
        defer { try? FileManager.default.removeItem(at: url1) }
        let entries1 = extractStoredZipEntries(from: try Data(contentsOf: url1))
        let jsonl1 = String(data: try XCTUnwrap(entries1["diagnostics/logs/events.jsonl"]), encoding: .utf8) ?? ""
        let markers1 = String(data: try XCTUnwrap(entries1["diagnostics/markers.json"]), encoding: .utf8) ?? ""
        XCTAssertTrue(jsonl1.contains("test.diag1.only"))
        XCTAssertFalse(jsonl1.contains("test.diag2.only"), "Session 1 export must not include Session 2 events")
        XCTAssertFalse(jsonl1.contains("test.precontext.info"), "Without opt-in pre-context, pre-session logs must not be included")
        XCTAssertTrue(markers1.contains("Marker 1"))
        XCTAssertFalse(markers1.contains("Marker 2"))

        // Export diag1 WITH 60s pre-context
        let urlPre = try exporter.exportArchiveSync(scope: .diagnosticSession(id: diag1, includePreContextSeconds: 60))
        defer { try? FileManager.default.removeItem(at: urlPre) }
        let entriesPre = extractStoredZipEntries(from: try Data(contentsOf: urlPre))
        let readablePre = String(data: try XCTUnwrap(entriesPre["diagnostics/logs/readable.log"]), encoding: .utf8) ?? ""
        let manifestPre = try JSONDecoder().decode(DiagnosticsManifest.self, from: try XCTUnwrap(entriesPre["diagnostics/manifest.json"]))
        XCTAssertGreaterThanOrEqual(manifestPre.preContextEventCount, 1)
        XCTAssertTrue(readablePre.contains("[PRE-CONTEXT]"))
        XCTAssertTrue(readablePre.contains("test.precontext.info"))
        XCTAssertFalse(readablePre.contains("test.diag2.only"))
    }

    func testHistoricalLogWithoutSavedRunMetadataMarksBuildInfoUnknown() throws {
        let currentMeta = InstanceBuildMetadataSnapshot(
            releaseVersion: "9.9.9-current",
            marketingVersion: "9.9.9",
            buildVersion: "9.9.9000",
            gitCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            gitBranch: "dev",
            buildConfiguration: "Release",
            buildTimestampUTC: "2026-12-20T00:00:00Z",
            osVersion: "iOS 26.2",
            hardwareModel: "iPhone"
        )
        let (logger, _) = try makeIsolatedLogger(buildMetadata: currentMeta)

        // Write a synthetic historical JSONL file from an older app instance with no run-*.json file
        try FileManager.default.createDirectory(at: logger.storage.logsDirectory, withIntermediateDirectories: true)
        let legacyFile = logger.storage.logsDirectory.appendingPathComponent("voidlink-legacy-oldrun123456-001.jsonl")
        let legacyEvent = LogEvent(
            id: 1,
            schemaVersion: 1,
            timestamp: "2026-01-01T00:00:00.000Z",
            monotonicMs: 100,
            level: .info,
            category: "app.lifecycle",
            event: "legacy.boot",
            message: "Legacy app booted",
            appInstanceId: "oldrun123456"
        )
        var lineData = try JSONEncoder().encode(legacyEvent)
        lineData.append(0x0A)
        try lineData.write(to: legacyFile)

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let url = try exporter.exportArchiveSync(scope: .specificFile(legacyFile))
        defer { try? FileManager.default.removeItem(at: url) }

        let entries = extractStoredZipEntries(from: try Data(contentsOf: url))
        let manifest = try JSONDecoder().decode(DiagnosticsManifest.self, from: try XCTUnwrap(entries["diagnostics/manifest.json"]))
        XCTAssertEqual(manifest.releaseVersion, "Unknown", "Historical logs without saved metadata must NOT inherit current app version")
        XCTAssertNil(manifest.gitCommitSHA, "Historical logs without saved metadata must NOT inherit current Git SHA")
        XCTAssertEqual(manifest.buildMetadataSource, "historical_metadata_unavailable")
    }

    // MARK: - 7. Context-Aware Duplicate Aggregation & Timed Flush

    func testDuplicateAggregationSeparatesDistinctContextsAndFlushesOnTimer() throws {
        let (logger, _) = try makeIsolatedLogger()

        // Different operationIds MUST NOT be merged
        logger.info(.inputTouch, event: "test.dup.op", "Same text", operationId: "touch-1")
        logger.info(.inputTouch, event: "test.dup.op", "Same text", operationId: "touch-2")
        logger.info(.inputTouch, event: "test.dup.op", "Same text", operationId: "touch-3")

        let distinctOps = logger.recentEvents().filter { $0.event == "test.dup.op" }
        XCTAssertEqual(distinctOps.count, 3, "Events with distinct operationIds must never be aggregated together")

        // Same context repeated 4 times -> 1 initial + 1 aggregated summary (total=4, suppressed=3) via flush/timer
        for _ in 0..<4 {
            logger.warn(.mediaVideoDecoder, event: "test.dup.same", "Repeated decode warning", operationId: "op-same")
        }
        // Flush via async watermark (also flushes active duplicate without needing another unrelated event)
        let flushed = expectation(description: "Flushed duplicate summary")
        logger.flushAsync { flushed.fulfill() }
        wait(for: [flushed], timeout: 3.0)

        let summary = logger.recentEvents().first { $0.event == "test.dup.same.aggregated" }
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.repeatCount, 4)
        XCTAssertEqual(summary?.suppressedDuplicateCount, 3)
        XCTAssertNotNil(summary?.firstTimestamp)
        XCTAssertNotNil(summary?.lastTimestamp)
        XCTAssertNotNil(summary?.originalEventId)
    }

    // MARK: - 8. Isolated Rate Limiting & Non-Consuming Scoped LogOnce

    func testRateLimitIsolationAndNonConsumingScopedLogOnce() throws {
        let (logger, _) = try makeIsolatedLogger()

        // Non-consuming logOnce: DEBUG is currently OFF -> calling logOnce must NOT consume key
        logger.logOnce("once-key-1", scope: .appInstance, level: .debug, .inputTouch, event: "test.once.debug", "First when disabled")
        XCTAssertTrue(logger.recentEvents().filter { $0.event == "test.once.debug" }.isEmpty)

        // Enable DEBUG -> calling logOnce again MUST emit exactly once
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .debug
        }
        logger.logOnce("once-key-1", scope: .appInstance, level: .debug, .inputTouch, event: "test.once.debug", "First when enabled")
        logger.logOnce("once-key-1", scope: .appInstance, level: .debug, .inputTouch, event: "test.once.debug", "Second suppressed")
        XCTAssertEqual(logger.recentEvents().filter { $0.event == "test.once.debug" }.count, 1)

        // Stream-scoped logOnce resets across distinct stream sessions
        let s1 = logger.beginStreamSession(hostIdentifier: "10.0.0.1", appName: "A")
        logger.logOnce("stream-once", scope: .streamSession, level: .info, .streamSession, event: "test.once.stream", "In s1")
        logger.logOnce("stream-once", scope: .streamSession, level: .info, .streamSession, event: "test.once.stream", "Dup in s1")
        logger.endStreamSession(s1, reason: "done")

        let s2 = logger.beginStreamSession(hostIdentifier: "10.0.0.1", appName: "A")
        logger.logOnce("stream-once", scope: .streamSession, level: .info, .streamSession, event: "test.once.stream", "In s2")
        logger.endStreamSession(s2, reason: "done")
        XCTAssertEqual(logger.recentEvents().filter { $0.event == "test.once.stream" }.count, 2)

        // Rate limit isolation across categories sharing the same custom key
        logger.info(.inputTouch, event: "test.rl.iso", "A", rateLimitKey: "shared-key", minInterval: 30.0)
        logger.info(.layoutSnap, event: "test.rl.iso", "B", rateLimitKey: "shared-key", minInterval: 30.0)
        XCTAssertEqual(logger.recentEvents().filter { $0.event == "test.rl.iso" }.count, 2)
    }

    // MARK: - 9. Concurrent Configuration Updates, Generation-Guarded Timer & Auto-Expiry

    func testConcurrentConfigUpdatesAndAutoExpiryStopsDiagnosticSession() throws {
        let (logger, _) = try makeIsolatedLogger()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var currentNow = start
        logger.configurationStore.nowProvider = { currentNow }

        let diagId = logger.startDiagnosticSession(globalLevel: .debug, durationMinutes: 1, enableMetrics: false)
        XCTAssertTrue(logger.configurationStore.snapshot.detailedDiagnosticsEnabled)

        // Simulate concurrent rapid updates from multiple threads (must never deadlock or leave stale generation)
        let group = DispatchGroup()
        for t in 0..<6 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for i in 0..<25 {
                    logger.configurationStore.update { cfg in
                        cfg.detailedDiagnosticsEnabled = true
                        cfg.globalLevel = (i % 2 == 0) ? .debug : .trace
                        cfg.categoryOverrides["input"] = (t % 2 == 0) ? .trace : .debug
                        cfg.temporaryDiagnosticsExpiresAt = start.addingTimeInterval(60)
                    }
                }
                group.leave()
            }
        }
        group.wait()

        // Advance clock past expiration and trigger expiration check
        currentNow = start.addingTimeInterval(120)
        let expired = logger.configurationStore.handleTemporaryExpirationIfNeeded(now: currentNow)
        XCTAssertTrue(expired)
        XCTAssertFalse(logger.configurationStore.snapshot.detailedDiagnosticsEnabled)
        XCTAssertEqual(logger.configurationStore.snapshot.globalLevel, .info)

        // Drain serial notifyQueue deterministically so onAutoExpired -> stopDiagnosticSession completes
        logger.configurationStore.flushNotificationsSync()

        let stopped = logger.diagnosticSession(id: diagId)
        XCTAssertEqual(stopped?.endReason, "auto_expired")
        XCTAssertNotNil(stopped?.endedAtUTC)
    }

    // MARK: - 10. Real-Time Non-Blocking Numeric Event Path

    func testRealtimeNumericEventPathDrainsOffThread() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }

        logger.emitRealtimeNumericEvent(
            level: .trace,
            category: .mediaAudioPlayback,
            event: "rt.audio.underrun",
            code1: 48000,
            code2: 2,
            valueDouble: 4.25
        )

        let exp = expectation(description: "RT event drained")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        let rtEvent = logger.recentEvents().first { $0.event == "rt.audio.underrun" }
        XCTAssertNotNil(rtEvent)
        XCTAssertEqual(rtEvent?.fields?["code1"], .int(48000))
        XCTAssertEqual(rtEvent?.fields?["code2"], .int(2))
    }

    // MARK: - 11. Storage Rotation & Corrupted Tail Recovery

    func testStorageRotationAndCorruptedTailRecovery() throws {
        let (logger, dir) = try makeIsolatedLogger()
        for i in 0..<80 {
            logger.info(.diagnostics, event: "test.rotate.\(i)", "Payload \(String(repeating: "A", count: 80))")
        }
        logger.flushSync()

        let files = logger.storage.listLogFiles()
        XCTAssertGreaterThanOrEqual(files.count, 1)
        XCTAssertLessThanOrEqual(files.count, 3)

        let target = files[0].url
        let handle = try FileHandle(forWritingTo: target)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"corrupted_partial_json\": true".utf8))
        try handle.close()

        let recovered = logger.storage.readEvents(from: target)
        XCTAssertFalse(recovered.events.isEmpty)
        XCTAssertGreaterThanOrEqual(recovered.skippedCorruptedLines, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    // MARK: - 12. Enhanced HMAC-SHA256 Privacy Redaction & Redact-Before-Truncate

    func testEnhancedPrivacyRedactorCoversIPv6AuthXMLJSONPathsAndOversizedSecrets() {
        let keyA = PrivacyRedactor.generateEphemeralSecretKey()
        let keyB = PrivacyRedactor.generateEphemeralSecretKey()

        // HMAC determinism & key separation
        let tok1 = PrivacyRedactor.anonymizeIdentifier("192.168.1.42", prefix: "ip", key: keyA)
        let tok2 = PrivacyRedactor.anonymizeIdentifier("192.168.1.42", prefix: "ip", key: keyA)
        let tokB = PrivacyRedactor.anonymizeIdentifier("192.168.1.42", prefix: "ip", key: keyB)
        XCTAssertEqual(tok1, tok2)
        XCTAssertNotEqual(tok1, tokB)
        XCTAssertFalse(tok1.contains("192.168.1.42"))

        // URL with userinfo + sensitive query params
        let url = "https://alice:superpass@192.168.1.42:47984/launch?uniqueid=ABCDEF123456&appid=100&rikey=0123456789ABCDEF&pin=9876"
        let sanitizedURL = PrivacyRedactor.sanitizeURLString(url, key: keyA)
        XCTAssertFalse(sanitizedURL.contains("alice"))
        XCTAssertFalse(sanitizedURL.contains("superpass"))
        XCTAssertFalse(sanitizedURL.contains("192.168.1.42"))
        XCTAssertFalse(sanitizedURL.contains("0123456789ABCDEF"))
        XCTAssertFalse(sanitizedURL.contains("9876"))
        XCTAssertTrue(sanitizedURL.contains("<redacted-userinfo>@"))

        // IPv6 (compressed & bracketed with port), Authorization Bearer, Cookie, XML, JSON, local path
        let complex = """
        Connect [2001:db8::1]:47984 alt 2001:db8:85a3::8a2e:370:7334 \
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secretpayload Cookie: sid=xyz999 \
        <rikey>FEEDFACE00112233</rikey> {"token": "tok_secret_42"} /Users/alice/Documents/key.pem
        """
        let redacted = PrivacyRedactor.redactMessage(complex, key: keyA)
        XCTAssertFalse(redacted.contains("2001:db8"))
        XCTAssertFalse(redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        XCTAssertFalse(redacted.contains("xyz999"))
        XCTAssertFalse(redacted.contains("FEEDFACE00112233"))
        XCTAssertFalse(redacted.contains("tok_secret_42"))
        XCTAssertFalse(redacted.contains("/Users/alice"))

        // Redact-before-truncate: secret placed AFTER maxMessageLength (1024) must NOT leak!
        let oversized = String(repeating: "x", count: 1015) + " token=VERY_SECRET_TAIL_9999 -----BEGIN PRIVATE KEY-----ABCDE"
        let safeOversized = PrivacyRedactor.redactMessage(oversized, key: keyA)
        XCTAssertFalse(safeOversized.contains("VERY_SECRET_TAIL_9999"))
        XCTAssertFalse(safeOversized.contains("BEGIN PRIVATE KEY"))
        XCTAssertLessThanOrEqual(safeOversized.count, PrivacyRedactor.maxMessageLength + 40)
    }

    func testExportedArchiveContainsNoSensitiveSecrets() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(
            .hostPairing,
            event: "test.privacy.check",
            "Request with PIN=8899 rikey=AABBCCDD11223344 host=192.168.50.77 Authorization: Bearer tok_bearer_777",
            fields: ["password": .string("hunter2"), "token": .string("tok_live_9999")]
        )
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let url = try exporter.exportArchiveSync(scope: .allRetainedLogs)
        defer { try? FileManager.default.removeItem(at: url) }

        let rawString = String(data: try Data(contentsOf: url), encoding: .isoLatin1) ?? ""
        XCTAssertFalse(rawString.contains("8899"))
        XCTAssertFalse(rawString.contains("AABBCCDD11223344"))
        XCTAssertFalse(rawString.contains("192.168.50.77"))
        XCTAssertFalse(rawString.contains("tok_bearer_777"))
        XCTAssertFalse(rawString.contains("hunter2"))
        XCTAssertFalse(rawString.contains("tok_live_9999"))
    }

    // MARK: - 13. Exported Archive History, Sheet-Dismiss Share Sequencing & Presentation

    func testExportedArchivesHistoryReadsExistingExportsPreservesZipsAndDeletesSafely() throws {
        let (logger, rootDir) = try makeIsolatedLogger()
        logger.info(.diagnostics, event: "test.export.history", "Seed event for exported ZIP history")
        logger.flushSync()

        // Plant a pre-existing historical ZIP (2 hours old) and a stale temp work dir (2 hours old)
        let exportsDir = logger.storage.exportsDirectory
        let existingZip = exportsDir.appendingPathComponent("voidlink-diagnostics-existing-older.zip")
        try Data("PK\u{03}\u{04}historical-zip-payload".utf8).write(to: existingZip)
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: existingZip.path)

        let staleWorkDir = exportsDir.appendingPathComponent("work-stale-temp", isDirectory: true)
        try FileManager.default.createDirectory(at: staleWorkDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: staleWorkDir.path)

        // Re-open storage on the same root to trigger startup cleanup
        let reopenedStorage = LogStorageManager(
            rootDirectory: rootDir,
            policy: LogRetentionPolicy(maxSingleFileBytes: 16 * 1024, maxFileCount: 5, maxTotalBytes: 2 * 1024 * 1024, maxFileAgeDays: 7),
            appInstanceId: "reopened-export-history-test"
        )
        let exp = expectation(description: "Drain startup export cleanup")
        reopenedStorage.fetchStorageStatsAsync { _ in exp.fulfill() }
        wait(for: [exp], timeout: 2.0)

        // Stale work-* temp dir is cleaned, while existing 2-hour-old .zip report is preserved and readable!
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleWorkDir.path))
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: existingZip.path))

        // Generate a fresh ZIP via DiagnosticsExporter (unchanged archive format)
        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let newerZip = try exporter.exportArchiveSync(scope: .allRetainedLogs)

        let archives = reopenedStorage.listExportedArchives()
        XCTAssertEqual(archives.count, 2)
        XCTAssertEqual(archives.first?.url.standardizedFileURL, newerZip.standardizedFileURL)
        XCTAssertEqual(archives.last?.url.standardizedFileURL, existingZip.standardizedFileURL)
        XCTAssertGreaterThan(archives[0].sizeBytes, 0)
        XCTAssertGreaterThan(archives[1].sizeBytes, 0)

        // Delete one archive cleanly
        try reopenedStorage.deleteExportedArchive(existingZip)
        XCTAssertFalse(FileManager.default.fileExists(atPath: existingZip.path))
        XCTAssertEqual(reopenedStorage.listExportedArchives().count, 1)

        // Refuse deleting paths outside exportsDirectory
        let outsideFile = rootDir.appendingPathComponent("outside.zip")
        try Data("outside".utf8).write(to: outsideFile)
        XCTAssertThrowsError(try reopenedStorage.deleteExportedArchive(outsideFile))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    func testDiagnosticsExportShareWaitsForSheetDismissAndDisplaysFileNameSizeAndErrors() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(.diagnostics, event: "test.export.banner", "Seed event for share sequencing")
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let archiveURL = try exporter.exportArchiveSync(scope: .allRetainedLogs)

        let viewModel = DiagnosticsSettingsViewModel(storage: logger.storage)
        XCTAssertNil(viewModel.pendingShareArchiveURL)
        XCTAssertNil(viewModel.exportStatusBanner)

        // Completing export queues URL for sheet onDismiss and populates filename + size banner
        viewModel.queueArchiveShareAfterSheetDismiss(archiveURL)
        XCTAssertEqual(viewModel.pendingShareArchiveURL, archiveURL)
        if case .generated(let name, let formattedSize, let bannerURL) = viewModel.exportStatusBanner?.kind {
            XCTAssertEqual(name, archiveURL.lastPathComponent)
            XCTAssertFalse(formattedSize.isEmpty)
            XCTAssertEqual(bannerURL, archiveURL)
        } else {
            XCTFail("Expected .generated exportStatusBanner with file name and size")
        }

        // Sheet onDismiss consumes pending URL strictly once
        XCTAssertEqual(viewModel.consumePendingShareArchiveURL(), archiveURL)
        XCTAssertNil(viewModel.consumePendingShareArchiveURL())

        // Cancel clears pending share URL without triggering share
        viewModel.queueArchiveShareAfterSheetDismiss(archiveURL)
        viewModel.cancelPendingShareArchive()
        XCTAssertNil(viewModel.consumePendingShareArchiveURL())

        // Failure banner surfaces exact error text
        viewModel.recordExportFailure("Simulated disk full error")
        XCTAssertEqual(viewModel.exportStatusBanner?.kind, .failure(message: "Simulated disk full error"))
    }

    func testDiagnosticsViewControllerPresentsShareSheetAndPopoverInBothGlobalAndInStreamModes() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(.diagnostics, event: "test.export.vc", "Seed event for VC presentation")
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger, metrics: DiagnosticsMetricsCollector(logger: logger))
        let archiveURL = try exporter.exportArchiveSync(scope: .allRetainedLogs)

        let activeScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

        for inStreamMode in [false, true] {
            let window: UIWindow
            if let activeScene {
                window = UIWindow(windowScene: activeScene)
            } else {
                window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
            }
            let vc = DiagnosticsViewController(inStreamMode: inStreamMode)
            window.rootViewController = vc
            window.makeKeyAndVisible()
            vc.loadViewIfNeeded()
            vc.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            // Missing file must NOT present silently; must report explicit failure banner
            let missingURL = logger.storage.exportsDirectory.appendingPathComponent("does-not-exist.zip")
            vc.presentExportShare(for: missingURL)
            if case .failure(let message) = vc.settingsViewModel?.exportStatusBanner?.kind {
                XCTAssertTrue(message.contains("does-not-exist.zip"))
            } else {
                XCTFail("Expected failure banner for missing archive (inStreamMode=\(inStreamMode))")
            }

            // Valid ZIP must present UIActivityViewController with iPad popover anchor configured
            let shareExp = expectation(description: "Share sheet presented (\(inStreamMode))")
            var presentedShareVC: UIViewController?
            vc.presentExportShare(for: archiveURL, animated: false) { presented in
                presentedShareVC = presented
                shareExp.fulfill()
            }
            wait(for: [shareExp], timeout: 5.0)
            XCTAssertTrue(presentedShareVC is UIActivityViewController, "Expected UIActivityViewController (inStreamMode=\(inStreamMode), got=\(String(describing: presentedShareVC)))")
            XCTAssertTrue(vc.presentedViewController === presentedShareVC)
            if let popover = presentedShareVC?.popoverPresentationController {
                XCTAssertNotNil(popover.sourceView)
            }

            let dismissExp = expectation(description: "Dismiss share sheet (\(inStreamMode))")
            vc.dismiss(animated: false) { dismissExp.fulfill() }
            wait(for: [dismissExp], timeout: 3.0)

            // Save to Files must present UIDocumentPickerViewController
            let saveExp = expectation(description: "Save picker presented (\(inStreamMode))")
            var presentedSaveVC: UIViewController?
            vc.presentSaveToFiles(for: archiveURL, animated: false) { presented in
                presentedSaveVC = presented
                saveExp.fulfill()
            }
            wait(for: [saveExp], timeout: 5.0)
            XCTAssertTrue(presentedSaveVC is UIDocumentPickerViewController, "Expected UIDocumentPickerViewController (inStreamMode=\(inStreamMode), got=\(String(describing: presentedSaveVC)))")
            XCTAssertTrue(vc.presentedViewController === presentedSaveVC)

            let dismissSaveExp = expectation(description: "Dismiss save picker (\(inStreamMode))")
            vc.dismiss(animated: false) { dismissSaveExp.fulfill() }
            wait(for: [dismissSaveExp], timeout: 3.0)
            window.isHidden = true
        }
    }
}
