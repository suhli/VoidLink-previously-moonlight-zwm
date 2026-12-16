//
//  LogConfiguration.swift
//  VoidLink
//
//  Serialized, generation-guarded runtime logging configuration store.
//  Eliminates timer/config races, re-entrant callback deadlocks, and test-global pollution.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import os

/// Immutable runtime snapshot of logging & diagnostics configuration.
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

// MARK: - Serialized, Generation-Guarded Runtime Configuration Store

/// Manages live logging configuration with:
/// - O(1) snapshot reads (`os_unfair_lock`) + fast atomic minimum level floor
/// - Serialized timer lifecycle guarded by a monotonic `generation` counter
/// - Callbacks and notifications dispatched OUTSIDE any lock on a dedicated serial notification queue
///   (preventing deadlocks, out-of-order notifications, and stale timer races)
final class LogConfigurationStore {
    static let configurationDidChangeNotification = Notification.Name("VLLogConfigurationDidChangeNotification")

    private var lock = os_unfair_lock_s()
    private var snapshotValue: LogConfigurationSnapshot = .default
    private var generationValue: UInt64 = 1
    private var activeTimerGeneration: UInt64 = 0
    private var expirationTimer: DispatchSourceTimer?

    private let timerQueue = DispatchQueue(label: "com.voidlink.diagnostics.config.timer", qos: .utility)
    private let notifyQueue = DispatchQueue(label: "com.voidlink.diagnostics.config.notify", qos: .utility)

    /// Injectable clock for deterministic unit tests (defaults to `Date()`).
    var nowProvider: () -> Date = { Date() }

    var onMinimumLevelChanged: ((DiagnosticsLogLevel) -> Void)?
    var onConfigurationChanged: ((LogConfigurationSnapshot, UInt64) -> Void)?
    var onAutoExpired: ((UInt64) -> Void)?

    deinit {
        os_unfair_lock_lock(&lock)
        expirationTimer?.cancel()
        expirationTimer = nil
        os_unfair_lock_unlock(&lock)
    }

    var snapshot: LogConfigurationSnapshot {
        os_unfair_lock_lock(&lock)
        let current = snapshotValue
        os_unfair_lock_unlock(&lock)
        return current
    }

    var generation: UInt64 {
        os_unfair_lock_lock(&lock)
        let gen = generationValue
        os_unfair_lock_unlock(&lock)
        return gen
    }

    @inline(__always)
    func isEnabled(level: DiagnosticsLogLevel, category: String) -> Bool {
        os_unfair_lock_lock(&lock)
        let current = snapshotValue
        os_unfair_lock_unlock(&lock)
        return current.isEnabled(level: level, category: category)
    }

    @discardableResult
    func update(_ mutate: (inout LogConfigurationSnapshot) -> Void) -> (snapshot: LogConfigurationSnapshot, generation: UInt64) {
        let now = nowProvider()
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
        generationValue &+= 1
        let newGen = generationValue
        let newMin = next.minimumEffectiveLevel
        let expiresAt = next.temporaryDiagnosticsExpiresAt

        // Replace timer atomically INSIDE lock with generation tag so an older timer
        // can NEVER cancel or expire a newer configuration.
        expirationTimer?.cancel()
        expirationTimer = nil
        activeTimerGeneration = 0

        var shouldExpireImmediately = false
        if next.detailedDiagnosticsEnabled, let expiresAt {
            let remaining = expiresAt.timeIntervalSince(now)
            if remaining <= 0 {
                shouldExpireImmediately = true
            } else {
                let timer = DispatchSource.makeTimerSource(queue: timerQueue)
                let scheduledGen = newGen
                timer.schedule(deadline: .now() + remaining)
                timer.setEventHandler { [weak self] in
                    _ = self?.handleTemporaryExpirationIfNeeded(expectedGeneration: scheduledGen)
                }
                expirationTimer = timer
                activeTimerGeneration = scheduledGen
                timer.resume()
            }
        }
        let minCb = onMinimumLevelChanged
        let cfgCb = onConfigurationChanged
        os_unfair_lock_unlock(&lock)

        minCb?(newMin)
        notifyQueue.async {
            cfgCb?(next, newGen)
            NotificationCenter.default.post(
                name: Self.configurationDidChangeNotification,
                object: self,
                userInfo: ["generation": newGen]
            )
        }

        if shouldExpireImmediately {
            _ = handleTemporaryExpirationIfNeeded(now: now, expectedGeneration: newGen)
        }
        return (next, newGen)
    }

    func resetToDefaults() {
        _ = update { config in
            config = .default
        }
    }

    @discardableResult
    func enableTemporaryDiagnostics(
        durationMinutes: Int? = nil,
        globalLevel: DiagnosticsLogLevel = .debug,
        categoryOverrides: [String: DiagnosticsLogLevel]? = nil,
        enableMetrics: Bool = true
    ) -> UInt64 {
        let now = nowProvider()
        let result = update { config in
            let minutes = max(1, min(durationMinutes ?? config.temporaryDurationMinutes, 240))
            config.detailedDiagnosticsEnabled = true
            config.globalLevel = globalLevel
            if let categoryOverrides {
                config.categoryOverrides = categoryOverrides
            }
            config.metricsCollectionEnabled = enableMetrics
            config.temporaryDurationMinutes = minutes
            config.temporaryDiagnosticsExpiresAt = now.addingTimeInterval(TimeInterval(minutes * 60))
        }
        return result.generation
    }

    func disableDetailedDiagnostics() {
        _ = update { config in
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
        _ = update { config in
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

    /// Deterministic expiration handler. If `expectedGeneration` is supplied (by a timer),
    /// stale callbacks whose generation no longer matches `generationValue` are ignored safely.
    @discardableResult
    func handleTemporaryExpirationIfNeeded(now: Date? = nil, expectedGeneration: UInt64? = nil) -> Bool {
        let checkTime = now ?? nowProvider()
        os_unfair_lock_lock(&lock)
        if let expectedGeneration, expectedGeneration != generationValue {
            os_unfair_lock_unlock(&lock)
            return false
        }
        guard snapshotValue.detailedDiagnosticsEnabled,
              let expiresAt = snapshotValue.temporaryDiagnosticsExpiresAt,
              checkTime >= expiresAt else {
            os_unfair_lock_unlock(&lock)
            return false
        }

        snapshotValue.detailedDiagnosticsEnabled = false
        snapshotValue.globalLevel = .info
        snapshotValue.categoryOverrides = [:]
        snapshotValue.metricsCollectionEnabled = false
        snapshotValue.includeDetailedInputCoordinates = false
        snapshotValue.temporaryDiagnosticsExpiresAt = nil
        generationValue &+= 1
        let expiredGen = generationValue
        let nextSnapshot = snapshotValue
        let newMin = snapshotValue.minimumEffectiveLevel

        expirationTimer?.cancel()
        expirationTimer = nil
        activeTimerGeneration = 0

        let minCb = onMinimumLevelChanged
        let cfgCb = onConfigurationChanged
        let expCb = onAutoExpired
        os_unfair_lock_unlock(&lock)

        minCb?(newMin)
        notifyQueue.async {
            expCb?(expiredGen)
            cfgCb?(nextSnapshot, expiredGen)
            NotificationCenter.default.post(
                name: Self.configurationDidChangeNotification,
                object: self,
                userInfo: ["generation": expiredGen, "auto_expired": true]
            )
        }
        return true
    }
}
