//
//  GridSnapEngine.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Configuration & Persistence

struct GridSnapConfiguration: Codable, Equatable {
    static let spacingPresets: [CGFloat] = [4, 8, 16, 24, 32, 48, 64]
    static let minSpacing: CGFloat = 2
    static let maxSpacing: CGFloat = 256
    static let minThreshold: CGFloat = 1
    static let maxThreshold: CGFloat = 32

    var showGrid: Bool
    var snapToGridEnabled: Bool
    var gridSpacing: CGFloat
    var smartGuidelinesEnabled: Bool
    var snapCenterEnabled: Bool
    var snapEdgesEnabled: Bool
    var snapSizeEnabled: Bool
    var snapThreshold: CGFloat
    var hapticFeedbackEnabled: Bool

    init(
        showGrid: Bool = false,
        snapToGridEnabled: Bool = false,
        gridSpacing: CGFloat = 16,
        smartGuidelinesEnabled: Bool = true,
        snapCenterEnabled: Bool = true,
        snapEdgesEnabled: Bool = true,
        snapSizeEnabled: Bool = true,
        snapThreshold: CGFloat = 6,
        hapticFeedbackEnabled: Bool = true
    ) {
        self.showGrid = showGrid
        self.snapToGridEnabled = snapToGridEnabled
        self.gridSpacing = Self.clampedSpacing(gridSpacing)
        self.smartGuidelinesEnabled = smartGuidelinesEnabled
        self.snapCenterEnabled = snapCenterEnabled
        self.snapEdgesEnabled = snapEdgesEnabled
        self.snapSizeEnabled = snapSizeEnabled
        self.snapThreshold = Self.clampedThreshold(snapThreshold)
        self.hapticFeedbackEnabled = hapticFeedbackEnabled
    }

    static func clampedSpacing(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 16 }
        return min(max(value, minSpacing), maxSpacing)
    }

    static func clampedThreshold(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 6 }
        return min(max(value, minThreshold), maxThreshold)
    }
}

@objcMembers
final class GridSnapPreferences: NSObject {
    static let shared = GridSnapPreferences()
    static let didChangeNotification = Notification.Name("LayoutEditorGridSettingsChanged")

    private static let defaultsKey = "VoidLink.LayoutEditor.GridSnapConfiguration"
    private let defaults: UserDefaults

    var configuration: GridSnapConfiguration {
        didSet {
            var sanitized = configuration
            sanitized.gridSpacing = GridSnapConfiguration.clampedSpacing(sanitized.gridSpacing)
            sanitized.snapThreshold = GridSnapConfiguration.clampedThreshold(sanitized.snapThreshold)
            if sanitized != configuration {
                configuration = sanitized
                return
            }
            if oldValue != configuration {
                persist()
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(GridSnapConfiguration.self, from: data) {
            self.configuration = GridSnapConfiguration(
                showGrid: decoded.showGrid,
                snapToGridEnabled: decoded.snapToGridEnabled,
                gridSpacing: decoded.gridSpacing,
                smartGuidelinesEnabled: decoded.smartGuidelinesEnabled,
                snapCenterEnabled: decoded.snapCenterEnabled,
                snapEdgesEnabled: decoded.snapEdgesEnabled,
                snapSizeEnabled: decoded.snapSizeEnabled,
                snapThreshold: decoded.snapThreshold,
                hapticFeedbackEnabled: decoded.hapticFeedbackEnabled
            )
        } else {
            self.configuration = GridSnapConfiguration()
        }
        super.init()
    }

    var showGrid: Bool {
        get { configuration.showGrid }
        set { configuration.showGrid = newValue }
    }

    var snapToGridEnabled: Bool {
        get { configuration.snapToGridEnabled }
        set { configuration.snapToGridEnabled = newValue }
    }

    var gridSpacing: CGFloat {
        get { configuration.gridSpacing }
        set { configuration.gridSpacing = GridSnapConfiguration.clampedSpacing(newValue) }
    }

    var smartGuidelinesEnabled: Bool {
        get { configuration.smartGuidelinesEnabled }
        set { configuration.smartGuidelinesEnabled = newValue }
    }

    var snapCenterEnabled: Bool {
        get { configuration.snapCenterEnabled }
        set { configuration.snapCenterEnabled = newValue }
    }

    var snapEdgesEnabled: Bool {
        get { configuration.snapEdgesEnabled }
        set { configuration.snapEdgesEnabled = newValue }
    }

    var snapSizeEnabled: Bool {
        get { configuration.snapSizeEnabled }
        set { configuration.snapSizeEnabled = newValue }
    }

    var snapThreshold: CGFloat {
        get { configuration.snapThreshold }
        set { configuration.snapThreshold = GridSnapConfiguration.clampedThreshold(newValue) }
    }

    func resetToDefaults() {
        configuration = GridSnapConfiguration()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Core Pure Snap Calculation & Hysteresis

enum SnapSource: Int, Equatable {
    case none = 0
    case smartCenter = 1
    case smartEdge = 2
    case gridCenter = 3
    case gridEdge = 4

    var isSmartGuideline: Bool {
        self == .smartCenter || self == .smartEdge
    }

    var isGrid: Bool {
        self == .gridCenter || self == .gridEdge
    }

    /// Lower rank wins ties deterministically.
    var priorityRank: Int {
        switch self {
        case .smartCenter: return 0
        case .smartEdge: return 1
        case .gridCenter: return 2
        case .gridEdge: return 3
        case .none: return 99
        }
    }
}

struct SnapTargetRect: Equatable {
    let rect: CGRect
    let identifier: String

    init(rect: CGRect, identifier: String = "") {
        self.rect = rect
        self.identifier = identifier
    }
}

struct SnapAxisLock: Equatable {
    let snappedCenterCoord: CGFloat
    let guideLineCoord: CGFloat
    let source: SnapSource

    init(snappedCenterCoord: CGFloat, guideLineCoord: CGFloat, source: SnapSource) {
        self.snappedCenterCoord = snappedCenterCoord
        self.guideLineCoord = guideLineCoord
        self.source = source
    }
}

struct SnapHysteresisState: Equatable {
    var lockX: SnapAxisLock?
    var lockY: SnapAxisLock?
    var lockedWidth: CGFloat?
    var lockedHeight: CGFloat?
    var lockedUniformScale: CGFloat?

    init(
        lockX: SnapAxisLock? = nil,
        lockY: SnapAxisLock? = nil,
        lockedWidth: CGFloat? = nil,
        lockedHeight: CGFloat? = nil,
        lockedUniformScale: CGFloat? = nil
    ) {
        self.lockX = lockX
        self.lockY = lockY
        self.lockedWidth = lockedWidth
        self.lockedHeight = lockedHeight
        self.lockedUniformScale = lockedUniformScale
    }

    mutating func reset() {
        lockX = nil
        lockY = nil
        lockedWidth = nil
        lockedHeight = nil
        lockedUniformScale = nil
    }
}

struct PositionSnapResult: Equatable {
    let snappedCenter: CGPoint
    let xSource: SnapSource
    let ySource: SnapSource
    let verticalGuideX: CGFloat?
    let horizontalGuideY: CGFloat?
    let didEnterNewSnapX: Bool
    let didEnterNewSnapY: Bool

    var didSnapX: Bool { xSource != .none }
    var didSnapY: Bool { ySource != .none }
    var didEnterAnyNewSnap: Bool { didEnterNewSnapX || didEnterNewSnapY }
}

struct SizeSnapResult: Equatable {
    let snappedSize: CGSize
    let didSnapWidth: Bool
    let didSnapHeight: Bool
    let didEnterNewSnap: Bool
}

enum GridSnapCalculator {
    private struct AxisCandidate {
        let snappedCenter: CGFloat
        let guideCoord: CGFloat
        let distance: CGFloat
        let source: SnapSource

        /// Effective score biases slightly toward smart guidelines when both a smart guide
        /// and a grid line are simultaneously inside threshold, avoiding jittery competition.
        var weightedScore: CGFloat {
            let smartBias: CGFloat = source.isSmartGuideline ? -1.25 : 0.0
            let centerBias: CGFloat = (source == .smartCenter || source == .gridCenter) ? -0.15 : 0.0
            return distance + smartBias + centerBias
        }
    }

    /// Release distance multiplier for hysteresis so minor finger jitter near a snap boundary
    /// does not rapidly toggle between snapped and unsnapped states.
    static func releaseThreshold(for snapThreshold: CGFloat) -> CGFloat {
        let clamped = GridSnapConfiguration.clampedThreshold(snapThreshold)
        return clamped + max(2.0, clamped * 0.45)
    }

    /// Computes a snapped center coordinate for a dragged component inside `canvasBounds`.
    static func snapPosition(
        proposedCenter: CGPoint,
        size: CGSize,
        canvasBounds: CGRect,
        peers: [SnapTargetRect],
        config: GridSnapConfiguration,
        state: inout SnapHysteresisState
    ) -> PositionSnapResult {
        let threshold = GridSnapConfiguration.clampedThreshold(config.snapThreshold)
        let releaseDist = releaseThreshold(for: threshold)
        let spacing = GridSnapConfiguration.clampedSpacing(config.gridSpacing)
        let halfW = max(0, size.width) * 0.5
        let halfH = max(0, size.height) * 0.5

        let xResolution = resolveAxis(
            proposedCenter: proposedCenter.x,
            halfExtent: halfW,
            canvasOrigin: canvasBounds.minX,
            canvasMin: canvasBounds.minX,
            canvasMax: canvasBounds.maxX,
            peerCoords: peers.map { ($0.rect.midX, $0.rect.minX, $0.rect.maxX) },
            spacing: spacing,
            threshold: threshold,
            releaseThreshold: releaseDist,
            config: config,
            previousLock: state.lockX
        )

        let yResolution = resolveAxis(
            proposedCenter: proposedCenter.y,
            halfExtent: halfH,
            canvasOrigin: canvasBounds.minY,
            canvasMin: canvasBounds.minY,
            canvasMax: canvasBounds.maxY,
            peerCoords: peers.map { ($0.rect.midY, $0.rect.minY, $0.rect.maxY) },
            spacing: spacing,
            threshold: threshold,
            releaseThreshold: releaseDist,
            config: config,
            previousLock: state.lockY
        )

        let didEnterNewX = xResolution.lock != nil && xResolution.lock != state.lockX
        let didEnterNewY = yResolution.lock != nil && yResolution.lock != state.lockY

        state.lockX = xResolution.lock
        state.lockY = yResolution.lock

        let clampedX: CGFloat
        let clampedY: CGFloat
        if canvasBounds.width > 0 {
            clampedX = min(max(xResolution.center, canvasBounds.minX), canvasBounds.maxX)
        } else {
            clampedX = xResolution.center
        }
        if canvasBounds.height > 0 {
            clampedY = min(max(yResolution.center, canvasBounds.minY), canvasBounds.maxY)
        } else {
            clampedY = yResolution.center
        }

        let result = PositionSnapResult(
            snappedCenter: CGPoint(x: clampedX, y: clampedY),
            xSource: xResolution.lock?.source ?? .none,
            ySource: yResolution.lock?.source ?? .none,
            verticalGuideX: xResolution.lock?.guideLineCoord,
            horizontalGuideY: yResolution.lock?.guideLineCoord,
            didEnterNewSnapX: didEnterNewX,
            didEnterNewSnapY: didEnterNewY
        )
        AppLogger.shared.trace(
            .layoutSnap,
            event: "layout.snap.position_evaluated",
            "Evaluated layout snap position",
            fields: [
                "proposed_x": .double(Double(proposedCenter.x)),
                "proposed_y": .double(Double(proposedCenter.y)),
                "snapped_x": .double(Double(result.snappedCenter.x)),
                "snapped_y": .double(Double(result.snappedCenter.y)),
                "x_source": .string(String(describing: result.xSource)),
                "y_source": .string(String(describing: result.ySource)),
                "peer_count": .int(Int64(peers.count)),
                "spacing": .double(Double(spacing)),
                "threshold": .double(Double(threshold)),
                "new_snap_x": .bool(didEnterNewX),
                "new_snap_y": .bool(didEnterNewY),
            ],
            rateLimitKey: "layout.snap.position",
            minInterval: AppLogger.shared.configurationStore.snapshot.traceSamplingIntervalSeconds
        )
        return result
    }

    /// Computes a snapped size during resizing.
    /// When `preserveAspectRatio` is true, width and height are NEVER snapped independently
    /// so the original `aspectRatio` (`width / height`) is strictly preserved.
    static func snapSize(
        proposedSize: CGSize,
        aspectRatio: CGFloat?,
        minSize: CGSize,
        maxSize: CGSize,
        preserveAspectRatio: Bool,
        config: GridSnapConfiguration,
        state: inout SnapHysteresisState
    ) -> SizeSnapResult {
        let clampedMinW = max(1, minSize.width)
        let clampedMinH = max(1, minSize.height)
        let clampedMaxW = max(clampedMinW, maxSize.width)
        let clampedMaxH = max(clampedMinH, maxSize.height)

        let safeRatio: CGFloat = {
            if let r = aspectRatio, r.isFinite, r > 0.0001 {
                return r
            }
            if proposedSize.height > 0.0001, proposedSize.width > 0.0001 {
                return proposedSize.width / proposedSize.height
            }
            return 1.0
        }()

        let clampProportional: (CGSize) -> CGSize = { raw in
            var w = min(max(raw.width, clampedMinW), clampedMaxW)
            var h = w / safeRatio
            if h < clampedMinH {
                h = clampedMinH
                w = h * safeRatio
            }
            if h > clampedMaxH {
                h = clampedMaxH
                w = h * safeRatio
            }
            if w < clampedMinW {
                w = clampedMinW
                h = w / safeRatio
            }
            if w > clampedMaxW {
                w = clampedMaxW
                h = w / safeRatio
            }
            return CGSize(width: w, height: h)
        }

        if !config.snapToGridEnabled || !config.snapSizeEnabled {
            state.lockedWidth = nil
            state.lockedHeight = nil
            state.lockedUniformScale = nil
            let clamped = preserveAspectRatio
                ? clampProportional(proposedSize)
                : CGSize(
                    width: min(max(proposedSize.width, clampedMinW), clampedMaxW),
                    height: min(max(proposedSize.height, clampedMinH), clampedMaxH)
                )
            return SizeSnapResult(snappedSize: clamped, didSnapWidth: false, didSnapHeight: false, didEnterNewSnap: false)
        }

        let spacing = GridSnapConfiguration.clampedSpacing(config.gridSpacing)
        let threshold = GridSnapConfiguration.clampedThreshold(config.snapThreshold)
        let releaseDist = releaseThreshold(for: threshold)

        if preserveAspectRatio {
            let baseClamped = clampProportional(proposedSize)

            // Keep existing proportional lock while within hysteresis band
            if let prevW = state.lockedWidth {
                let prevH = prevW / safeRatio
                let dist = max(abs(baseClamped.width - prevW), abs(baseClamped.height - prevH))
                if dist <= releaseDist,
                   prevW >= clampedMinW - 0.001, prevW <= clampedMaxW + 0.001,
                   prevH >= clampedMinH - 0.001, prevH <= clampedMaxH + 0.001 {
                    return SizeSnapResult(
                        snappedSize: CGSize(width: prevW, height: prevH),
                        didSnapWidth: true,
                        didSnapHeight: true,
                        didEnterNewSnap: false
                    )
                }
            }

            // Candidate 1: snap width to grid multiple and derive height from exact aspectRatio
            let gridW = max(spacing, (baseClamped.width / spacing).rounded() * spacing)
            let derivedH = gridW / safeRatio
            let candWValid = gridW >= clampedMinW - 0.001 && gridW <= clampedMaxW + 0.001
                && derivedH >= clampedMinH - 0.001 && derivedH <= clampedMaxH + 0.001
            let distW = abs(baseClamped.width - gridW)

            // Candidate 2: snap height to grid multiple and derive width from exact aspectRatio
            let gridH = max(spacing, (baseClamped.height / spacing).rounded() * spacing)
            let derivedW = gridH * safeRatio
            let candHValid = derivedW >= clampedMinW - 0.001 && derivedW <= clampedMaxW + 0.001
                && gridH >= clampedMinH - 0.001 && gridH <= clampedMaxH + 0.001
            let distH = abs(baseClamped.height - gridH)

            var chosenSize: CGSize?
            var didSnapW = false
            var didSnapH = false

            if candWValid && distW <= threshold && (!candHValid || distW <= distH) {
                chosenSize = CGSize(width: gridW, height: derivedH)
                didSnapW = true
                didSnapH = abs(derivedH - (derivedH / spacing).rounded() * spacing) < 0.01
            } else if candHValid && distH <= threshold {
                chosenSize = CGSize(width: derivedW, height: gridH)
                didSnapH = true
                didSnapW = abs(derivedW - (derivedW / spacing).rounded() * spacing) < 0.01
            }

            if let snapped = chosenSize {
                let isNew = state.lockedWidth == nil || abs((state.lockedWidth ?? 0) - snapped.width) > 0.01
                state.lockedWidth = snapped.width
                state.lockedHeight = snapped.height
                return SizeSnapResult(
                    snappedSize: snapped,
                    didSnapWidth: didSnapW,
                    didSnapHeight: didSnapH,
                    didEnterNewSnap: isNew
                )
            } else {
                state.lockedWidth = nil
                state.lockedHeight = nil
                return SizeSnapResult(
                    snappedSize: baseClamped,
                    didSnapWidth: false,
                    didSnapHeight: false,
                    didEnterNewSnap: false
                )
            }
        } else {
            // Non-proportional independent snapping
            let rawW = min(max(proposedSize.width, clampedMinW), clampedMaxW)
            let rawH = min(max(proposedSize.height, clampedMinH), clampedMaxH)

            let (snappedW, didSnapW, newW) = resolveScalarSizeSnap(
                raw: rawW, minVal: clampedMinW, maxVal: clampedMaxW,
                spacing: spacing, threshold: threshold, releaseDist: releaseDist,
                previousLock: state.lockedWidth
            )
            let (snappedH, didSnapH, newH) = resolveScalarSizeSnap(
                raw: rawH, minVal: clampedMinH, maxVal: clampedMaxH,
                spacing: spacing, threshold: threshold, releaseDist: releaseDist,
                previousLock: state.lockedHeight
            )

            state.lockedWidth = didSnapW ? snappedW : nil
            state.lockedHeight = didSnapH ? snappedH : nil

            return SizeSnapResult(
                snappedSize: CGSize(width: snappedW, height: snappedH),
                didSnapWidth: didSnapW,
                didSnapHeight: didSnapH,
                didEnterNewSnap: newW || newH
            )
        }
    }

    private static func resolveScalarSizeSnap(
        raw: CGFloat,
        minVal: CGFloat,
        maxVal: CGFloat,
        spacing: CGFloat,
        threshold: CGFloat,
        releaseDist: CGFloat,
        previousLock: CGFloat?
    ) -> (CGFloat, Bool, Bool) {
        if let prev = previousLock, abs(raw - prev) <= releaseDist, prev >= minVal - 0.001, prev <= maxVal + 0.001 {
            return (prev, true, false)
        }
        let nearest = max(spacing, (raw / spacing).rounded() * spacing)
        if abs(raw - nearest) <= threshold, nearest >= minVal - 0.001, nearest <= maxVal + 0.001 {
            let isNew = previousLock == nil || abs((previousLock ?? 0) - nearest) > 0.01
            return (nearest, true, isNew)
        }
        return (raw, false, false)
    }

    private static func resolveAxis(
        proposedCenter: CGFloat,
        halfExtent: CGFloat,
        canvasOrigin: CGFloat,
        canvasMin: CGFloat,
        canvasMax: CGFloat,
        peerCoords: [(mid: CGFloat, min: CGFloat, max: CGFloat)],
        spacing: CGFloat,
        threshold: CGFloat,
        releaseThreshold: CGFloat,
        config: GridSnapConfiguration,
        previousLock: SnapAxisLock?
    ) -> (center: CGFloat, lock: SnapAxisLock?) {
        var candidates: [AxisCandidate] = []
        let minEdge = proposedCenter - halfExtent
        let maxEdge = proposedCenter + halfExtent

        // 1. Smart alignment guidelines with peer components
        if config.smartGuidelinesEnabled {
            for peer in peerCoords {
                if config.snapCenterEnabled {
                    let distMid = abs(proposedCenter - peer.mid)
                    if distMid <= threshold {
                        candidates.append(AxisCandidate(
                            snappedCenter: peer.mid,
                            guideCoord: peer.mid,
                            distance: distMid,
                            source: .smartCenter
                        ))
                    }
                }
                if config.snapEdgesEnabled && halfExtent > 0 {
                    let edgePairs: [(CGFloat, CGFloat)] = [
                        (minEdge, peer.min),
                        (maxEdge, peer.max),
                        (minEdge, peer.max),
                        (maxEdge, peer.min),
                    ]
                    for (myEdge, peerEdge) in edgePairs {
                        let dist = abs(myEdge - peerEdge)
                        if dist <= threshold {
                            let delta = peerEdge - myEdge
                            candidates.append(AxisCandidate(
                                snappedCenter: proposedCenter + delta,
                                guideCoord: peerEdge,
                                distance: dist,
                                source: .smartEdge
                            ))
                        }
                    }
                }
            }
        }

        // 2. Canvas-relative grid snapping
        if config.snapToGridEnabled && spacing >= GridSnapConfiguration.minSpacing {
            if config.snapCenterEnabled {
                let gridCenter = nearestGridCoord(for: proposedCenter, origin: canvasOrigin, spacing: spacing)
                let dist = abs(proposedCenter - gridCenter)
                if dist <= threshold {
                    candidates.append(AxisCandidate(
                        snappedCenter: gridCenter,
                        guideCoord: gridCenter,
                        distance: dist,
                        source: .gridCenter
                    ))
                }
            }
            if config.snapEdgesEnabled && halfExtent > 0 {
                let nearestMin = nearestGridCoord(for: minEdge, origin: canvasOrigin, spacing: spacing)
                let distMin = abs(minEdge - nearestMin)
                if distMin <= threshold {
                    candidates.append(AxisCandidate(
                        snappedCenter: nearestMin + halfExtent,
                        guideCoord: nearestMin,
                        distance: distMin,
                        source: .gridEdge
                    ))
                }

                let nearestMax = nearestGridCoord(for: maxEdge, origin: canvasOrigin, spacing: spacing)
                let distMax = abs(maxEdge - nearestMax)
                if distMax <= threshold {
                    candidates.append(AxisCandidate(
                        snappedCenter: nearestMax - halfExtent,
                        guideCoord: nearestMax,
                        distance: distMax,
                        source: .gridEdge
                    ))
                }
            }
        }

        // Choose best candidate deterministically
        let bestCandidate = candidates.min { lhs, rhs in
            if abs(lhs.weightedScore - rhs.weightedScore) > 0.001 {
                return lhs.weightedScore < rhs.weightedScore
            }
            if lhs.source.priorityRank != rhs.source.priorityRank {
                return lhs.source.priorityRank < rhs.source.priorityRank
            }
            return lhs.guideCoord < rhs.guideCoord
        }

        // Hysteresis check: if we were already locked, keep lock while inside releaseThreshold
        // unless a strictly higher-priority candidate is very close (<= threshold * 0.5).
        if let prev = previousLock {
            let lockStillValid = (prev.source.isSmartGuideline && config.smartGuidelinesEnabled)
                || (prev.source.isGrid && config.snapToGridEnabled)
            let distToPrev = abs(proposedCenter - prev.snappedCenterCoord)
            if lockStillValid && distToPrev <= releaseThreshold {
                if let best = bestCandidate,
                   best.source.priorityRank < prev.source.priorityRank,
                   best.distance <= threshold * 0.5,
                   abs(best.snappedCenter - prev.snappedCenterCoord) > 0.01 {
                    let lock = SnapAxisLock(
                        snappedCenterCoord: best.snappedCenter,
                        guideLineCoord: best.guideCoord,
                        source: best.source
                    )
                    return (best.snappedCenter, lock)
                }
                // Check if the previous target itself is still valid (for grid it always exists; for smart guides verify target still present or close)
                if prev.source.isGrid || candidates.contains(where: { abs($0.snappedCenter - prev.snappedCenterCoord) <= 0.5 && $0.source == prev.source }) || distToPrev <= releaseThreshold {
                    return (prev.snappedCenterCoord, prev)
                }
            }
        }

        if let best = bestCandidate {
            let lock = SnapAxisLock(
                snappedCenterCoord: best.snappedCenter,
                guideLineCoord: best.guideCoord,
                source: best.source
            )
            return (best.snappedCenter, lock)
        }

        let clampedProposed = (canvasMax > canvasMin)
            ? min(max(proposedCenter, canvasMin), canvasMax)
            : proposedCenter
        return (clampedProposed, nil)
    }

    static func nearestGridCoord(for value: CGFloat, origin: CGFloat, spacing: CGFloat) -> CGFloat {
        let index = ((value - origin) / spacing).rounded()
        return origin + index * spacing
    }
}

// MARK: - Debounced Haptic Feedback

final class GridSnapHapticFeedback {
    static let shared = GridSnapHapticFeedback()
    private let cooldown: TimeInterval = 0.08
    private var lastTriggerTime: TimeInterval = 0
#if !os(tvOS)
    private let generator = UISelectionFeedbackGenerator()
#endif

    private init() {}

    func prepare() {
#if !os(tvOS)
        generator.prepare()
#endif
    }

    func triggerIfNeeded(didEnterNewSnap: Bool, enabled: Bool) {
        guard didEnterNewSnap, enabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastTriggerTime >= cooldown else { return }
        lastTriggerTime = now
#if !os(tvOS)
        generator.selectionChanged()
        generator.prepare()
#endif
    }
}

// MARK: - ObjC / Shared Runtime Coordinator Bridge

@objcMembers
final class GridSnapRuntimeCoordinator: NSObject {
    static let shared = GridSnapRuntimeCoordinator()

    private var dragState = SnapHysteresisState()
    private var resizeState = SnapHysteresisState()

    private(set) var lastVerticalGuideX: CGFloat = .nan
    private(set) var lastHorizontalGuideY: CGFloat = .nan
    private(set) var lastVerticalIsSmart: Bool = false
    private(set) var lastHorizontalIsSmart: Bool = false

    private override init() {
        super.init()
    }

    func beginDragSession() {
        dragState.reset()
        clearGuides()
        GridSnapHapticFeedback.shared.prepare()
    }

    func endDragSession() {
        dragState.reset()
        clearGuides()
    }

    func beginResizeSession() {
        resizeState.reset()
        GridSnapHapticFeedback.shared.prepare()
    }

    func endResizeSession() {
        resizeState.reset()
    }

    func clearGuides() {
        lastVerticalGuideX = .nan
        lastHorizontalGuideY = .nan
        lastVerticalIsSmart = false
        lastHorizontalIsSmart = false
    }

    @objc(snapDraggedWidgetWithProposedCenter:widgetSize:canvasBounds:peerRects:)
    func snapDraggedWidget(
        proposedCenter: CGPoint,
        widgetSize: CGSize,
        canvasBounds: CGRect,
        peerRects: [NSValue]
    ) -> CGPoint {
        let config = GridSnapPreferences.shared.configuration
        let peers = peerRects.enumerated().map { idx, val in
            SnapTargetRect(rect: val.cgRectValue, identifier: "peer_\(idx)")
        }
        let result = GridSnapCalculator.snapPosition(
            proposedCenter: proposedCenter,
            size: widgetSize,
            canvasBounds: canvasBounds,
            peers: peers,
            config: config,
            state: &dragState
        )

        lastVerticalGuideX = result.verticalGuideX ?? .nan
        lastHorizontalGuideY = result.horizontalGuideY ?? .nan
        lastVerticalIsSmart = result.xSource.isSmartGuideline
        lastHorizontalIsSmart = result.ySource.isSmartGuideline

        GridSnapHapticFeedback.shared.triggerIfNeeded(
            didEnterNewSnap: result.didEnterAnyNewSnap,
            enabled: config.hapticFeedbackEnabled
        )

        return result.snappedCenter
    }

    func snapResizedSize(
        proposedSize: CGSize,
        aspectRatio: CGFloat,
        minSize: CGSize,
        maxSize: CGSize,
        preserveAspectRatio: Bool
    ) -> CGSize {
        let config = GridSnapPreferences.shared.configuration
        let result = GridSnapCalculator.snapSize(
            proposedSize: proposedSize,
            aspectRatio: aspectRatio > 0 ? aspectRatio : nil,
            minSize: minSize,
            maxSize: maxSize,
            preserveAspectRatio: preserveAspectRatio,
            config: config,
            state: &resizeState
        )
        GridSnapHapticFeedback.shared.triggerIfNeeded(
            didEnterNewSnap: result.didEnterNewSnap,
            enabled: config.hapticFeedbackEnabled
        )
        return result.snappedSize
    }
}

// MARK: - Grid Overlay View (Edit Mode Only, Non-Interactive)

final class GridOverlayView: UIView {
    private let minorGridLayer = CAShapeLayer()
    private let majorGridLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()

    var gridSpacing: CGFloat = 16 {
        didSet {
            if abs(oldValue - gridSpacing) > 0.01 {
                rebuildGridPaths()
            }
        }
    }

    var canvasRect: CGRect = .zero {
        didSet {
            if oldValue != canvasRect {
                rebuildGridPaths()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        layer.zPosition = -1000

        minorGridLayer.fillColor = UIColor.clear.cgColor
        minorGridLayer.lineWidth = 1.0 / UIScreen.main.scale

        majorGridLayer.fillColor = UIColor.clear.cgColor
        majorGridLayer.lineWidth = max(1.0, 1.5 / UIScreen.main.scale)

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        borderLayer.lineDashPattern = [4, 4]

        layer.addSublayer(minorGridLayer)
        layer.addSublayer(majorGridLayer)
        layer.addSublayer(borderLayer)
        updateStrokeColors()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        minorGridLayer.frame = bounds
        majorGridLayer.frame = bounds
        borderLayer.frame = bounds
        rebuildGridPaths()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColors()
    }

    var hasRenderedGridPaths: Bool {
        minorGridLayer.path != nil || majorGridLayer.path != nil || borderLayer.path != nil
    }

    func applyPreferences(_ config: GridSnapConfiguration, canvasRect: CGRect, allowed: Bool = true) {
        let shouldShow = allowed && config.showGrid
        isHidden = !shouldShow
        self.gridSpacing = GridSnapConfiguration.clampedSpacing(config.gridSpacing)
        self.canvasRect = canvasRect
        rebuildGridPaths()
    }

    private func updateStrokeColors() {
        minorGridLayer.strokeColor = UIColor.white.withAlphaComponent(0.16).cgColor
        majorGridLayer.strokeColor = UIColor.systemTeal.withAlphaComponent(0.32).cgColor
        borderLayer.strokeColor = UIColor.systemTeal.withAlphaComponent(0.45).cgColor
    }

    private func rebuildGridPaths() {
        guard !isHidden else {
            minorGridLayer.path = nil
            majorGridLayer.path = nil
            borderLayer.path = nil
            return
        }

        let rect = (canvasRect.width > 0 && canvasRect.height > 0) ? canvasRect : bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let spacing = GridSnapConfiguration.clampedSpacing(gridSpacing)
        let minorPath = UIBezierPath()
        let majorPath = UIBezierPath()

        var col = 0
        var x = rect.minX
        while x <= rect.maxX + 0.01 {
            let target = (col % 4 == 0) ? majorPath : minorPath
            target.move(to: CGPoint(x: x, y: rect.minY))
            target.addLine(to: CGPoint(x: x, y: rect.maxY))
            col += 1
            x = rect.minX + CGFloat(col) * spacing
        }

        var row = 0
        var y = rect.minY
        while y <= rect.maxY + 0.01 {
            let target = (row % 4 == 0) ? majorPath : minorPath
            target.move(to: CGPoint(x: rect.minX, y: y))
            target.addLine(to: CGPoint(x: rect.maxX, y: y))
            row += 1
            y = rect.minY + CGFloat(row) * spacing
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        minorGridLayer.path = minorPath.cgPath
        majorGridLayer.path = majorPath.cgPath
        borderLayer.path = UIBezierPath(rect: rect).cgPath
        CATransaction.commit()
    }
}

// MARK: - Grid Settings Panel UI (iOS/iPadOS Layout Editor)

#if !os(tvOS)
final class GridSettingsViewController: UIViewController {
    private let preferences: GridSnapPreferences
    private let onChanged: (() -> Void)?

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()

    private let showGridSwitch = UISwitch()
    private let snapEnabledSwitch = UISwitch()
    private let smartGuidesSwitch = UISwitch()
    private let snapCenterSwitch = UISwitch()
    private let snapEdgesSwitch = UISwitch()
    private let snapSizeSwitch = UISwitch()
    private let hapticSwitch = UISwitch()

    private let spacingSegment = UISegmentedControl(items: GridSnapConfiguration.spacingPresets.map { "\(Int($0))" })
    private let customSpacingField = UITextField()
    private let thresholdSlider = UISlider()
    private let thresholdValueLabel = UILabel()

    init(preferences: GridSnapPreferences = .shared, onChanged: (() -> Void)? = nil) {
        self.preferences = preferences
        self.onChanged = onChanged
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        preferredContentSize = CGSize(width: 340, height: 470)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if #available(iOS 13.0, *) {
            view.backgroundColor = .systemBackground
        } else {
            view.backgroundColor = .white
        }
        setupUI()
        syncFromPreferences()
    }

    private func setupUI() {
        let headerBar = UIStackView()
        headerBar.axis = .horizontal
        headerBar.alignment = .center
        headerBar.distribution = .equalSpacing
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = LocalizationHelper.localizedString(forKey: "Grid & Snapping")
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)

        let closeButton = UIButton(type: .system)
        closeButton.setTitle(LocalizationHelper.localizedString(forKey: "Done"), for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        headerBar.addArrangedSubview(titleLabel)
        headerBar.addArrangedSubview(closeButton)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .onDrag

        stackView.axis = .vertical
        stackView.spacing = 12
        stackView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerBar)
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 4),
            stackView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
        ])

        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Show Grid"), toggle: showGridSwitch, action: #selector(toggleChanged))
        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Enable Grid Snap"), toggle: snapEnabledSwitch, action: #selector(toggleChanged))

        // Spacing presets + custom input
        let spacingHeader = UILabel()
        spacingHeader.text = LocalizationHelper.localizedString(forKey: "Grid Spacing (pt)")
        spacingHeader.font = .systemFont(ofSize: 14, weight: .medium)
        stackView.addArrangedSubview(spacingHeader)

        spacingSegment.addTarget(self, action: #selector(spacingPresetChanged), for: .valueChanged)
        stackView.addArrangedSubview(spacingSegment)

        let customRow = UIStackView()
        customRow.axis = .horizontal
        customRow.spacing = 8
        customRow.alignment = .center

        let customLabel = UILabel()
        customLabel.text = LocalizationHelper.localizedString(forKey: "Custom Spacing")
        customLabel.font = .systemFont(ofSize: 14)

        customSpacingField.borderStyle = .roundedRect
        customSpacingField.keyboardType = .decimalPad
        customSpacingField.placeholder = "16"
        customSpacingField.widthAnchor.constraint(equalToConstant: 78).isActive = true
        customSpacingField.addTarget(self, action: #selector(customSpacingCommitted), for: .editingDidEnd)

        let applyButton = UIButton(type: .system)
        applyButton.setTitle(LocalizationHelper.localizedString(forKey: "Apply"), for: .normal)
        applyButton.addTarget(self, action: #selector(customSpacingCommitted), for: .touchUpInside)

        customRow.addArrangedSubview(customLabel)
        customRow.addArrangedSubview(UIView())
        customRow.addArrangedSubview(customSpacingField)
        customRow.addArrangedSubview(applyButton)
        stackView.addArrangedSubview(customRow)

        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Smart Alignment Guides"), toggle: smartGuidesSwitch, action: #selector(toggleChanged))
        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Snap Component Center"), toggle: snapCenterSwitch, action: #selector(toggleChanged))
        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Snap Component Edges"), toggle: snapEdgesSwitch, action: #selector(toggleChanged))
        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Snap Component Size"), toggle: snapSizeSwitch, action: #selector(toggleChanged))
        addToggleRow(title: LocalizationHelper.localizedString(forKey: "Snap Haptic Feedback"), toggle: hapticSwitch, action: #selector(toggleChanged))

        // Threshold slider
        let thresholdRow = UIStackView()
        thresholdRow.axis = .horizontal
        thresholdRow.alignment = .center
        let thresholdTitle = UILabel()
        thresholdTitle.text = LocalizationHelper.localizedString(forKey: "Snap Distance Threshold")
        thresholdTitle.font = .systemFont(ofSize: 14)
        thresholdValueLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        thresholdRow.addArrangedSubview(thresholdTitle)
        thresholdRow.addArrangedSubview(UIView())
        thresholdRow.addArrangedSubview(thresholdValueLabel)
        stackView.addArrangedSubview(thresholdRow)

        thresholdSlider.minimumValue = Float(GridSnapConfiguration.minThreshold)
        thresholdSlider.maximumValue = 24
        thresholdSlider.addTarget(self, action: #selector(thresholdChanged), for: .valueChanged)
        stackView.addArrangedSubview(thresholdSlider)
    }

    private func addToggleRow(title: String, toggle: UISwitch, action: Selector) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15)
        label.numberOfLines = 2

        toggle.addTarget(self, action: action, for: .valueChanged)

        row.addArrangedSubview(label)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(toggle)
        stackView.addArrangedSubview(row)
    }

    private func syncFromPreferences() {
        let cfg = preferences.configuration
        showGridSwitch.isOn = cfg.showGrid
        snapEnabledSwitch.isOn = cfg.snapToGridEnabled
        smartGuidesSwitch.isOn = cfg.smartGuidelinesEnabled
        snapCenterSwitch.isOn = cfg.snapCenterEnabled
        snapEdgesSwitch.isOn = cfg.snapEdgesEnabled
        snapSizeSwitch.isOn = cfg.snapSizeEnabled
        hapticSwitch.isOn = cfg.hapticFeedbackEnabled

        if let idx = GridSnapConfiguration.spacingPresets.firstIndex(where: { abs($0 - cfg.gridSpacing) < 0.01 }) {
            spacingSegment.selectedSegmentIndex = idx
        } else {
            spacingSegment.selectedSegmentIndex = UISegmentedControl.noSegment
        }
        customSpacingField.text = "\(Int(cfg.gridSpacing.rounded()))"
        thresholdSlider.value = Float(cfg.snapThreshold)
        thresholdValueLabel.text = "\(Int(cfg.snapThreshold.rounded())) pt"
    }

    @objc private func toggleChanged() {
        var cfg = preferences.configuration
        cfg.showGrid = showGridSwitch.isOn
        cfg.snapToGridEnabled = snapEnabledSwitch.isOn
        cfg.smartGuidelinesEnabled = smartGuidesSwitch.isOn
        cfg.snapCenterEnabled = snapCenterSwitch.isOn
        cfg.snapEdgesEnabled = snapEdgesSwitch.isOn
        cfg.snapSizeEnabled = snapSizeSwitch.isOn
        cfg.hapticFeedbackEnabled = hapticSwitch.isOn
        preferences.configuration = cfg
        onChanged?()
    }

    @objc private func spacingPresetChanged() {
        let idx = spacingSegment.selectedSegmentIndex
        guard idx >= 0, idx < GridSnapConfiguration.spacingPresets.count else { return }
        let value = GridSnapConfiguration.spacingPresets[idx]
        preferences.gridSpacing = value
        customSpacingField.text = "\(Int(value))"
        onChanged?()
    }

    @objc private func customSpacingCommitted() {
        view.endEditing(true)
        guard let text = customSpacingField.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = Double(text) else {
            syncFromPreferences()
            return
        }
        let clamped = GridSnapConfiguration.clampedSpacing(CGFloat(parsed))
        preferences.gridSpacing = clamped
        syncFromPreferences()
        onChanged?()
    }

    @objc private func thresholdChanged() {
        let rounded = CGFloat(thresholdSlider.value.rounded())
        preferences.snapThreshold = rounded
        thresholdValueLabel.text = "\(Int(rounded)) pt"
        onChanged?()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
#endif
