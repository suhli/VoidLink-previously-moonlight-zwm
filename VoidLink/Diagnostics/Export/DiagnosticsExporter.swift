//
//  DiagnosticsExporter.swift
//  VoidLink
//
//  Strictly scoped, streaming file-backed PKZIP diagnostics exporter (zero third-party deps).
//  - Never falls back to unrelated sessions or global memory buffers when scope is empty.
//  - Applies unified scope filtering across logs, markers, metrics, session info, and build info.
//  - Preserves historical build metadata per run (marks Unknown when absent; never fakes current SHA).
//  - Streams entries directly to disk to keep peak export memory bounded.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

enum DiagnosticsExportScope: Equatable {
    case diagnosticSession(id: String, includePreContextSeconds: TimeInterval = 0)
    case currentDiagnosticSession(includePreContextSeconds: TimeInterval = 0)
    case streamSession(String)
    case connectionAttempt(String)
    case specificFile(URL)
    case timeRange(since: Date, until: Date)
    case allRetainedLogs

    var label: String {
        switch self {
        case .diagnosticSession(let id, let pre):
            return pre > 0 ? "diagnostic_session_\(id)_pre\(Int(pre))s" : "diagnostic_session_\(id)"
        case .currentDiagnosticSession(let pre):
            return pre > 0 ? "current_diagnostic_session_pre\(Int(pre))s" : "current_diagnostic_session"
        case .streamSession(let sid):
            return "stream_session_\(sid)"
        case .connectionAttempt(let aid):
            return "connection_attempt_\(aid)"
        case .specificFile(let url):
            return "file_\(url.lastPathComponent)"
        case .timeRange:
            return "time_range"
        case .allRetainedLogs:
            return "all_retained_logs"
        }
    }
}

struct DiagnosticsManifest: Codable, Equatable {
    let exportSchemaVersion: Int
    let logSchemaVersion: Int
    let exportedAtUTC: String
    let exportScope: String
    let scopeMatchedAppInstanceId: String?
    let releaseVersion: String
    let gitCommitSHA: String?
    let buildConfiguration: String
    let buildTimestampUTC: String?
    let buildMetadataSource: String
    let activeStreamSessionId: String?
    let activeConnectionAttemptId: String?
    let diagnosticSessionId: String?
    let preContextWindowSeconds: Double?
    let preContextEventCount: Int
    let logTimeRangeStart: String?
    let logTimeRangeEnd: String?
    let exportedEventCount: Int
    let emptyReason: String?
    let skippedCorruptedLineCount: Int
    let droppedLowPriorityCount: UInt64
    let droppedOverflowCount: UInt64
    let droppedByLevel: [String: UInt64]
    let rateLimitedCount: UInt64
    let aggregatedDuplicatesCount: UInt64
    let peakQueueEventCount: Int
    let peakQueueBytes: Int
    let writeErrorCount: UInt64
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

/// Streaming file-backed PKZIP writer (Store method 0 + IEEE CRC-32).
/// Streams each entry from disk or small buffers directly into the output `.zip` file so
/// huge JSONL / readable logs never require duplicating the entire archive in RAM.
final class StreamingFileZipWriter {
    enum ZipError: Error {
        case cannotCreateOutput(URL)
        case archiveSizeLimitExceeded(Int64)
    }

    private struct CentralRecord {
        let nameData: Data
        let crc: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data, seed: UInt32 = 0xFFFFFFFF) -> UInt32 {
        var crc = seed
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc
    }

    private let outputURL: URL
    private let handle: FileHandle
    private var isClosed: Bool = false
    private let maxArchiveBytes: Int64
    private var bytesWritten: Int64 = 0
    private var records: [CentralRecord] = []

    init(outputURL: URL, maxArchiveBytes: Int64 = 32 * 1024 * 1024) throws {
        self.outputURL = outputURL
        self.maxArchiveBytes = maxArchiveBytes
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        guard fm.createFile(atPath: outputURL.path, contents: nil) else {
            throw ZipError.cannotCreateOutput(outputURL)
        }
        self.handle = try FileHandle(forWritingTo: outputURL)
    }

    deinit {
        if !isClosed {
            try? handle.close()
            isClosed = true
        }
    }

    func abort() {
        if !isClosed {
            try? handle.close()
            isClosed = true
        }
    }

    func addDataEntry(path: String, data: Data) throws {
        let crc = Self.crc32(data) ^ 0xFFFFFFFF
        try writeEntryHeader(path: path, crc: crc, size: UInt32(clamping: data.count))
        try writeChunk(data)
    }

    func addFileEntry(path: String, fileURL: URL) throws {
        // Pass 1: streaming CRC-32 & exact byte size in 64 KB chunks
        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        var crcState: UInt32 = 0xFFFFFFFF
        var totalSize: UInt64 = 0
        while true {
            let chunk = try reader.read(upToCount: 65536) ?? Data()
            if chunk.isEmpty { break }
            crcState = Self.crc32(chunk, seed: crcState)
            totalSize &+= UInt64(chunk.count)
        }
        let finalCRC = crcState ^ 0xFFFFFFFF
        try writeEntryHeader(path: path, crc: finalCRC, size: UInt32(clamping: totalSize))

        // Pass 2: stream bytes from temp file into ZIP file in 64 KB chunks
        try reader.seek(toOffset: 0)
        while true {
            let chunk = try reader.read(upToCount: 65536) ?? Data()
            if chunk.isEmpty { break }
            try writeChunk(chunk)
        }
    }

    func finish() throws {
        let centralDirOffset = UInt32(clamping: bytesWritten)
        var centralDir = Data()
        for rec in records {
            Self.appendUInt32(&centralDir, 0x02014B50)
            Self.appendUInt16(&centralDir, 20)
            Self.appendUInt16(&centralDir, 20)
            Self.appendUInt16(&centralDir, 0x0800)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt32(&centralDir, rec.crc)
            Self.appendUInt32(&centralDir, rec.size)
            Self.appendUInt32(&centralDir, rec.size)
            Self.appendUInt16(&centralDir, UInt16(clamping: rec.nameData.count))
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt16(&centralDir, 0)
            Self.appendUInt32(&centralDir, 0)
            Self.appendUInt32(&centralDir, rec.localHeaderOffset)
            centralDir.append(rec.nameData)
        }
        let centralDirSize = UInt32(clamping: centralDir.count)
        try writeChunk(centralDir)

        var eocd = Data()
        Self.appendUInt32(&eocd, 0x06054B50)
        Self.appendUInt16(&eocd, 0)
        Self.appendUInt16(&eocd, 0)
        Self.appendUInt16(&eocd, UInt16(clamping: records.count))
        Self.appendUInt16(&eocd, UInt16(clamping: records.count))
        Self.appendUInt32(&eocd, centralDirSize)
        Self.appendUInt32(&eocd, centralDirOffset)
        Self.appendUInt16(&eocd, 0)
        try writeChunk(eocd)
        if !isClosed {
            try handle.close()
            isClosed = true
        }
    }

    private func writeEntryHeader(path: String, crc: UInt32, size: UInt32) throws {
        let nameData = Data(path.utf8)
        let offset = UInt32(clamping: bytesWritten)
        var header = Data()
        Self.appendUInt32(&header, 0x04034B50)
        Self.appendUInt16(&header, 20)
        Self.appendUInt16(&header, 0x0800)
        Self.appendUInt16(&header, 0)
        Self.appendUInt16(&header, 0)
        Self.appendUInt16(&header, 0)
        Self.appendUInt32(&header, crc)
        Self.appendUInt32(&header, size)
        Self.appendUInt32(&header, size)
        Self.appendUInt16(&header, UInt16(clamping: nameData.count))
        Self.appendUInt16(&header, 0)
        header.append(nameData)
        try writeChunk(header)
        records.append(CentralRecord(nameData: nameData, crc: crc, size: size, localHeaderOffset: offset))
    }

    private func writeChunk(_ data: Data) throws {
        guard !data.isEmpty else { return }
        if (bytesWritten + Int64(data.count)) > maxArchiveBytes {
            throw ZipError.archiveSizeLimitExceeded(maxArchiveBytes)
        }
        try handle.write(contentsOf: data)
        bytesWritten += Int64(data.count)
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

/// Backward-compatible in-memory helper delegating to StreamingFileZipWriter's CRC-32.
enum MinimalZipWriter {
    static func crc32(_ data: Data) -> UInt32 {
        StreamingFileZipWriter.crc32(data) ^ 0xFFFFFFFF
    }
}

final class DiagnosticsExporter {
    private let logger: AppLogger
    private let metrics: DiagnosticsMetricsCollector
    private let settingsProvider: () -> [String: String]
    private let exportQueue = DispatchQueue(label: "com.voidlink.diagnostics.exporter", qos: .userInitiated)

    init(
        logger: AppLogger = .shared,
        metrics: DiagnosticsMetricsCollector = .shared,
        settingsProvider: @escaping () -> [String: String] = { [:] }
    ) {
        self.logger = logger
        self.metrics = metrics
        self.settingsProvider = settingsProvider
    }

    func exportArchiveAsync(
        scope: DiagnosticsExportScope,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        // Retain self for the duration of this one-shot async export operation so callers
        // creating a transient DiagnosticsExporter instance still receive completion callbacks.
        exportQueue.async {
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
        // Wait for current enqueued logs on THIS background export thread without pausing app logging
        _ = logger.flushForExport(timeout: 5.0)
        logger.storage.enforceExportWorkspaceBudget()

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFallback = ISO8601DateFormatter()
        let parseDate: (String) -> Date? = { s in iso.date(from: s) ?? isoFallback.date(from: s) }

        let allRunMetadata = logger.storage.loadAllRunMetadata()
        let allLogFiles = logger.storage.listLogFiles().reversed() // chronological oldest -> newest

        // Resolve target diagnostic session record if applicable (supports BOTH active and already-stopped sessions!)
        var resolvedDiagSession: DiagnosticSessionRecord? = nil
        var preContextSec: TimeInterval = 0
        switch scope {
        case .diagnosticSession(let id, let pre):
            preContextSec = max(0, pre)
            resolvedDiagSession = logger.diagnosticSession(id: id)
                ?? allRunMetadata.flatMap(\.diagnosticSessions).first(where: { $0.diagnosticSessionId == id })
        case .currentDiagnosticSession(let pre):
            preContextSec = max(0, pre)
            resolvedDiagSession = logger.latestDiagnosticSession()
                ?? allRunMetadata.flatMap(\.diagnosticSessions).last
        default:
            break
        }

        let diagStartDate: Date? = resolvedDiagSession.flatMap { parseDate($0.startedAtUTC) }
        let diagPreCutoffDate: Date? = (preContextSec > 0 && diagStartDate != nil)
            ? diagStartDate!.addingTimeInterval(-preContextSec)
            : nil

        // Unified predicate classifying each event as primary match vs opt-in pre-context vs excluded
        enum MatchKind { case excluded, preContext, primary }
        let classifyEvent: (LogEvent) -> MatchKind = { ev in
            switch scope {
            case .allRetainedLogs:
                return .primary
            case .specificFile:
                return .primary
            case .streamSession(let sid):
                return ev.sessionId == sid ? .primary : .excluded
            case .connectionAttempt(let aid):
                return ev.connectionAttemptId == aid ? .primary : .excluded
            case .timeRange(let since, let until):
                guard let d = parseDate(ev.timestamp) else { return .excluded }
                return (d >= since && d <= until) ? .primary : .excluded
            case .diagnosticSession(let id, _):
                if ev.diagnosticSessionId == id { return .primary }
                if let rec = resolvedDiagSession, ev.appInstanceId == rec.appInstanceId {
                    let endId = rec.endEventId ?? UInt64.max
                    if ev.id >= rec.startEventId && ev.id <= endId {
                        return .primary
                    }
                    if let preCutoff = diagPreCutoffDate, let startD = diagStartDate,
                       ev.id < rec.startEventId,
                       ev.level >= .info,
                       let evDate = parseDate(ev.timestamp),
                       evDate >= preCutoff && evDate <= startD {
                        return .preContext
                    }
                }
                return .excluded
            case .currentDiagnosticSession:
                guard let rec = resolvedDiagSession else { return .excluded }
                if ev.diagnosticSessionId == rec.diagnosticSessionId { return .primary }
                if ev.appInstanceId == rec.appInstanceId {
                    let endId = rec.endEventId ?? UInt64.max
                    if ev.id >= rec.startEventId && ev.id <= endId {
                        return .primary
                    }
                    if let preCutoff = diagPreCutoffDate, let startD = diagStartDate,
                       ev.id < rec.startEventId,
                       ev.level >= .info,
                       let evDate = parseDate(ev.timestamp),
                       evDate >= preCutoff && evDate <= startD {
                        return .preContext
                    }
                }
                return .excluded
            }
        }

        // Select candidate files cleanly
        let candidateFiles: [URL]
        switch scope {
        case .specificFile(let fileURL):
            candidateFiles = [fileURL]
        default:
            candidateFiles = allLogFiles.map(\.url)
        }

        // Prepare temp working files for streaming JSONL + readable.log so we don't duplicate huge logs in RAM
        let workDir = logger.storage.exportsDirectory.appendingPathComponent("work-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let jsonlTempURL = workDir.appendingPathComponent("events.jsonl")
        let readableTempURL = workDir.appendingPathComponent("readable.log")
        FileManager.default.createFile(atPath: jsonlTempURL.path, contents: nil)
        FileManager.default.createFile(atPath: readableTempURL.path, contents: nil)
        let jsonlHandle = try FileHandle(forWritingTo: jsonlTempURL)
        var jsonlClosed = false
        defer { if !jsonlClosed { try? jsonlHandle.close() } }
        let readableHandle = try FileHandle(forWritingTo: readableTempURL)
        var readableClosed = false
        defer { if !readableClosed { try? readableHandle.close() } }

        let compactEncoder = JSONEncoder()
        var seenKeys = Set<String>()
        var exportedCount = 0
        var preContextCount = 0
        var firstTimestamp: String? = nil
        var lastTimestamp: String? = nil
        var observedInstanceIds = Set<String>()

        func appendEventToTempFiles(_ ev: LogEvent, isPreContext: Bool) throws {
            let dedupKey = "\(ev.appInstanceId)#\(ev.id)"
            guard seenKeys.insert(dedupKey).inserted else { return }
            observedInstanceIds.insert(ev.appInstanceId)
            if firstTimestamp == nil { firstTimestamp = ev.timestamp }
            lastTimestamp = ev.timestamp
            exportedCount += 1
            if isPreContext { preContextCount += 1 }

            if let encoded = try? compactEncoder.encode(ev) {
                try jsonlHandle.write(contentsOf: encoded)
                try jsonlHandle.write(contentsOf: Data([0x0A]))
            }
            let prefix = isPreContext ? "[PRE-CONTEXT] " : ""
            let line = prefix + ev.formattedReadableLine() + "\n"
            try readableHandle.write(contentsOf: Data(line.utf8))
        }

        // 1. Stream disk files matching scope
        let streamRes = try logger.storage.streamEvents(
            files: candidateFiles,
            filter: { classifyEvent($0) != .excluded }
        ) { ev in
            let kind = classifyEvent(ev)
            try appendEventToTempFiles(ev, isPreContext: kind == .preContext)
        }

        // 2. Merge in-memory circular buffer events STRICTLY matching the same scope (dedup by appInstanceId+id)
        //    Skip for `.specificFile` so single-file export reflects only that file.
        if case .specificFile = scope {
            // do not merge memory events into specific-file export
        } else {
            for ev in logger.recentEvents() {
                let kind = classifyEvent(ev)
                if kind != .excluded {
                    try appendEventToTempFiles(ev, isPreContext: kind == .preContext)
                }
            }
        }

        try jsonlHandle.close()
        jsonlClosed = true
        try readableHandle.close()
        readableClosed = true

        // Determine accurate historical vs current build metadata (NEVER stamp current build info onto old runs!)
        let targetInstanceId: String? = {
            if let diag = resolvedDiagSession { return diag.appInstanceId }
            if observedInstanceIds.count == 1 { return observedInstanceIds.first }
            if case .specificFile(let url) = scope {
                if let fileInfo = allLogFiles.first(where: { $0.url == url }),
                   let hint = fileInfo.appInstanceIdHint {
                    if logger.appInstanceId.hasPrefix(hint) { return logger.appInstanceId }
                    if let meta = allRunMetadata.first(where: { $0.appInstanceId.hasPrefix(hint) }) {
                        return meta.appInstanceId
                    }
                }
            }
            return nil
        }()

        let resolvedBuildMeta: InstanceBuildMetadataSnapshot
        let buildMetaSource: String
        if let diag = resolvedDiagSession {
            resolvedBuildMeta = diag.buildMetadata
            buildMetaSource = "diagnostic_session_record"
        } else if let tid = targetInstanceId, tid == logger.appInstanceId {
            resolvedBuildMeta = logger.currentBuildMetadata()
            buildMetaSource = "current_app_instance"
        } else if let tid = targetInstanceId,
                  let savedRun = allRunMetadata.first(where: { $0.appInstanceId == tid }) {
            resolvedBuildMeta = savedRun.buildMetadata
            buildMetaSource = "persisted_historical_run_metadata"
        } else if observedInstanceIds.count > 1 {
            resolvedBuildMeta = .unknown
            buildMetaSource = "multi_instance_export_unknown"
        } else if exportedCount == 0 && scope != .allRetainedLogs {
            resolvedBuildMeta = logger.currentBuildMetadata()
            buildMetaSource = "current_app_instance_empty_scope"
        } else {
            resolvedBuildMeta = .unknown
            buildMetaSource = "historical_metadata_unavailable"
        }

        // Filter markers by the EXACT same scope
        let scopedMarkers = logger.allMarkers().filter { marker in
            switch scope {
            case .allRetainedLogs:
                return true
            case .specificFile:
                guard let tid = targetInstanceId else { return false }
                return marker.appInstanceId == tid
            case .streamSession(let sid):
                return marker.sessionId == sid
            case .connectionAttempt(let aid):
                return marker.connectionAttemptId == aid
            case .timeRange(let since, let until):
                guard let d = parseDate(marker.timestamp) else { return false }
                return d >= since && d <= until
            case .diagnosticSession(let id, _):
                return marker.diagnosticSessionId == id
            case .currentDiagnosticSession:
                guard let rec = resolvedDiagSession else { return false }
                return marker.diagnosticSessionId == rec.diagnosticSessionId
            }
        }

        // Filter metrics by the EXACT same scope
        let scopedMetrics = metrics.exportScopedMetrics { appId, attId, sid, diagId, sampleDate in
            switch scope {
            case .allRetainedLogs:
                return true
            case .specificFile:
                guard let tid = targetInstanceId else { return false }
                return appId == tid
            case .streamSession(let targetSid):
                return sid == targetSid
            case .connectionAttempt(let targetAid):
                return attId == targetAid
            case .timeRange(let since, let until):
                return sampleDate >= since && sampleDate <= until
            case .diagnosticSession(let id, _):
                return diagId == id
            case .currentDiagnosticSession:
                guard let rec = resolvedDiagSession else { return false }
                return diagId == rec.diagnosticSessionId
            }
        }

        // Explicit empty reason when NO events matched (NEVER silently fall back to unrelated logs!)
        let emptyReason: String?
        if exportedCount == 0 {
            switch scope {
            case .currentDiagnosticSession, .diagnosticSession:
                emptyReason = (resolvedDiagSession == nil)
                    ? "No diagnostic session has been started or persisted for this scope."
                    : "No log events matched the selected diagnostic session (logs may have been cleared or rotated)."
            case .streamSession(let sid):
                emptyReason = "No log events matched stream session '\(sid)'."
            case .connectionAttempt(let aid):
                emptyReason = "No log events matched connection attempt '\(aid)'."
            case .timeRange:
                emptyReason = "No log events fell within the requested UTC time range."
            case .specificFile(let url):
                emptyReason = "File '\(url.lastPathComponent)' contained no readable JSONL events."
            case .allRetainedLogs:
                emptyReason = "No retained log events exist on disk or in memory."
            }
        } else {
            emptyReason = nil
        }

        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        prettyEncoder.dateEncodingStrategy = .iso8601

        let runtimeStats = logger.runtimeStats()
        let sessionInfo = logger.currentSessionInfo()
        let exportedAtUTC = iso.string(from: Date())
        let configForExport = resolvedDiagSession?.finalConfig ?? resolvedDiagSession?.initialConfig ?? logger.configurationStore.snapshot
        let settingsForExport: [String: String] = {
            if let diag = resolvedDiagSession { return diag.initialStateSnapshot }
            if targetInstanceId == nil || targetInstanceId == logger.appInstanceId {
                return settingsProvider()
            }
            return ["note": "Historical run settings snapshot not available; current settings intentionally omitted."]
        }()

        let deviceInfo = DiagnosticsDeviceInfo(
            osVersion: resolvedBuildMeta.osVersion,
            hardwareModel: resolvedBuildMeta.hardwareModel,
            processorCount: ProcessInfo.processInfo.processorCount,
            physicalMemoryMB: ProcessInfo.processInfo.physicalMemory / (1024 * 1024),
            thermalState: DiagnosticsMetricsCollector.thermalLabel(ProcessInfo.processInfo.thermalState)
        )

        // Create output archive using streaming file writer
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "VoidLink-Diagnostics-\(df.string(from: Date())).zip"
        let destination = logger.storage.exportsDirectory.appendingPathComponent(fileName)

        let writer = try StreamingFileZipWriter(outputURL: destination)
        var includedFiles: [String] = []
        var omittedFiles: [String] = []

        func addJSONEntry(_ relPath: String, data: Data) throws {
            try writer.addDataEntry(path: relPath, data: data)
            includedFiles.append(relPath)
        }

        do {
            try addJSONEntry("diagnostics/build-info.json", data: try prettyEncoder.encode(resolvedBuildMeta))
            try addJSONEntry("diagnostics/device-info.json", data: try prettyEncoder.encode(deviceInfo))
            if let diag = resolvedDiagSession {
                try addJSONEntry("diagnostics/session-info.json", data: try prettyEncoder.encode(diag))
            } else {
                try addJSONEntry("diagnostics/session-info.json", data: try prettyEncoder.encode(sessionInfo))
            }
            try addJSONEntry("diagnostics/settings-redacted.json", data: try prettyEncoder.encode(settingsForExport))
            try addJSONEntry("diagnostics/diagnostics-config.json", data: try prettyEncoder.encode(configForExport))
            try addJSONEntry("diagnostics/markers.json", data: try prettyEncoder.encode(scopedMarkers))
            try addJSONEntry("diagnostics/metrics-summary.json", data: try prettyEncoder.encode(scopedMetrics.summary))

            try writer.addFileEntry(path: "diagnostics/logs/events.jsonl", fileURL: jsonlTempURL)
            includedFiles.append("diagnostics/logs/events.jsonl")
            try writer.addFileEntry(path: "diagnostics/logs/readable.log", fileURL: readableTempURL)
            includedFiles.append("diagnostics/logs/readable.log")

            let allExpectedMetricFiles = ["network.csv", "video.csv", "audio.csv", "input.csv"]
            for name in allExpectedMetricFiles {
                let relPath = "diagnostics/metrics/\(name)"
                if let csv = scopedMetrics.csvFiles[name], !csv.isEmpty {
                    try writer.addDataEntry(path: relPath, data: Data(csv.utf8))
                    includedFiles.append(relPath)
                } else {
                    omittedFiles.append(relPath)
                }
            }

            var limitations: [String] = [
                "DEBUG/TRACE events emitted prior to enabling detailed diagnostics cannot be recovered retroactively.",
                "Events buffered only in memory at the exact instant of an abrupt OS kill (SIGKILL) may not have reached disk.",
            ]
            if !omittedFiles.isEmpty {
                limitations.append("Omitted metric CSV files had no samples matching the requested export scope.")
            }
            if let emptyReason {
                limitations.append(emptyReason)
            }
            if buildMetaSource == "historical_metadata_unavailable" || buildMetaSource == "multi_instance_export_unknown" {
                limitations.append("Historical build metadata unavailable or spans multiple app runs; reported as Unknown rather than attributing current build metadata.")
            }

            includedFiles.append("diagnostics/manifest.json")
            let manifest = DiagnosticsManifest(
                exportSchemaVersion: DiagnosticsSchema.exportSchemaVersion,
                logSchemaVersion: DiagnosticsSchema.logSchemaVersion,
                exportedAtUTC: exportedAtUTC,
                exportScope: scope.label,
                scopeMatchedAppInstanceId: targetInstanceId,
                releaseVersion: resolvedBuildMeta.releaseVersion,
                gitCommitSHA: resolvedBuildMeta.gitCommitSHA,
                buildConfiguration: resolvedBuildMeta.buildConfiguration,
                buildTimestampUTC: resolvedBuildMeta.buildTimestampUTC,
                buildMetadataSource: buildMetaSource,
                activeStreamSessionId: sessionInfo.activeStreamSessionId,
                activeConnectionAttemptId: sessionInfo.activeConnectionAttemptId,
                diagnosticSessionId: resolvedDiagSession?.diagnosticSessionId ?? sessionInfo.diagnosticSessionId,
                preContextWindowSeconds: preContextSec > 0 ? preContextSec : nil,
                preContextEventCount: preContextCount,
                logTimeRangeStart: firstTimestamp,
                logTimeRangeEnd: lastTimestamp,
                exportedEventCount: exportedCount,
                emptyReason: emptyReason,
                skippedCorruptedLineCount: streamRes.skippedCorruptedLines,
                droppedLowPriorityCount: runtimeStats.droppedLowPriorityCount,
                droppedOverflowCount: runtimeStats.droppedOverflowCount,
                droppedByLevel: runtimeStats.droppedByLevel,
                rateLimitedCount: runtimeStats.rateLimitedCount,
                aggregatedDuplicatesCount: runtimeStats.aggregatedDuplicatesCount,
                peakQueueEventCount: runtimeStats.peakQueueEventCount,
                peakQueueBytes: runtimeStats.peakQueueBytes,
                writeErrorCount: runtimeStats.writeErrorCount,
                includedFiles: includedFiles.sorted(),
                omittedFiles: omittedFiles.sorted(),
                limitations: limitations
            )
            try writer.addDataEntry(path: "diagnostics/manifest.json", data: try prettyEncoder.encode(manifest))
            try writer.finish()
        } catch {
            // Close file handle before removing partial archive on error/space exhaustion
            writer.abort()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        logger.storage.enforceExportWorkspaceBudget()
        return destination
    }
}
