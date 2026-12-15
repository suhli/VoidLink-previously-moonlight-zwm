//
//  LogStorageManager.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

struct LogRetentionPolicy: Codable, Equatable {
    var maxSingleFileBytes: Int64
    var maxFileCount: Int
    var maxTotalBytes: Int64
    var maxFileAgeDays: Int

    static let `default` = LogRetentionPolicy(
        maxSingleFileBytes: 2 * 1024 * 1024, // 2 MB per rotated file
        maxFileCount: 10,                    // up to 10 JSONL files (~20 MB)
        maxTotalBytes: 24 * 1024 * 1024,     // 24 MB total across logs/metrics/exports
        maxFileAgeDays: 7
    )
}

struct StoredLogFileInfo: Identifiable, Equatable {
    var id: String { url.lastPathComponent }
    let url: URL
    let name: String
    let sizeBytes: Int64
    let modifiedAt: Date
    let isCurrentRun: Bool
}

struct LogStorageStats: Equatable {
    let totalBytes: Int64
    let logBytes: Int64
    let metricsBytes: Int64
    let exportTempBytes: Int64
    let fileCount: Int
    let writeErrorCount: UInt64
    let corruptedLineCount: UInt64
}

/// Thread-safe, asynchronous, bounded JSONL file storage excluded from iCloud backups.
/// Never invokes `AppLogger` internally to avoid recursion loops on I/O errors.
final class LogStorageManager {
    let rootDirectory: URL
    let logsDirectory: URL
    let metricsDirectory: URL
    let exportsDirectory: URL

    private let ioQueue = DispatchQueue(label: "com.voidlink.diagnostics.storage.io", qos: .utility)
    private var policy: LogRetentionPolicy
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var activeFileURL: URL?
    private var activeFileHandle: FileHandle?
    private var activeFileSize: Int64 = 0
    private var currentRunPrefix: String
    private var rotationIndex: Int = 0
    private var writeErrorCount: UInt64 = 0
    private var corruptedLineCount: UInt64 = 0

    init(rootDirectory: URL? = nil, policy: LogRetentionPolicy = .default, appInstanceId: String) {
        let resolvedRoot = rootDirectory ?? Self.defaultRootDirectory()
        self.rootDirectory = resolvedRoot
        self.logsDirectory = resolvedRoot.appendingPathComponent("logs", isDirectory: true)
        self.metricsDirectory = resolvedRoot.appendingPathComponent("metrics", isDirectory: true)
        self.exportsDirectory = resolvedRoot.appendingPathComponent("exports", isDirectory: true)
        self.policy = policy

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd-HHmmss"
        self.currentRunPrefix = "run-\(df.string(from: Date()))-\(appInstanceId.prefix(8))"

        ioQueue.async { [weak self] in
            self?.prepareDirectories()
            self?.cleanupExpiredAndOversizedLocked()
            self?.cleanupStaleExportsLocked()
        }
    }

    deinit {
        try? activeFileHandle?.close()
    }

    static func defaultRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VoidLinkDiagnostics", isDirectory: true)
    }

    func updatePolicy(_ newPolicy: LogRetentionPolicy) {
        ioQueue.async { [weak self] in
            self?.policy = newPolicy
            self?.cleanupExpiredAndOversizedLocked()
        }
    }

    func appendBatch(_ events: [LogEvent]) {
        guard !events.isEmpty else { return }
        ioQueue.async { [weak self] in
            self?.writeBatchLocked(events)
        }
    }

    func flushSync() {
        ioQueue.sync {
            try? activeFileHandle?.synchronize()
        }
    }

    func listLogFiles() -> [StoredLogFileInfo] {
        ioQueue.sync {
            listLogFilesLocked()
        }
    }

    func storageStats() -> LogStorageStats {
        ioQueue.sync {
            let logFiles = listLogFilesLocked()
            let logBytes = logFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let metricsBytes = directorySizeLocked(metricsDirectory)
            let exportBytes = directorySizeLocked(exportsDirectory)
            return LogStorageStats(
                totalBytes: logBytes + metricsBytes + exportBytes,
                logBytes: logBytes,
                metricsBytes: metricsBytes,
                exportTempBytes: exportBytes,
                fileCount: logFiles.count,
                writeErrorCount: writeErrorCount,
                corruptedLineCount: corruptedLineCount
            )
        }
    }

    /// Reads events from a JSONL file safely, skipping corrupted or partially flushed last lines.
    func readEvents(from fileURL: URL, limit: Int? = nil) -> (events: [LogEvent], skippedCorruptedLines: Int) {
        ioQueue.sync {
            try? activeFileHandle?.synchronize()
            return parseJSONLFileLocked(fileURL, limit: limit)
        }
    }

    /// Reads events across current or historical files filtered optionally by session or time window.
    func readEvents(
        files: [URL],
        sessionId: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        maxEvents: Int = 50_000
    ) -> (events: [LogEvent], skippedCorruptedLines: Int) {
        ioQueue.sync {
            try? activeFileHandle?.synchronize()
            var collected: [LogEvent] = []
            var totalCorrupted = 0
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoFallback = ISO8601DateFormatter()

            for url in files {
                let (fileEvents, skipped) = parseJSONLFileLocked(url, limit: nil)
                totalCorrupted += skipped
                for event in fileEvents {
                    if let sessionId, !sessionId.isEmpty, event.sessionId != sessionId {
                        continue
                    }
                    if since != nil || until != nil {
                        if let eventDate = iso.date(from: event.timestamp) ?? isoFallback.date(from: event.timestamp) {
                            if let since, eventDate < since { continue }
                            if let until, eventDate > until { continue }
                        }
                    }
                    collected.append(event)
                }
            }
            if collected.count > maxEvents {
                collected = Array(collected.suffix(maxEvents))
            }
            return (collected, totalCorrupted)
        }
    }

    func deleteLogFile(_ fileURL: URL) {
        ioQueue.sync {
            if activeFileURL == fileURL {
                try? activeFileHandle?.close()
                activeFileHandle = nil
                activeFileURL = nil
                activeFileSize = 0
            }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func clearAllLogs() {
        ioQueue.sync {
            try? activeFileHandle?.close()
            activeFileHandle = nil
            activeFileURL = nil
            activeFileSize = 0
            rotationIndex = 0
            clearDirectoryContentsLocked(logsDirectory)
            clearDirectoryContentsLocked(metricsDirectory)
            clearDirectoryContentsLocked(exportsDirectory)
        }
    }

    func cleanupStaleExports() {
        ioQueue.async { [weak self] in
            self?.cleanupStaleExportsLocked()
        }
    }

    // MARK: - Private IO Queue Implementation

    private func prepareDirectories() {
        let fm = FileManager.default
        for dir in [rootDirectory, logsDirectory, metricsDirectory, exportsDirectory] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            var mutableDir = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableDir.setResourceValues(values)
        }
    }

    private func ensureActiveHandleLocked() -> FileHandle? {
        if let handle = activeFileHandle {
            return handle
        }
        prepareDirectories()
        let fileName = String(format: "%@-%03d.jsonl", currentRunPrefix, rotationIndex)
        let url = logsDirectory.appendingPathComponent(fileName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)

        do {
            let handle = try FileHandle(forWritingTo: url)
            let endOffset = try handle.seekToEnd()
            activeFileURL = url
            activeFileHandle = handle
            activeFileSize = Int64(endOffset)
            return handle
        } catch {
            writeErrorCount &+= 1
            return nil
        }
    }

    private func writeBatchLocked(_ events: [LogEvent]) {
        var buffer = Data()
        buffer.reserveCapacity(events.count * 256)
        for event in events {
            guard let encoded = try? encoder.encode(event) else { continue }
            buffer.append(encoded)
            buffer.append(0x0A) // '\n'
        }
        guard !buffer.isEmpty else { return }

        if activeFileSize + Int64(buffer.count) > policy.maxSingleFileBytes, activeFileHandle != nil {
            rotateFileLocked()
        }
        guard let handle = ensureActiveHandleLocked() else { return }
        do {
            try handle.write(contentsOf: buffer)
            activeFileSize += Int64(buffer.count)
            if activeFileSize >= policy.maxSingleFileBytes {
                rotateFileLocked()
            }
        } catch {
            writeErrorCount &+= 1
            try? activeFileHandle?.close()
            activeFileHandle = nil
            activeFileURL = nil
            activeFileSize = 0
        }
    }

    private func rotateFileLocked() {
        try? activeFileHandle?.synchronize()
        try? activeFileHandle?.close()
        activeFileHandle = nil
        activeFileURL = nil
        activeFileSize = 0
        rotationIndex += 1
        cleanupExpiredAndOversizedLocked()
    }

    private func listLogFilesLocked() -> [StoredLogFileInfo] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var result: [StoredLogFileInfo] = []
        for url in urls where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modified = vals?.contentModificationDate ?? Date.distantPast
            result.append(StoredLogFileInfo(
                url: url,
                name: url.lastPathComponent,
                sizeBytes: size,
                modifiedAt: modified,
                isCurrentRun: url.lastPathComponent.hasPrefix(currentRunPrefix)
            ))
        }
        return result.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    private func cleanupExpiredAndOversizedLocked() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-TimeInterval(max(1, policy.maxFileAgeDays) * 86_400))
        var files = listLogFilesLocked()

        // 1. Remove expired historical files
        var remaining: [StoredLogFileInfo] = []
        for file in files {
            if file.url != activeFileURL && file.modifiedAt < cutoff {
                try? fm.removeItem(at: file.url)
            } else {
                remaining.append(file)
            }
        }
        files = remaining

        // 2. Enforce max file count (oldest first, never deleting active file)
        while files.count > policy.maxFileCount {
            guard let victimIndex = files.lastIndex(where: { $0.url != activeFileURL }) else { break }
            let victim = files.remove(at: victimIndex)
            try? fm.removeItem(at: victim.url)
        }

        // 3. Enforce total byte budget
        let maxLogBytes = max(1024 * 1024, policy.maxTotalBytes - directorySizeLocked(metricsDirectory))
        var total = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        while total > maxLogBytes {
            guard let victimIndex = files.lastIndex(where: { $0.url != activeFileURL }) else { break }
            let victim = files.remove(at: victimIndex)
            try? fm.removeItem(at: victim.url)
            total -= victim.sizeBytes
        }
    }

    private func cleanupStaleExportsLocked() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-3600) // remove export temp archives older than 1 hour
        guard let urls = try? fm.contentsOfDirectory(
            at: exportsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in urls {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    private func parseJSONLFileLocked(_ url: URL, limit: Int?) -> (events: [LogEvent], skippedCorruptedLines: Int) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return ([], 0)
        }
        var events: [LogEvent] = []
        var skipped = 0
        var lineStart = data.startIndex
        let newline: UInt8 = 0x0A

        func processSlice(_ slice: Data) {
            guard !slice.isEmpty else { return }
            if let event = try? decoder.decode(LogEvent.self, from: slice) {
                events.append(event)
            } else {
                skipped += 1
            }
        }

        while lineStart < data.endIndex {
            if let nlIndex = data[lineStart..<data.endIndex].firstIndex(of: newline) {
                processSlice(data[lineStart..<nlIndex])
                lineStart = data.index(after: nlIndex)
            } else {
                // Partial last line (e.g. abrupt crash): decode safely or skip without failing entire file
                processSlice(data[lineStart..<data.endIndex])
                break
            }
        }

        if skipped > 0 {
            corruptedLineCount &+= UInt64(skipped)
        }
        if let limit, events.count > limit {
            return (Array(events.suffix(limit)), skipped)
        }
        return (events, skipped)
    }

    private func directorySizeLocked(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func clearDirectoryContentsLocked(_ dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }
}
