//
//  DiagnosticsExporter.swift
//  VoidLink
//
//  Assembles a self-contained, redacted ZIP diagnostics archive asynchronously
//  without external dependencies, reusing AppMetadataLoader for build provenance.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

enum DiagnosticsExportScope: Equatable {
    case currentDiagnosticSession
    case currentStreamSession(String)
    case specificFile(URL)
    case timeRange(since: Date, until: Date)
    case allRetainedLogs

    var label: String {
        switch self {
        case .currentDiagnosticSession: return "current_diagnostic_session"
        case .currentStreamSession(let sid): return "stream_session_\(sid)"
        case .specificFile(let url): return "file_\(url.lastPathComponent)"
        case .timeRange: return "time_range"
        case .allRetainedLogs: return "all_retained_logs"
        }
    }
}

struct DiagnosticsManifest: Codable, Equatable {
    let exportSchemaVersion: Int
    let logSchemaVersion: Int
    let exportedAtUTC: String
    let exportScope: String
    let releaseVersion: String
    let gitCommitSHA: String?
    let buildConfiguration: String
    let buildTimestampUTC: String?
    let appInstanceId: String
    let activeStreamSessionId: String?
    let diagnosticSessionId: String?
    let logTimeRangeStart: String?
    let logTimeRangeEnd: String?
    let exportedEventCount: Int
    let skippedCorruptedLineCount: Int
    let droppedLowPriorityCount: UInt64
    let droppedOverflowCount: UInt64
    let rateLimitedCount: UInt64
    let aggregatedDuplicatesCount: UInt64
    let includedFiles: [String]
    let omittedFiles: [String]
    let limitations: [String]
}

struct DiagnosticsDeviceInfo: Codable, Equatable {
    let osVersion: String
    let hardwareModel: String
    let processorCount: Int
    let physicalMemoryMB: UInt64
    let thermalState: String
}

/// Pure-Swift PKZIP (Store / method 0 with IEEE CRC-32) writer so exports require zero third-party libraries.
enum MinimalZipWriter {
    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    static func buildArchive(entries: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for entry in entries.sorted(by: { $0.path < $1.path }) {
            let nameData = Data(entry.path.utf8)
            let content = entry.data
            let crc = crc32(content)
            let size = UInt32(clamping: content.count)
            let localHeaderOffset = UInt32(clamping: archive.count)

            // Local file header
            appendUInt32(&archive, 0x04034B50)
            appendUInt16(&archive, 20) // version needed
            appendUInt16(&archive, 0x0800) // UTF-8 filename flag
            appendUInt16(&archive, 0) // store (uncompressed)
            appendUInt16(&archive, 0) // mod time
            appendUInt16(&archive, 0) // mod date
            appendUInt32(&archive, crc)
            appendUInt32(&archive, size)
            appendUInt32(&archive, size)
            appendUInt16(&archive, UInt16(clamping: nameData.count))
            appendUInt16(&archive, 0) // extra length
            archive.append(nameData)
            archive.append(content)

            // Central directory header
            appendUInt32(&centralDirectory, 0x02014B50)
            appendUInt16(&centralDirectory, 20)
            appendUInt16(&centralDirectory, 20)
            appendUInt16(&centralDirectory, 0x0800)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, crc)
            appendUInt32(&centralDirectory, size)
            appendUInt32(&centralDirectory, size)
            appendUInt16(&centralDirectory, UInt16(clamping: nameData.count))
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, 0)
            appendUInt32(&centralDirectory, localHeaderOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let centralDirOffset = UInt32(clamping: archive.count)
        let centralDirSize = UInt32(clamping: centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory record
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, entryCount)
        appendUInt16(&archive, entryCount)
        appendUInt32(&archive, centralDirSize)
        appendUInt32(&archive, centralDirOffset)
        appendUInt16(&archive, 0)
        return archive
    }

    private static func appendUInt16(_ data: inout Data, _ val: UInt16) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ data: inout Data, _ val: UInt32) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

final class DiagnosticsExporter {
    private let logger: AppLogger
    private let metrics: DiagnosticsMetricsCollector
    private let metadataProvider: () -> AppMetadataSnapshot
    private let settingsProvider: () -> [String: String]
    private let exportQueue = DispatchQueue(label: "com.voidlink.diagnostics.exporter", qos: .userInitiated)

    init(
        logger: AppLogger = .shared,
        metrics: DiagnosticsMetricsCollector = .shared,
        metadataProvider: @escaping () -> AppMetadataSnapshot = { AppMetadataLoader.shared.load() },
        settingsProvider: @escaping () -> [String: String] = { [:] }
    ) {
        self.logger = logger
        self.metrics = metrics
        self.metadataProvider = metadataProvider
        self.settingsProvider = settingsProvider
    }

    func exportArchiveAsync(
        scope: DiagnosticsExportScope,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        exportQueue.async { [weak self] in
            guard let self else { return }
            do {
                let archiveURL = try self.exportArchiveSync(scope: scope)
                DispatchQueue.main.async {
                    completion(.success(archiveURL))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func exportArchiveSync(scope: DiagnosticsExportScope) throws -> URL {
        logger.flushSync()
        logger.storage.cleanupStaleExports()

        let metaSnapshot = metadataProvider()
        let config = logger.configurationStore.snapshot
        let runtimeStats = logger.runtimeStats()
        let sessionInfo = logger.currentSessionInfo()
        let markers = logger.allMarkers()
        let metricsSummary = metrics.summary()
        let metricCSVs = metrics.exportCSVFiles()

        // Collect log events according to scope
        let allFiles = logger.storage.listLogFiles().map(\.url).reversed()
        let eventsResult: (events: [LogEvent], skippedCorruptedLines: Int)
        switch scope {
        case .currentDiagnosticSession:
            let currentRunFiles = logger.storage.listLogFiles().filter(\.isCurrentRun).map(\.url).reversed()
            eventsResult = logger.storage.readEvents(files: Array(currentRunFiles))
        case .currentStreamSession(let sid):
            eventsResult = logger.storage.readEvents(files: Array(allFiles), sessionId: sid)
        case .specificFile(let fileURL):
            eventsResult = logger.storage.readEvents(from: fileURL)
        case .timeRange(let since, let until):
            eventsResult = logger.storage.readEvents(files: Array(allFiles), since: since, until: until)
        case .allRetainedLogs:
            eventsResult = logger.storage.readEvents(files: Array(allFiles))
        }

        let events = eventsResult.events.isEmpty ? logger.recentEvents() : eventsResult.events

        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let compactEncoder = JSONEncoder()

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let exportedAtUTC = iso.string(from: Date())

        // Build JSONL and human-readable log text
        var jsonlData = Data()
        var readableLines: [String] = []
        readableLines.reserveCapacity(events.count)
        for event in events {
            if let line = try? compactEncoder.encode(event) {
                jsonlData.append(line)
                jsonlData.append(0x0A)
            }
            readableLines.append(event.formattedReadableLine())
        }
        let readableData = Data((readableLines.joined(separator: "\n") + (readableLines.isEmpty ? "" : "\n")).utf8)

        let deviceInfo = DiagnosticsDeviceInfo(
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: Self.hardwareIdentifier(),
            processorCount: ProcessInfo.processInfo.processorCount,
            physicalMemoryMB: ProcessInfo.processInfo.physicalMemory / (1024 * 1024),
            thermalState: metricsSummary.latestThermalState
        )

        var redactedSettings = settingsProvider()
        redactedSettings["redaction_notice"] = "Sensitive credentials, pairing PINs, raw host/IP/MAC addresses, and clipboard contents are excluded or anonymized."
        for (k, v) in redactedSettings {
            redactedSettings[k] = PrivacyRedactor.redactMessage(v, salt: logger.appInstanceId)
        }

        var entries: [(path: String, data: Data)] = []
        let addJSON: (String, Data) -> Void = { relPath, data in
            entries.append(("diagnostics/\(relPath)", data))
        }

        addJSON("build-info.json", try prettyEncoder.encode(metaSnapshot.buildInfo))
        addJSON("device-info.json", try prettyEncoder.encode(deviceInfo))
        addJSON("session-info.json", try prettyEncoder.encode(sessionInfo))
        addJSON("settings-redacted.json", try prettyEncoder.encode(redactedSettings))
        addJSON("diagnostics-config.json", try prettyEncoder.encode(config))
        addJSON("markers.json", try prettyEncoder.encode(markers))
        addJSON("metrics-summary.json", try prettyEncoder.encode(metricsSummary))
        entries.append(("diagnostics/logs/events.jsonl", jsonlData))
        entries.append(("diagnostics/logs/readable.log", readableData))

        let allExpectedMetricFiles = [
            "metrics/network.csv",
            "metrics/video.csv",
            "metrics/audio.csv",
            "metrics/input.csv",
        ]
        var omittedFiles: [String] = []
        for metricRel in allExpectedMetricFiles {
            if let csv = metricCSVs[metricRel] {
                entries.append(("diagnostics/\(metricRel)", Data(csv.utf8)))
            } else {
                omittedFiles.append(metricRel)
            }
        }

        var limitations: [String] = [
            "DEBUG/TRACE events prior to enabling detailed diagnostics were not recorded and cannot be reconstructed retroactively.",
            "Sensitive credentials (pairing PIN, keys, certificates, clipboard contents, raw text input) are never recorded.",
        ]
        if !config.metricsCollectionEnabled && metricCSVs.isEmpty {
            limitations.append("Periodic performance metrics collection was disabled during this session; CSV metric files were omitted.")
        }
        if metaSnapshot.usedFallbackMetadata {
            limitations.append("Bundled BuildMetadata was unavailable; build-info.json uses local bundle fallback values.")
        }

        let includedFiles = (entries.map(\.path) + ["diagnostics/manifest.json"]).sorted()
        let manifest = DiagnosticsManifest(
            exportSchemaVersion: DiagnosticsSchema.exportSchemaVersion,
            logSchemaVersion: DiagnosticsSchema.logSchemaVersion,
            exportedAtUTC: exportedAtUTC,
            exportScope: scope.label,
            releaseVersion: metaSnapshot.displayReleaseVersion,
            gitCommitSHA: metaSnapshot.buildInfo.gitCommitSHA,
            buildConfiguration: metaSnapshot.buildInfo.buildConfiguration,
            buildTimestampUTC: metaSnapshot.buildInfo.buildTimestampUTC,
            appInstanceId: logger.appInstanceId,
            activeStreamSessionId: sessionInfo.activeStreamSessionId,
            diagnosticSessionId: sessionInfo.diagnosticSessionId,
            logTimeRangeStart: events.first?.timestamp,
            logTimeRangeEnd: events.last?.timestamp,
            exportedEventCount: events.count,
            skippedCorruptedLineCount: eventsResult.skippedCorruptedLines,
            droppedLowPriorityCount: runtimeStats.droppedLowPriorityCount,
            droppedOverflowCount: runtimeStats.droppedOverflowCount,
            rateLimitedCount: runtimeStats.rateLimitedCount,
            aggregatedDuplicatesCount: runtimeStats.aggregatedDuplicatesCount,
            includedFiles: includedFiles,
            omittedFiles: omittedFiles,
            limitations: limitations
        )
        addJSON("manifest.json", try prettyEncoder.encode(manifest))

        let zipData = MinimalZipWriter.buildArchive(entries: entries)

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "VoidLink-Diagnostics-\(df.string(from: Date())).zip"
        try FileManager.default.createDirectory(at: logger.storage.exportsDirectory, withIntermediateDirectories: true)
        let destination = logger.storage.exportsDirectory.appendingPathComponent(fileName)
        try zipData.write(to: destination, options: .atomic)
        return destination
    }

    private static func hardwareIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }
}
