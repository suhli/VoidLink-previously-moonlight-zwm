//
//  LogConfiguration.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

/// Immutable runtime snapshot of logging & diagnostics configuration.
/// Safe to read across threads with minimal overhead.
struct LogConfigurationSnapshot: Codable, Equatable {
    var detailedDiagnosticsEnabled: Bool
    var globalLevel: DiagnosticsLogLevel
    /// Per-category or parent-category overrides (e.g. `"input": .debug`, `"input.touch": .trace`).
    var categoryOverrides: [String: DiagnosticsLogLevel]
    var metricsCollectionEnabled: Bool
    var metricsSampleIntervalSeconds: Double
    var traceSamplingIntervalMs: Int
    var includeDetailedInputCoordinates: Bool
    var temporaryDiagnosticsExpiresAt: Date?
    var temporaryDurationMinutes: Int
    var maxStorageBytes: Int64

    static let defaultMaxStorageBytes: Int64 = 24 * 1024 * 1024 // 24 MB total budget

    static let `default` = LogConfigurationSnapshot(
        detailedDiagnosticsEnabled: false,
        globalLevel: .info,
        categoryOverrides: [:],
        metricsCollectionEnabled: false,
        metricsSampleIntervalSeconds: 1.0,
        traceSamplingIntervalMs: 50,
        includeDetailedInputCoordinates: false,
        temporaryDiagnosticsExpiresAt: nil,
        temporaryDurationMinutes: 15,
        maxStorageBytes: defaultMaxStorageBytes
    )

    /// Lowest level that could possibly pass filtering across global or any category override.
    /// Used to update the atomic fast-path floor in C/ObjC/Swift.
    var minimumEffectiveLevel: DiagnosticsLogLevel {
        guard detailedDiagnosticsEnabled else {
            return max(globalLevel, .info)
        }
        var floorLevel = globalLevel
        for level in categoryOverrides.values where level < floorLevel {
            floorLevel = level
        }
        return floorLevel
    }

    /// Resolves effective threshold for a category following explicit precedence:
    /// 1. Exact child category override (most specific)
    /// 2. Parent category override (walking up dot-separated hierarchy)
    /// 3. Global level
    /// When `detailedDiagnosticsEnabled == false`, levels below `.info` are clamped to `.info`.
    func effectiveLevel(for category: String) -> DiagnosticsLogLevel {
        let normalized = category.lowercased()
        let rawEffective: DiagnosticsLogLevel
        if !categoryOverrides.isEmpty {
            let chain = LogCategory(normalized).hierarchyChain
            var matched: DiagnosticsLogLevel?
            for candidate in chain {
                if let override = categoryOverrides[candidate] {
                    matched = override
                    break
                }
            }
            rawEffective = matched ?? globalLevel
        } else {
            rawEffective = globalLevel
        }

        if !detailedDiagnosticsEnabled && rawEffective < .info {
            return .info
        }
        return rawEffective
    }

    func isEnabled(level: DiagnosticsLogLevel, category: String) -> Bool {
        level >= effectiveLevel(for: category)
    }

    var traceSamplingIntervalSeconds: TimeInterval {
        Double(traceSamplingIntervalMs) / 1000.0
    }

    var isTemporaryModeActive: Bool {
        guard detailedDiagnosticsEnabled, let expiresAt = temporaryDiagnosticsExpiresAt else {
            return false
        }
        return expiresAt > Date()
    }
}

// MARK: - Thread-Safe Runtime Configuration Store

/// Manages live logging configuration with an `os_unfair_lock`-protected immutable snapshot
/// and automatic expiry for temporary diagnostic sessions.
/// Detailed DEBUG/TRACE diagnostics are intentionally NOT persisted across app restarts by default.
final class LogConfigurationStore {
    static let configurationDidChangeNotification = Notification.Name("VLLogConfigurationDidChangeNotification")

    private var lock = os_unfair_lock_s()
    private var snapshotValue: LogConfigurationSnapshot = .default
    private var expirationTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "com.voidlink.diagnostics.config.timer", qos: .utility)

    var onMinimumLevelChanged: ((DiagnosticsLogLevel) -> Void)?
    var onAutoExpired: (() -> Void)?

    var snapshot: LogConfigurationSnapshot {
        os_unfair_lock_lock(&lock)
        let current = snapshotValue
        os_unfair_lock_unlock(&lock)
        return current
    }

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, category: String) -> Bool {
        os_unfair_lock_lock(&lock)
        let current = snapshotValue
        os_unfair_lock_unlock(&lock)
        return current.isEnabled(level: level, category: category)
    }

    func update(_ mutate: (inout LogConfigurationSnapshot) -> Void) {
        os_unfair_lock_lock(&lock)
        var next = snapshotValue
        mutate(&next)
        if next.metricsSampleIntervalSeconds < 0.25 {
            next.metricsSampleIntervalSeconds = 0.25
        }
        if next.traceSamplingIntervalMs < 10 {
            next.traceSamplingIntervalMs = 10
        }
        if next.maxStorageBytes < 4 * 1024 * 1024 {
            next.maxStorageBytes = 4 * 1024 * 1024
        }
        if !next.detailedDiagnosticsEnabled {
            next.temporaryDiagnosticsExpiresAt = nil
            next.includeDetailedInputCoordinates = false
        }
        snapshotValue = next
        let newMin = next.minimumEffectiveLevel
        let expiresAt = next.temporaryDiagnosticsExpiresAt
        os_unfair_lock_unlock(&lock)

        scheduleExpirationTimerIfNeeded(expiresAt: expiresAt)
        onMinimumLevelChanged?(newMin)
        NotificationCenter.default.post(name: Self.configurationDidChangeNotification, object: nil)
    }

    func resetToDefaults() {
        update { config in
            config = .default
        }
    }

    func enableTemporaryDiagnostics(
        durationMinutes: Int? = nil,
        globalLevel: DiagnosticsLogLevel = .debug,
        categoryOverrides: [String: DiagnosticsLogLevel]? = nil,
        enableMetrics: Bool = true
    ) {
        update { config in
            let minutes = max(1, min(durationMinutes ?? config.temporaryDurationMinutes, 240))
            config.detailedDiagnosticsEnabled = true
            config.globalLevel = globalLevel
            if let categoryOverrides {
                config.categoryOverrides = categoryOverrides
            }
            config.metricsCollectionEnabled = enableMetrics
            config.temporaryDurationMinutes = minutes
            config.temporaryDiagnosticsExpiresAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        }
    }

    func disableDetailedDiagnostics() {
        update { config in
            config.detailedDiagnosticsEnabled = false
            config.globalLevel = .info
            config.categoryOverrides = [:]
            config.metricsCollectionEnabled = false
            config.includeDetailedInputCoordinates = false
            config.temporaryDiagnosticsExpiresAt = nil
        }
    }

    func setCategoryOverride(_ category: String, level: DiagnosticsLogLevel?) {
        let key = category.lowercased()
        update { config in
            if let level {
                config.categoryOverrides[key] = level
                if level < .info {
                    config.detailedDiagnosticsEnabled = true
                }
            } else {
                config.categoryOverrides.removeValue(forKey: key)
            }
        }
    }

    /// Exposed for deterministic unit testing of temporary expiration.
    func handleTemporaryExpirationIfNeeded(now: Date = Date()) -> Bool {
        os_unfair_lock_lock(&lock)
        guard snapshotValue.detailedDiagnosticsEnabled,
              let expiresAt = snapshotValue.temporaryDiagnosticsExpiresAt,
              now >= expiresAt else {
            os_unfair_lock_unlock(&lock)
            return false
        }
        snapshotValue.detailedDiagnosticsEnabled = false
        snapshotValue.globalLevel = .info
        snapshotValue.categoryOverrides = [:]
        snapshotValue.metricsCollectionEnabled = false
        snapshotValue.includeDetailedInputCoordinates = false
        snapshotValue.temporaryDiagnosticsExpiresAt = nil
        let newMin = snapshotValue.minimumEffectiveLevel
        os_unfair_lock_unlock(&lock)

        cancelExpirationTimer()
        onMinimumLevelChanged?(newMin)
        onAutoExpired?()
        NotificationCenter.default.post(name: Self.configurationDidChangeNotification, object: nil)
        return true
    }

    private func scheduleExpirationTimerIfNeeded(expiresAt: Date?) {
        cancelExpirationTimer()
        guard let expiresAt else { return }
        let remaining = expiresAt.timeIntervalSinceNow
        if remaining <= 0 {
            _ = handleTemporaryExpirationIfNeeded()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + remaining)
        timer.setEventHandler { [weak self] in
            _ = self?.handleTemporaryExpirationIfNeeded()
        }
        expirationTimer = timer
        timer.resume()
    }

    private func cancelExpirationTimer() {
        expirationTimer?.cancel()
        expirationTimer = nil
    }
}
