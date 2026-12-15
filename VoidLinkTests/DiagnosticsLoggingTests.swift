//
//  DiagnosticsLoggingTests.swift
//  VoidLinkTests
//
//  Automated tests covering level/module filtering, lazy evaluation, rate limiting,
//  dedup aggregation, bounded storage/rotation/recovery, ZIP export, and privacy redaction.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import XCTest
@testable import VoidLink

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

    private func makeIsolatedLogger() throws -> (AppLogger, URL) {
        let dir = try makeTempDirectory()
        let policy = LogRetentionPolicy(
            maxSingleFileBytes: 4096,
            maxFileCount: 3,
            maxTotalBytes: 12288,
            maxFileAgeDays: 7
        )
        let logger = AppLogger(
            storageDirectory: dir,
            retentionPolicy: policy,
            ringBufferCapacity: 64
        )
        return (logger, dir)
    }

    // MARK: - 14.1 Filtering, Precedence, Runtime Config & Temporary Expiry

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

    func testTemporaryDiagnosticsAutoExpiry() {
        let store = LogConfigurationStore()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        store.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .debug
            cfg.temporaryDiagnosticsExpiresAt = start.addingTimeInterval(60)
        }
        XCTAssertTrue(store.snapshot.detailedDiagnosticsEnabled)
        XCTAssertFalse(store.handleTemporaryExpirationIfNeeded(now: start.addingTimeInterval(30)))
        XCTAssertTrue(store.snapshot.detailedDiagnosticsEnabled)

        XCTAssertTrue(store.handleTemporaryExpirationIfNeeded(now: start.addingTimeInterval(61)))
        XCTAssertFalse(store.snapshot.detailedDiagnosticsEnabled)
        XCTAssertEqual(store.snapshot.globalLevel, .info)
        XCTAssertNil(store.snapshot.temporaryDiagnosticsExpiresAt)
    }

    // MARK: - 14.1 Lazy Evaluation (Zero Work When Disabled)

    func testDisabledLogsDoNotEvaluateAutoclosures() throws {
        let (logger, _) = try makeIsolatedLogger()
        var messageEvaluations = 0
        var fieldsEvaluations = 0

        logger.debug(
            .inputTouch,
            event: "test.lazy.debug",
            {
                messageEvaluations += 1
                return "Should not evaluate"
            }(),
            fields: {
                fieldsEvaluations += 1
                return ["x": .int(1)]
            }()
        )

        logger.trace(
            .layoutSnap,
            event: "test.lazy.trace",
            {
                messageEvaluations += 1
                return "Should not evaluate trace"
            }(),
            fields: {
                fieldsEvaluations += 1
                return ["y": .int(2)]
            }()
        )

        XCTAssertEqual(messageEvaluations, 0, "Disabled log message closure must not be evaluated")
        XCTAssertEqual(fieldsEvaluations, 0, "Disabled log fields closure must not be evaluated")

        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .debug
        }

        logger.debug(
            .inputTouch,
            event: "test.lazy.enabled",
            {
                messageEvaluations += 1
                return "Evaluated when enabled"
            }(),
            fields: {
                fieldsEvaluations += 1
                return ["ok": .bool(true)]
            }()
        )

        XCTAssertEqual(messageEvaluations, 1)
        XCTAssertEqual(fieldsEvaluations, 1)
    }

    // MARK: - 14.1 Session Correlation, Markers & Concurrency

    func testSessionCorrelationAndMarkers() throws {
        let (logger, _) = try makeIsolatedLogger()
        let sid = logger.beginStreamSession(hostIdentifier: "192.168.1.50", appName: "Desktop")
        logger.info(.streamSession, event: "test.stream.event", "Stream active", operationId: "op-1")
        let marker = logger.addMarker(kind: "stutter", label: "Stutter", note: "Frame drop observed")
        logger.endStreamSession(reason: "user_disconnect")

        XCTAssertEqual(marker.sessionId, sid)
        let events = logger.recentEvents()
        let streamEvent = events.first { $0.event == "test.stream.event" }
        XCTAssertEqual(streamEvent?.sessionId, sid)
        XCTAssertEqual(streamEvent?.operationId, "op-1")
        XCTAssertTrue(logger.allMarkers().contains { $0.id == marker.id })
    }

    func testMultithreadedConcurrentLoggingRemainsBoundedAndSafe() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .debug
        }

        let group = DispatchGroup()
        for t in 0..<8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for i in 0..<50 {
                    logger.debug(
                        .inputTouch,
                        event: "test.concurrent.\(t).\(i)",
                        "Concurrent event \(t)-\(i)",
                        fields: ["thread_idx": .int(Int64(t)), "seq": .int(Int64(i))]
                    )
                }
                group.leave()
            }
        }
        group.wait()
        logger.flushSync()

        let stats = logger.runtimeStats()
        XCTAssertLessThanOrEqual(stats.bufferedCount, 64)
        XCTAssertGreaterThan(stats.bufferedCount, 0)
    }

    // MARK: - 14.2 Rate Limiting, Rotation, Recovery & ZIP Export

    func testRateLimitingSuppressesRapidRepeats() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = true
            cfg.globalLevel = .trace
        }

        for i in 0..<20 {
            logger.trace(
                .layoutSnap,
                event: "test.ratelimit.event",
                "Move \(i)",
                rateLimitKey: "test.rl.key",
                minInterval: 10.0
            )
        }
        let matching = logger.recentEvents().filter { $0.event == "test.ratelimit.event" }
        XCTAssertEqual(matching.count, 1)
    }

    func testStorageRotationAndCorruptedTailRecovery() throws {
        let (logger, dir) = try makeIsolatedLogger()
        for i in 0..<80 {
            logger.info(.diagnostics, event: "test.rotate.\(i)", "Payload \(String(repeating: "A", count: 80))")
        }
        logger.flushSync()

        let files = logger.storage.listLogFiles()
        XCTAssertGreaterThanOrEqual(files.count, 1)
        XCTAssertLessThanOrEqual(files.count, 3)

        // Append a truncated/corrupted trailing line to simulate crash mid-write
        let target = files[0].url
        let handle = try FileHandle(forWritingTo: target)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"corrupted_partial_json\": true".utf8))
        try handle.close()

        let recovered = logger.storage.readEvents(from: target)
        XCTAssertFalse(recovered.events.isEmpty, "Valid JSONL lines before a corrupted tail must still recover cleanly")
        XCTAssertGreaterThanOrEqual(recovered.skippedCorruptedLines, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    func testMinimalZipWriterCreatesValidArchiveAndExporterIncludesManifest() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(.diagnostics, event: "test.export.sample", "Exportable diagnostic event")
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger)
        let url = try exporter.exportArchiveSync(scope: .allRetainedLogs)
        defer { try? FileManager.default.removeItem(at: url) }

        let archiveData = try Data(contentsOf: url)
        XCTAssertGreaterThan(archiveData.count, 100)
        // Standard PKZIP local file header signature: 0x50 0x4B 0x03 0x04
        XCTAssertEqual([UInt8](archiveData.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        let rawString = String(data: archiveData, encoding: .isoLatin1) ?? ""
        XCTAssertTrue(rawString.contains("diagnostics/manifest.json"))
        XCTAssertTrue(rawString.contains("diagnostics/logs/events.jsonl"))
        XCTAssertTrue(rawString.contains("diagnostics/logs/readable.log"))
    }

    // MARK: - 14.3 Privacy & Sensitive Information Redaction

    func testPrivacyRedactorStripsCredentialsURLSecretsIPsAndMACs() {
        let salt = "test-instance-salt"

        let url = "https://192.168.1.42:47984/launch?uniqueid=ABCDEF123456&appid=100&rikey=0123456789ABCDEF&rikeyid=42&salt=DEADBEEF&pin=9876"
        let sanitizedURL = PrivacyRedactor.sanitizeURLString(url, salt: salt)
        XCTAssertFalse(sanitizedURL.contains("192.168.1.42"))
        XCTAssertFalse(sanitizedURL.contains("0123456789ABCDEF"))
        XCTAssertFalse(sanitizedURL.contains("ABCDEF123456"))
        XCTAssertFalse(sanitizedURL.contains("DEADBEEF"))
        XCTAssertFalse(sanitizedURL.contains("9876"))
        XCTAssertTrue(sanitizedURL.contains("appid"))
        XCTAssertTrue(sanitizedURL.contains("<redacted>"))

        let msg = "Pairing failed for 10.0.0.15 mac AA:BB:CC:DD:EE:FF PIN=4321 token=secret123"
        let sanitizedMsg = PrivacyRedactor.redactMessage(msg, salt: salt)
        XCTAssertFalse(sanitizedMsg.contains("10.0.0.15"))
        XCTAssertFalse(sanitizedMsg.contains("AA:BB:CC:DD:EE:FF"))
        XCTAssertFalse(sanitizedMsg.contains("4321"))
        XCTAssertFalse(sanitizedMsg.contains("secret123"))

        let fields = PrivacyRedactor.redactFields([
            "pin": .string("1234"),
            "rikey": .string("secretkey"),
            "clipboard_text": .string("my secret note"),
            "ip_address": .string("192.168.1.99"),
            "fps": .int(60),
        ], salt: salt)
        XCTAssertEqual(fields["pin"], .string("<redacted>"))
        XCTAssertEqual(fields["rikey"], .string("<redacted>"))
        XCTAssertEqual(fields["clipboard_text"], .string("<redacted>"))
        XCTAssertNotEqual(fields["ip_address"], .string("192.168.1.99"))
        XCTAssertEqual(fields["fps"], .int(60))
    }

    func testExportedArchiveContainsNoSensitiveSecrets() throws {
        let (logger, _) = try makeIsolatedLogger()
        logger.info(
            .hostPairing,
            event: "test.privacy.check",
            "Request with PIN=8899 rikey=AABBCCDD11223344 host=192.168.50.77",
            fields: ["password": .string("hunter2"), "token": .string("tok_live_9999")]
        )
        logger.flushSync()

        let exporter = DiagnosticsExporter(logger: logger)
        let url = try exporter.exportArchiveSync(scope: .allRetainedLogs)
        defer { try? FileManager.default.removeItem(at: url) }

        let rawString = String(data: try Data(contentsOf: url), encoding: .isoLatin1) ?? ""
        XCTAssertFalse(rawString.contains("8899"))
        XCTAssertFalse(rawString.contains("AABBCCDD11223344"))
        XCTAssertFalse(rawString.contains("192.168.50.77"))
        XCTAssertFalse(rawString.contains("hunter2"))
        XCTAssertFalse(rawString.contains("tok_live_9999"))
    }
}
