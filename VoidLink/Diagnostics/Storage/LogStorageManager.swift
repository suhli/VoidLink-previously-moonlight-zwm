//
//  LogStorageManager.swift
//  VoidLink
//
//  End-to-end bounded single-consumer log storage pipeline with event+byte capacity caps,
//  priority backpressure, testable writer injection, watermark flush barriers, crash-safe
//  JSONL recovery, per-run metadata persistence, and bounded retention across all artifacts.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import os

// MARK: - Centralized Capacity & Retention Policies

struct LogPipelineCapacityConfig: Codable, Equatable {
    var maxQueueEvents: Int
    var maxQueueBytes: Int
    var drainBatchSize: Int
    var maxRunMetadataFiles: Int
    var maxExportTempBytes: Int64

    static let `default` = LogPipelineCapacityConfig(
        maxQueueEvents: 1024,
        maxQueueBytes: 2 * 1024 * 1024, // 2 MB hard memory ceiling for pending disk queue
        drainBatchSize: 128,
        maxRunMetadataFiles: 20,
        maxExportTempBytes: 16 * 1024 * 1024 // 16 MB dedicated export workspace cap
    )
}

struct LogRetentionPolicy: Codable, Equatable {
    var maxSingleFileBytes: Int64
    var maxFileCount: Int
    var maxTotalBytes: Int64
    var maxFileAgeDays: Int

    static let `default` = LogRetentionPolicy(
        maxSingleFileBytes: 2 * 1024 * 1024,  // 2 MB per file
        maxFileCount: 10,
        maxTotalBytes: 24 * 1024 * 1024,      // 24 MB total cap across logs + runs + metrics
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
    let appInstanceIdHint: String?
}

struct StoredExportArchiveInfo: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let sizeBytes: Int64
    let createdAt: Date
    let modifiedAt: Date

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct LogStorageStats: Equatable {
    let totalBytes: Int64
    let logBytes: Int64
    let runMetadataBytes: Int64
    let metricsBytes: Int64
    let exportTempBytes: Int64
    let fileCount: Int
    let writeErrorCount: UInt64
    let corruptedLineCount: UInt64
}

struct PipelineRuntimeStats: Equatable {
    let currentQueueEventCount: Int
    let currentQueueBytes: Int
    let peakQueueEventCount: Int
    let peakQueueBytes: Int
    let droppedTraceCount: UInt64
    let droppedDebugCount: UInt64
    let droppedInfoCount: UInt64
    let droppedWarnCount: UInt64
    let droppedErrorCount: UInt64
    let writtenEventCount: UInt64
    let writtenBytesTotal: UInt64
    let writeErrorCount: UInt64
    let activeScheduledConsumers: Int
    let consumerBacklogCount: Int
}

// MARK: - Testable Storage Writer Abstraction

/// Abstracts physical persistence so unit tests can deterministically inject slow writers,
/// disk-full errors, or blocked I/O without touching the real filesystem.
protocol LogStorageWriter: AnyObject {
    func writeBatch(_ events: [LogEvent]) throws -> Int
    func flush() throws
}

// MARK: - End-to-End Bounded Storage Manager

/// Thread-safe, end-to-end bounded single-consumer storage manager.
/// - Producers NEVER block on disk I/O and NEVER create unbounded async tasks.
/// - At most ONE consumer drain work item is scheduled on `ioQueue` at any time.
/// - Never invokes `AppLogger` internally to avoid recursion loops on I/O failures.
final class LogStorageManager {
    let rootDirectory: URL
    let logsDirectory: URL
    let runsDirectory: URL
    let metricsDirectory: URL
    let exportsDirectory: URL
    let appInstanceId: String

    private let ioQueue = DispatchQueue(label: "com.voidlink.diagnostics.storage.io", qos: .utility)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // Bounded producer->consumer queue (protected by queueLock; held for O(1)/bounded memory ops ONLY)
    private let queueLock = DiagnosticsUnfairLock()
    private let capacityConfig: LogPipelineCapacityConfig
    private var pendingEvents: [LogEvent] = []
    private var pendingBytes: Int = 0
    private var isConsumerScheduled: Bool = false
    private var lastEnqueuedEventId: UInt64 = 0
    private var lastWrittenEventId: UInt64 = 0
    private var flushWaiters: [(watermark: UInt64, completion: () -> Void)] = []

    // Pipeline telemetry counters (protected by queueLock)
    private var peakQueueEventCount: Int = 0
    private var peakQueueBytes: Int = 0
    private var droppedByLevel: [DiagnosticsLogLevel: UInt64] = [:]
    private var writtenEventCount: UInt64 = 0
    private var writtenBytesTotal: UInt64 = 0
    private var writeErrorCount: UInt64 = 0

    // Injectable custom writer for tests; nil uses the default rotating JSONL file writer
    private let customWriter: LogStorageWriter?

    // File writer state (accessed exclusively on ioQueue)
    private var policy: LogRetentionPolicy
    private var activeFileURL: URL?
    private var activeFileHandle: FileHandle?
    private var activeFileSize: Int64 = 0
    private var currentRunPrefix: String
    private var rotationIndex: Int = 0
    private var corruptedLineCount: UInt64 = 0

    init(
        rootDirectory: URL? = nil,
        policy: LogRetentionPolicy = .default,
        capacityConfig: LogPipelineCapacityConfig = .default,
        appInstanceId: String,
        customWriter: LogStorageWriter? = nil
    ) {
        let resolvedRoot = rootDirectory ?? Self.defaultRootDirectory()
        self.rootDirectory = resolvedRoot
        self.logsDirectory = resolvedRoot.appendingPathComponent("logs", isDirectory: true)
        self.runsDirectory = resolvedRoot.appendingPathComponent("runs", isDirectory: true)
        self.metricsDirectory = resolvedRoot.appendingPathComponent("metrics", isDirectory: true)
        self.exportsDirectory = resolvedRoot.appendingPathComponent("exports", isDirectory: true)
        self.appInstanceId = appInstanceId
        self.policy = policy
        self.capacityConfig = capacityConfig
        self.customWriter = customWriter
        self.pendingEvents.reserveCapacity(min(256, capacityConfig.maxQueueEvents))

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

    // MARK: - End-to-End Bounded Enqueue (Non-Blocking Producer Path)

    /// Enqueues a single event into the bounded pipeline without blocking on disk I/O
    /// and without creating per-event or per-batch DispatchQueue tasks.
    @discardableResult
    func enqueue(_ event: LogEvent) -> Bool {
        let evBytes = event.estimatedMemoryBytes
        var shouldSchedule = false

        queueLock.lock()
        if !makeRoomLocked(for: event, incomingBytes: evBytes) {
            droppedByLevel[event.level, default: 0] &+= 1
            queueLock.unlock()
            return false
        }

        pendingEvents.append(event)
        pendingBytes += evBytes
        if event.id > lastEnqueuedEventId {
            lastEnqueuedEventId = event.id
        }
        if pendingEvents.count > peakQueueEventCount {
            peakQueueEventCount = pendingEvents.count
        }
        if pendingBytes > peakQueueBytes {
            peakQueueBytes = pendingBytes
        }

        if !isConsumerScheduled {
            isConsumerScheduled = true
            shouldSchedule = true
        }
        queueLock.unlock()

        if shouldSchedule {
            ioQueue.async { [weak self] in
                self?.drainConsumerLoop()
            }
        }
        return true
    }

    /// Priority-aware eviction inside `queueLock`.
    /// Evicts strictly lower-priority queued events first (`TRACE` -> `DEBUG` -> `INFO`),
    /// and if saturated by same-priority `WARN`/`ERROR` storms, drops oldest or incoming
    /// rather than blocking the producer or exceeding byte/count caps.
    private func makeRoomLocked(for incoming: LogEvent, incomingBytes: Int) -> Bool {
        // Hard guard: a single event larger than total byte cap cannot fit
        if incomingBytes > capacityConfig.maxQueueBytes {
            return false
        }

        while pendingEvents.count >= capacityConfig.maxQueueEvents
                || (pendingBytes + incomingBytes) > capacityConfig.maxQueueBytes {
            // Find the lowest-priority oldest victim in queue
            if let victimIndex = findLowestPriorityVictimIndexLocked(maxLevel: .info, below: incoming.level) {
                let evicted = pendingEvents.remove(at: victimIndex)
                pendingBytes = max(0, pendingBytes - evicted.estimatedMemoryBytes)
                droppedByLevel[evicted.level, default: 0] &+= 1
                continue
            }
            // If incoming is TRACE/DEBUG/INFO and queue is full of equal-or-higher priority, drop incoming
            if incoming.level <= .info {
                return false
            }
            // Incoming is WARN/ERROR and queue still full: try evicting any remaining <= INFO first
            if let lowIdx = findLowestPriorityVictimIndexLocked(maxLevel: .info, below: .error) {
                let evicted = pendingEvents.remove(at: lowIdx)
                pendingBytes = max(0, pendingBytes - evicted.estimatedMemoryBytes)
                droppedByLevel[evicted.level, default: 0] &+= 1
                continue
            }
            // Queue is 100% WARN/ERROR: evict oldest to keep recent failure context bounded
            if !pendingEvents.isEmpty {
                let evicted = pendingEvents.removeFirst()
                pendingBytes = max(0, pendingBytes - evicted.estimatedMemoryBytes)
                droppedByLevel[evicted.level, default: 0] &+= 1
            } else {
                return false
            }
        }
        return true
    }

    private func findLowestPriorityVictimIndexLocked(
        maxLevel: DiagnosticsLogLevel,
        below incomingLevel: DiagnosticsLogLevel
    ) -> Int? {
        for candidateLevel in [DiagnosticsLogLevel.trace, .debug, .info] {
            if candidateLevel > maxLevel { break }
            if candidateLevel >= incomingLevel && incomingLevel <= .info { break }
            if let idx = pendingEvents.firstIndex(where: { $0.level == candidateLevel }) {
                return idx
            }
        }
        return nil
    }

    /// Single-consumer drain loop running exclusively on `ioQueue`.
    private func drainConsumerLoop() {
        while true {
            var batch: [LogEvent] = []
            queueLock.lock()
            if pendingEvents.isEmpty {
                isConsumerScheduled = false
                let waitersToFire = popSatisfiedWaitersLocked()
                queueLock.unlock()
                for w in waitersToFire { w() }
                return
            }
            let take = min(capacityConfig.drainBatchSize, pendingEvents.count)
            batch = Array(pendingEvents.prefix(take))
            pendingEvents.removeFirst(take)
            var removedBytes = 0
            for ev in batch { removedBytes += ev.estimatedMemoryBytes }
            pendingBytes = max(0, pendingBytes - removedBytes)
            queueLock.unlock()

            // Perform all encoding & physical disk I/O OUTSIDE queueLock
            var bytesWritten = 0
            var didError = false
            do {
                if let customWriter {
                    bytesWritten = try customWriter.writeBatch(batch)
                } else {
                    bytesWritten = try writeEventsToFileLocked(batch)
                }
            } catch {
                didError = true
            }

            let highestBatchId = batch.last?.id ?? 0
            queueLock.lock()
            if didError {
                writeErrorCount &+= 1
            } else {
                writtenEventCount &+= UInt64(batch.count)
                writtenBytesTotal &+= UInt64(max(0, bytesWritten))
            }
            if highestBatchId > lastWrittenEventId {
                lastWrittenEventId = highestBatchId
            }
            let waitersToFire = popSatisfiedWaitersLocked()
            queueLock.unlock()
            for w in waitersToFire { w() }
        }
    }

    private func popSatisfiedWaitersLocked() -> [() -> Void] {
        guard !flushWaiters.isEmpty else { return [] }
        var ready: [() -> Void] = []
        var remaining: [(watermark: UInt64, completion: () -> Void)] = []
        for entry in flushWaiters {
            if lastWrittenEventId >= entry.watermark || (pendingEvents.isEmpty && !isConsumerScheduled) {
                ready.append(entry.completion)
            } else {
                remaining.append(entry)
            }
        }
        flushWaiters = remaining
        return ready
    }

    // MARK: - Explicit Flush Semantics

    /// Non-blocking hint to ensure the single background consumer is awake. Safe on any thread including RT/main.
    func requestFlush() {
        var shouldSchedule = false
        queueLock.lock()
        if !pendingEvents.isEmpty && !isConsumerScheduled {
            isConsumerScheduled = true
            shouldSchedule = true
        }
        queueLock.unlock()

        if shouldSchedule {
            ioQueue.async { [weak self] in
                self?.drainConsumerLoop()
            }
        }
    }

    /// Asynchronously notifies `completion` once all events enqueued prior to this call have been processed.
    /// Never blocks the caller thread.
    func flushAsync(completion: @escaping () -> Void) {
        var alreadySatisfied = false
        var shouldSchedule = false
        queueLock.lock()
        let watermark = lastEnqueuedEventId
        if pendingEvents.isEmpty && !isConsumerScheduled && lastWrittenEventId >= watermark {
            alreadySatisfied = true
        } else {
            flushWaiters.append((watermark, completion))
            if !isConsumerScheduled {
                isConsumerScheduled = true
                shouldSchedule = true
            }
        }
        queueLock.unlock()

        if alreadySatisfied {
            ioQueue.async { [weak self] in
                if let customWriter = self?.customWriter {
                    try? customWriter.flush()
                }
                completion()
            }
            return
        }
        if shouldSchedule {
            ioQueue.async { [weak self] in
                self?.drainConsumerLoop()
            }
        }
    }

    /// Waits with a bounded timeout for all currently queued events to reach disk.
    /// MUST ONLY be called from background export queues or unit tests — NEVER from streaming/RT/main threads.
    @discardableResult
    func flushForExport(timeout: TimeInterval = 5.0) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        flushAsync {
            sem.signal()
        }
        return sem.wait(timeout: .now() + max(0.05, timeout)) == .success
    }

    func updatePolicy(_ newPolicy: LogRetentionPolicy) {
        ioQueue.async { [weak self] in
            self?.policy = newPolicy
            self?.cleanupExpiredAndOversizedLocked()
        }
    }

    func pipelineStats() -> PipelineRuntimeStats {
        queueLock.lock()
        let stats = PipelineRuntimeStats(
            currentQueueEventCount: pendingEvents.count,
            currentQueueBytes: pendingBytes,
            peakQueueEventCount: peakQueueEventCount,
            peakQueueBytes: peakQueueBytes,
            droppedTraceCount: droppedByLevel[.trace] ?? 0,
            droppedDebugCount: droppedByLevel[.debug] ?? 0,
            droppedInfoCount: droppedByLevel[.info] ?? 0,
            droppedWarnCount: droppedByLevel[.warn] ?? 0,
            droppedErrorCount: droppedByLevel[.error] ?? 0,
            writtenEventCount: writtenEventCount,
            writtenBytesTotal: writtenBytesTotal,
            writeErrorCount: writeErrorCount,
            activeScheduledConsumers: isConsumerScheduled ? 1 : 0,
            consumerBacklogCount: pendingEvents.count
        )
        queueLock.unlock()
        return stats
    }

    // MARK: - Per-Run Metadata Persistence (Historical Build & Session Accuracy)

    func saveRunMetadataAsync(_ metadata: PersistedRunMetadata) {
        ioQueue.async { [weak self] in
            self?.saveRunMetadataLocked(metadata)
        }
    }

    func saveRunMetadataSyncForTesting(_ metadata: PersistedRunMetadata) {
        ioQueue.sync {
            saveRunMetadataLocked(metadata)
        }
    }

    func loadRunMetadata(forAppInstanceId instanceId: String) -> PersistedRunMetadata? {
        ioQueue.sync {
            let url = runsDirectory.appendingPathComponent("run-\(instanceId).json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(PersistedRunMetadata.self, from: data)
        }
    }

    func loadAllRunMetadata() -> [PersistedRunMetadata] {
        ioQueue.sync {
            prepareDirectories()
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: runsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }
            let sorted = urls.filter { $0.pathExtension == "json" }.sorted { lhs, rhs in
                let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lm > rm
            }
            return sorted.compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(PersistedRunMetadata.self, from: data)
            }
        }
    }

    private func saveRunMetadataLocked(_ metadata: PersistedRunMetadata) {
        prepareDirectories()
        let url = runsDirectory.appendingPathComponent("run-\(metadata.appInstanceId).json")
        do {
            let data = try encoder.encode(metadata)
            try data.write(to: url, options: [.atomic])
            applyFileSecurityAttributes(to: url)
            pruneRunMetadataLocked()
        } catch {
            queueLock.lock()
            writeErrorCount &+= 1
            queueLock.unlock()
        }
    }

    private func pruneRunMetadataLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: runsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let jsonFiles = urls.filter { $0.pathExtension == "json" }.sorted { lhs, rhs in
            let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lm > rm
        }
        if jsonFiles.count > capacityConfig.maxRunMetadataFiles {
            for old in jsonFiles.dropFirst(capacityConfig.maxRunMetadataFiles) {
                try? fm.removeItem(at: old)
            }
        }
    }

    // MARK: - Query & Maintenance (Never Called Synchronously from RT Threads)

    func listLogFiles() -> [StoredLogFileInfo] {
        ioQueue.sync {
            listLogFilesLocked()
        }
    }

    /// Reads storage usage stats asynchronously so UI/main threads never block waiting on ioQueue.
    func fetchStorageStatsAsync(completion: @escaping (LogStorageStats) -> Void) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let stats = self.computeStorageStatsLocked()
            DispatchQueue.main.async {
                completion(stats)
            }
        }
    }

    func storageStats() -> LogStorageStats {
        ioQueue.sync {
            computeStorageStatsLocked()
        }
    }

    private func computeStorageStatsLocked() -> LogStorageStats {
        let logFiles = listLogFilesLocked()
        let logBytes = logFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let runBytes = directorySizeLocked(runsDirectory)
        let metricsBytes = directorySizeLocked(metricsDirectory)
        let exportBytes = directorySizeLocked(exportsDirectory)
        queueLock.lock()
        let errs = writeErrorCount
        queueLock.unlock()
        return LogStorageStats(
            totalBytes: logBytes + runBytes + metricsBytes + exportBytes,
            logBytes: logBytes,
            runMetadataBytes: runBytes,
            metricsBytes: metricsBytes,
            exportTempBytes: exportBytes,
            fileCount: logFiles.count,
            writeErrorCount: errs,
            corruptedLineCount: corruptedLineCount
        )
    }

    /// Streams lines from a JSONL file without holding redundant full-file string copies,
    /// skipping partial/corrupted trailing lines cleanly.
    func readEvents(from fileURL: URL, limit: Int? = nil) -> (events: [LogEvent], skippedCorruptedLines: Int) {
        ioQueue.sync {
            var events: [LogEvent] = []
            let skipped = (try? forEachEventInJSONLFileLocked(fileURL) { event in
                events.append(event)
            }) ?? 0
            if let limit, events.count > limit {
                events = Array(events.suffix(limit))
            }
            return (events, skipped)
        }
    }

    /// Streams events from multiple files applying `filter` line-by-line to minimize peak memory during export.
    /// Both `filter` and `onEvent` remain strictly non-escaping and execute synchronously on `ioQueue`.
    func streamEvents(
        files: [URL],
        filter: (LogEvent) -> Bool,
        onEvent: (LogEvent) throws -> Void
    ) throws -> (matchedCount: Int, skippedCorruptedLines: Int) {
        var matched = 0
        var totalSkipped = 0

        try ioQueue.sync {
            for url in files {
                let skipped = try forEachEventInJSONLFileLocked(url) { ev in
                    guard filter(ev) else { return }
                    try onEvent(ev)
                    matched += 1
                }
                totalSkipped += skipped
            }
        }
        return (matched, totalSkipped)
    }

    func deleteLogFile(_ fileURL: URL) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.activeFileURL == fileURL {
                try? self.activeFileHandle?.close()
                self.activeFileHandle = nil
                self.activeFileURL = nil
                self.activeFileSize = 0
            }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    /// Lists all persisted `.zip` diagnostic archives in `exportsDirectory`, newest first.
    /// Ignores transient `work-*` staging directories and non-regular files.
    func listExportedArchives() -> [StoredExportArchiveInfo] {
        ioQueue.sync {
            let fm = FileManager.default
            guard let urls = try? fm.contentsOfDirectory(
                at: exportsDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            return urls.compactMap { url -> StoredExportArchiveInfo? in
                guard url.pathExtension.lowercased() == "zip" else { return nil }
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey])
                guard vals?.isRegularFile == true else { return nil }
                let size = Int64(vals?.fileSize ?? 0)
                let modified = vals?.contentModificationDate ?? .distantPast
                let created = vals?.creationDate ?? modified
                return StoredExportArchiveInfo(
                    url: url,
                    name: url.lastPathComponent,
                    sizeBytes: size,
                    createdAt: created,
                    modifiedAt: modified
                )
            }
            .sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt {
                    return lhs.modifiedAt > rhs.modifiedAt
                }
                return lhs.name > rhs.name
            }
        }
    }

    /// Deletes a single exported ZIP archive after verifying it resides inside `exportsDirectory`.
    func deleteExportedArchive(_ archiveURL: URL) throws {
        try ioQueue.sync {
            let standardizedRoot = exportsDirectory.standardizedFileURL.path
            let standardizedTarget = archiveURL.standardizedFileURL.path
            let prefix = standardizedRoot.hasSuffix("/") ? standardizedRoot : standardizedRoot + "/"
            guard standardizedTarget.hasPrefix(prefix), archiveURL.pathExtension.lowercased() == "zip" else {
                throw NSError(
                    domain: "VoidLink.DiagnosticsStorage",
                    code: 403,
                    userInfo: [NSLocalizedDescriptionKey: "Refused to delete file outside diagnostic exports directory."]
                )
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: standardizedTarget) {
                try fm.removeItem(at: archiveURL)
            }
        }
    }

    func clearAllLogs(completion: (() -> Void)? = nil) {
        queueLock.lock()
        pendingEvents.removeAll(keepingCapacity: true)
        pendingBytes = 0
        queueLock.unlock()

        ioQueue.async { [weak self] in
            guard let self else { return }
            try? self.activeFileHandle?.close()
            self.activeFileHandle = nil
            self.activeFileURL = nil
            self.activeFileSize = 0
            self.rotationIndex = 0
            let fm = FileManager.default
            for dir in [self.logsDirectory, self.runsDirectory, self.metricsDirectory, self.exportsDirectory] {
                if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for item in items {
                        try? fm.removeItem(at: item)
                    }
                }
            }
            if let completion {
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    func cleanupStaleExports() {
        ioQueue.async { [weak self] in
            self?.cleanupStaleExportsLocked()
        }
    }

    func enforceExportWorkspaceBudget() {
        ioQueue.sync {
            enforceExportWorkspaceBudgetLocked()
        }
    }

    // MARK: - Internal File Writer (ioQueue only)

    private func prepareDirectories() {
        let fm = FileManager.default
        for dir in [rootDirectory, logsDirectory, runsDirectory, metricsDirectory, exportsDirectory] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            applyFileSecurityAttributes(to: dir)
        }
    }

    private func applyFileSecurityAttributes(to url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
#if !os(tvOS) && !os(macOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
#endif
    }

    private func ensureActiveFileHandleLocked() throws -> FileHandle {
        if let handle = activeFileHandle, let url = activeFileURL,
           FileManager.default.fileExists(atPath: url.path) {
            return handle
        }
        prepareDirectories()
        rotationIndex += 1
        let fileName = String(format: "%@-%03d.jsonl", currentRunPrefix, rotationIndex)
        let url = logsDirectory.appendingPathComponent(fileName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        applyFileSecurityAttributes(to: url)
        let handle = try FileHandle(forWritingTo: url)
        let endOffset = try handle.seekToEnd()
        activeFileURL = url
        activeFileHandle = handle
        activeFileSize = Int64(endOffset)
        return handle
    }

    private func writeEventsToFileLocked(_ events: [LogEvent]) throws -> Int {
        guard !events.isEmpty else { return 0 }
        var buffer = Data()
        buffer.reserveCapacity(events.count * 256)
        for event in events {
            if let line = try? encoder.encode(event) {
                buffer.append(line)
                buffer.append(0x0A)
            }
        }
        guard !buffer.isEmpty else { return 0 }

        var didRotate = false
        if activeFileSize > 0 && (activeFileSize + Int64(buffer.count)) > policy.maxSingleFileBytes {
            try? activeFileHandle?.close()
            activeFileHandle = nil
            activeFileURL = nil
            activeFileSize = 0
            didRotate = true
        }

        let handle = try ensureActiveFileHandleLocked()
        try handle.write(contentsOf: buffer)
        activeFileSize += Int64(buffer.count)

        if activeFileSize >= policy.maxSingleFileBytes {
            try? activeFileHandle?.close()
            activeFileHandle = nil
            activeFileURL = nil
            activeFileSize = 0
            cleanupExpiredAndOversizedLocked()
        } else if didRotate {
            cleanupExpiredAndOversizedLocked()
        }
        return buffer.count
    }

    private func listLogFilesLocked() -> [StoredLogFileInfo] {
        prepareDirectories()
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
            let name = url.lastPathComponent
            let isCurrent = name.hasPrefix(currentRunPrefix)
            // Filename pattern: run-YYYYMMDD-HHMMSS-<instance8>-NNN.jsonl
            var instanceHint: String? = nil
            let parts = name.replacingOccurrences(of: ".jsonl", with: "").split(separator: "-")
            if parts.count >= 5 {
                instanceHint = String(parts[3])
            }
            result.append(StoredLogFileInfo(
                url: url,
                name: name,
                sizeBytes: size,
                modifiedAt: modified,
                isCurrentRun: isCurrent,
                appInstanceIdHint: instanceHint
            ))
        }
        return result.sorted {
            if $0.modifiedAt != $1.modifiedAt {
                return $0.modifiedAt > $1.modifiedAt
            }
            return $0.name > $1.name
        }
    }

    private func cleanupExpiredAndOversizedLocked() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-TimeInterval(max(1, policy.maxFileAgeDays) * 86_400))
        var files = listLogFilesLocked()

        var remaining: [StoredLogFileInfo] = []
        for file in files {
            if file.url != activeFileURL && file.modifiedAt < cutoff {
                try? fm.removeItem(at: file.url)
            } else {
                remaining.append(file)
            }
        }
        files = remaining

        while files.count > max(1, policy.maxFileCount) {
            if let victimIndex = files.lastIndex(where: { $0.url != activeFileURL }) {
                let victim = files.remove(at: victimIndex)
                try? fm.removeItem(at: victim.url)
            } else {
                break
            }
        }

        let reservedOther = directorySizeLocked(metricsDirectory) + directorySizeLocked(runsDirectory)
        let maxLogBytes = max(1024 * 1024, policy.maxTotalBytes - reservedOther)
        var total = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        while total > maxLogBytes && files.count > 1 {
            if let victimIndex = files.lastIndex(where: { $0.url != activeFileURL }) {
                let victim = files.remove(at: victimIndex)
                try? fm.removeItem(at: victim.url)
                total -= victim.sizeBytes
            } else {
                break
            }
        }
    }

    private func cleanupStaleExportsLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: exportsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let tempWorkCutoff = Date().addingTimeInterval(-3600)
        let archiveRetentionCutoff = Date().addingTimeInterval(-Double(max(1, policy.maxFileAgeDays)) * 86400.0)
        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            let modified = vals?.contentModificationDate ?? .distantPast
            let isTempWorkDir = (vals?.isDirectory == true) && url.lastPathComponent.hasPrefix("work-")
            if isTempWorkDir {
                if modified < tempWorkCutoff {
                    try? fm.removeItem(at: url)
                }
            } else if modified < archiveRetentionCutoff {
                try? fm.removeItem(at: url)
            }
        }
        enforceExportWorkspaceBudgetLocked()
    }

    private func enforceExportWorkspaceBudgetLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: exportsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries = urls.map { url -> (url: URL, modified: Date, size: Int64) in
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (url, vals?.contentModificationDate ?? .distantPast, Int64(vals?.fileSize ?? 0))
        }.sorted { $0.modified < $1.modified }

        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        while total > capacityConfig.maxExportTempBytes && !entries.isEmpty {
            let oldest = entries.removeFirst()
            try? fm.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    /// Synchronously streams decoded JSONL events from a single file without allocating an
    /// intermediate `[LogEvent]` array. Stops immediately and propagates if `body` throws.
    private func forEachEventInJSONLFileLocked(
        _ fileURL: URL,
        body: (LogEvent) throws -> Void
    ) throws -> Int {
        guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), !data.isEmpty else {
            return 0
        }
        var skipped = 0
        defer {
            if skipped > 0 {
                corruptedLineCount &+= UInt64(skipped)
            }
        }

        var lineStart = data.startIndex
        let newline: UInt8 = 0x0A

        func processSlice(_ slice: Data) throws {
            guard !slice.isEmpty else { return }
            if let event = try? decoder.decode(LogEvent.self, from: slice) {
                try body(event)
            } else {
                skipped += 1
            }
        }

        while lineStart < data.endIndex {
            if let nlIndex = data[lineStart..<data.endIndex].firstIndex(of: newline) {
                try processSlice(data[lineStart..<nlIndex])
                lineStart = data.index(after: nlIndex)
            } else {
                try processSlice(data[lineStart..<data.endIndex])
                break
            }
        }

        return skipped
    }

    private func directorySizeLocked(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for url in items {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
