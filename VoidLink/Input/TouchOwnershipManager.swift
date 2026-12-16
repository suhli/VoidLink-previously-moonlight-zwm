//
//  TouchOwnershipManager.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Touch Ownership Types

@objc enum TouchOwnership: Int {
    case systemOrUI = 0
    case widget = 1
    case pendingGesture = 2
    case gesture = 3
    case leftFloatingJoystick = 4
    case rightFloatingJoystick = 5
    case mouseOrNativeTouch = 6
    case ignored = 7
}

@objc enum FloatingJoystickSide: Int {
    case left = 0
    case right = 1
}

struct TrackedTouchState: Equatable {
    let touchId: UInt
    let initialLocation: CGPoint
    var currentLocation: CGPoint
    let beganTimestamp: TimeInterval
    var lastTimestamp: TimeInterval
    var ownership: TouchOwnership
    let initialSide: FloatingJoystickSide
    let sessionGeneration: UInt64

    init(
        touchId: UInt,
        initialLocation: CGPoint,
        currentLocation: CGPoint,
        beganTimestamp: TimeInterval,
        lastTimestamp: TimeInterval,
        ownership: TouchOwnership,
        initialSide: FloatingJoystickSide,
        sessionGeneration: UInt64
    ) {
        self.touchId = touchId
        self.initialLocation = initialLocation
        self.currentLocation = currentLocation
        self.beganTimestamp = beganTimestamp
        self.lastTimestamp = lastTimestamp
        self.ownership = ownership
        self.initialSide = initialSide
        self.sessionGeneration = sessionGeneration
    }

    var displacementFromStart: CGFloat {
        hypot(currentLocation.x - initialLocation.x, currentLocation.y - initialLocation.y)
    }
}

struct TouchArbitrationConfig: Equatable {
    var floatingJoystickEnabled: Bool
    var leftFloatingJoystickEnabled: Bool
    var rightFloatingJoystickEnabled: Bool
    var splitRatio: CGFloat
    var hasBoundMultiFingerGestures: Bool
    var maxGestureCoarrivalWindow: TimeInterval
    var maxGestureHorizontalSpacing: CGFloat
    var maxGestureVerticalDeviation: CGFloat
    var joystickEarlyCommitDisplacement: CGFloat

    init(
        floatingJoystickEnabled: Bool = false,
        leftFloatingJoystickEnabled: Bool = true,
        rightFloatingJoystickEnabled: Bool = true,
        splitRatio: CGFloat = 0.5,
        hasBoundMultiFingerGestures: Bool = false,
        maxGestureCoarrivalWindow: TimeInterval = 0.10,
        maxGestureHorizontalSpacing: CGFloat = 80.0,
        maxGestureVerticalDeviation: CGFloat = 45.0,
        joystickEarlyCommitDisplacement: CGFloat = 12.0
    ) {
        self.floatingJoystickEnabled = floatingJoystickEnabled
        self.leftFloatingJoystickEnabled = leftFloatingJoystickEnabled
        self.rightFloatingJoystickEnabled = rightFloatingJoystickEnabled
        self.splitRatio = min(max(splitRatio, 0.15), 0.85)
        self.hasBoundMultiFingerGestures = hasBoundMultiFingerGestures
        self.maxGestureCoarrivalWindow = max(0.02, maxGestureCoarrivalWindow)
        self.maxGestureHorizontalSpacing = max(20, maxGestureHorizontalSpacing)
        self.maxGestureVerticalDeviation = max(10, maxGestureVerticalDeviation)
        self.joystickEarlyCommitDisplacement = max(4, joystickEarlyCommitDisplacement)
    }
}

// MARK: - Pure, Deterministic Touch Ownership Arbitrator (Unit-Testable Core)

/// Manages per-touch ownership across System/UI, Widgets, Multi-Finger Gestures,
/// Floating Joysticks, and legacy Mouse/Native Touch handlers.
///
/// Priority order:
/// 1. System / UI reserved controls
/// 2. Valid hit Widget / Legacy OSC button
/// 3. Multi-finger Gesture (when bound & side-by-side criteria can be satisfied)
/// 4. Floating Joystick (left/right half, at most 1 touch per side, locked to initial side)
/// 5. Existing Mouse / Native Touch (disabled for finger touches when Floating Joystick is enabled)
final class TouchOwnershipArbitrator {
    var config: TouchArbitrationConfig
    private(set) var sessionGeneration: UInt64 = 1

    private var tracked: [UInt: TrackedTouchState] = [:]
    private(set) var leftJoystickTouchId: UInt?
    private(set) var rightJoystickTouchId: UInt?

    init(config: TouchArbitrationConfig = TouchArbitrationConfig()) {
        self.config = config
    }

    var activeTouches: [UInt: TrackedTouchState] {
        tracked
    }

    func state(for touchId: UInt) -> TrackedTouchState? {
        tracked[touchId]
    }

    func side(for point: CGPoint, in canvasBounds: CGRect) -> FloatingJoystickSide {
        let splitX = canvasBounds.minX + canvasBounds.width * config.splitRatio
        return point.x < splitX ? .left : .right
    }

    /// Registers a new touch and assigns its initial ownership according to priority rules.
    @discardableResult
    func registerTouchBegan(
        touchId: UInt,
        location: CGPoint,
        timestamp: TimeInterval,
        canvasBounds: CGRect,
        isSystemOrUI: Bool,
        isWidgetHit: Bool
    ) -> TrackedTouchState {
        let initialSide = side(for: location, in: canvasBounds)
        let assignedOwnership: TouchOwnership

        if isSystemOrUI {
            assignedOwnership = .systemOrUI
        } else if isWidgetHit {
            assignedOwnership = .widget
        } else if config.hasBoundMultiFingerGestures {
            // Check whether this touch should enter pendingGesture or immediately commit as a joystick touch.
            // Rule: Opposite-half single touches are dual-stick operations if they are far apart horizontally
            // (cannot satisfy side-by-side gesture spacing with existing pending touches).
            let existingPending = tracked.values.filter { $0.ownership == .pendingGesture }
            if !existingPending.isEmpty {
                // If there are already pending touches, check if this new touch could be side-by-side with any of them
                let couldPairSideBySide = existingPending.contains { peer in
                    abs(location.x - peer.initialLocation.x) <= config.maxGestureHorizontalSpacing * 2.1
                        && abs(location.y - peer.initialLocation.y) <= config.maxGestureVerticalDeviation * 1.35
                        && abs(timestamp - peer.beganTimestamp) <= config.maxGestureCoarrivalWindow
                }
                if couldPairSideBySide {
                    assignedOwnership = .pendingGesture
                } else {
                    // Clearly a separate-hand touch (e.g. dual-stick left + right): don't stall it!
                    assignedOwnership = fallbackBlankAreaOwnership(for: initialSide, touchId: touchId)
                }
            } else {
                // First blank-area touch while gestures are bound: enter bounded pendingGesture window
                // UNLESS another touch already holds a gesture (let new touch fall back or stay ignored).
                let hasConfirmedGesture = tracked.values.contains { $0.ownership == .gesture }
                if hasConfirmedGesture {
                    assignedOwnership = fallbackBlankAreaOwnership(for: initialSide, touchId: touchId)
                } else {
                    assignedOwnership = .pendingGesture
                }
            }
        } else {
            // Zero latency when no multi-finger gestures are bound!
            assignedOwnership = fallbackBlankAreaOwnership(for: initialSide, touchId: touchId)
        }

        let record = TrackedTouchState(
            touchId: touchId,
            initialLocation: location,
            currentLocation: location,
            beganTimestamp: timestamp,
            lastTimestamp: timestamp,
            ownership: assignedOwnership,
            initialSide: initialSide,
            sessionGeneration: sessionGeneration
        )
        tracked[touchId] = record
        AppLogger.shared.debug(
            .inputOwnership,
            event: "touch.owner.assigned",
            "Touch ownership assigned",
            fields: [
                "touch_id": .int(Int64(truncatingIfNeeded: touchId)),
                "owner": .string(String(describing: assignedOwnership)),
                "side": .string(initialSide == .left ? "left" : "right"),
                "is_system_ui": .bool(isSystemOrUI),
                "is_widget_hit": .bool(isWidgetHit),
                "active_count": .int(Int64(tracked.count)),
            ],
            operationId: "touch-\(touchId)"
        )
        if AppLogger.shared.configurationStore.snapshot.includeDetailedInputCoordinates {
            AppLogger.shared.trace(
                .inputTouch,
                event: "touch.began.coords",
                "Touch began coordinates",
                fields: [
                    "x": .double(Double(location.x)),
                    "y": .double(Double(location.y)),
                ],
                operationId: "touch-\(touchId)"
            )
        }
        return record
    }

    /// Updates touch position. If a solitary `.pendingGesture` touch has moved past
    /// `joystickEarlyCommitDisplacement` without a side-by-side partner, promotes it immediately
    /// to floating joystick (or mouse/native touch) to minimize joystick latency.
    @discardableResult
    func registerTouchMoved(
        touchId: UInt,
        location: CGPoint,
        timestamp: TimeInterval
    ) -> (state: TrackedTouchState, promotedFromPending: Bool)? {
        guard var record = tracked[touchId] else { return nil }
        record.currentLocation = location
        record.lastTimestamp = timestamp

        var promoted = false
        if record.ownership == .pendingGesture {
            let pendingCount = tracked.values.filter { $0.ownership == .pendingGesture }.count
            if pendingCount == 1 && record.displacementFromStart >= config.joystickEarlyCommitDisplacement {
                record.ownership = fallbackBlankAreaOwnership(for: record.initialSide, touchId: touchId)
                promoted = true
            }
        }

        tracked[touchId] = record
        if promoted {
            AppLogger.shared.debug(
                .inputOwnership,
                event: "touch.owner.promoted",
                "Pending gesture touch promoted to fallback owner on displacement",
                fields: [
                    "touch_id": .int(Int64(truncatingIfNeeded: touchId)),
                    "new_owner": .string(String(describing: record.ownership)),
                    "displacement": .double(Double(record.displacementFromStart)),
                ],
                operationId: "touch-\(touchId)"
            )
        }
        return (record, promoted)
    }

    /// Promotes a set of `.pendingGesture` touches to confirmed `.gesture` ownership.
    /// Already-confirmed joystick touches are NEVER stolen!
    @discardableResult
    func claimTouchesForGesture(_ touchIds: Set<UInt>) -> Set<UInt> {
        var claimed = Set<UInt>()
        for id in touchIds {
            guard var record = tracked[id], record.ownership == .pendingGesture else { continue }
            record.ownership = .gesture
            tracked[id] = record
            claimed.insert(id)
        }
        if !claimed.isEmpty {
            AppLogger.shared.debug(
                .inputOwnership,
                event: "touch.owner.gesture_claimed",
                "Claimed pending touches for confirmed gesture",
                fields: ["claimed_count": .int(Int64(claimed.count))]
            )
        }
        return claimed
    }

    /// Releases failed `.pendingGesture` touches back to normal fallback input (Floating Joystick
    /// or Mouse/Native Touch), preserving each touch's original `initialLocation` and current position!
    @discardableResult
    func releasePendingTouchesToFallback(_ touchIds: Set<UInt>) -> [TrackedTouchState] {
        var released: [TrackedTouchState] = []
        let sortedIds = touchIds.sorted { lhs, rhs in
            (tracked[lhs]?.beganTimestamp ?? 0) < (tracked[rhs]?.beganTimestamp ?? 0)
        }
        for id in sortedIds {
            guard var record = tracked[id], record.ownership == .pendingGesture else { continue }
            record.ownership = fallbackBlankAreaOwnership(for: record.initialSide, touchId: id)
            tracked[id] = record
            released.append(record)
        }
        if !released.isEmpty {
            AppLogger.shared.debug(
                .inputOwnership,
                event: "touch.owner.fallback_released",
                "Released pending gesture touches to fallback owners",
                fields: ["released_count": .int(Int64(released.count))]
            )
        }
        return released
    }

    /// Ends or cancels a touch and releases any floating joystick slot it held.
    @discardableResult
    func registerTouchEndedOrCancelled(touchId: UInt) -> TrackedTouchState? {
        guard let removed = tracked.removeValue(forKey: touchId) else { return nil }
        if leftJoystickTouchId == touchId {
            leftJoystickTouchId = nil
        }
        if rightJoystickTouchId == touchId {
            rightJoystickTouchId = nil
        }
        AppLogger.shared.debug(
            .inputOwnership,
            event: "touch.owner.ended",
            "Touch ended or cancelled and ownership released",
            fields: [
                "touch_id": .int(Int64(truncatingIfNeeded: touchId)),
                "prev_owner": .string(String(describing: removed.ownership)),
                "remaining_active": .int(Int64(tracked.count)),
            ],
            operationId: "touch-\(touchId)"
        )
        return removed
    }

    /// Resets all tracked touches and increments `sessionGeneration` so stale async tasks are invalidated.
    func resetAll() {
        let clearedCount = tracked.count
        sessionGeneration &+= 1
        tracked.removeAll()
        leftJoystickTouchId = nil
        rightJoystickTouchId = nil
        if clearedCount > 0 {
            AppLogger.shared.debug(
                .inputOwnership,
                event: "touch.owner.reset_all",
                "Reset all tracked touch ownership state",
                fields: [
                    "cleared_count": .int(Int64(clearedCount)),
                    "generation": .int(Int64(truncatingIfNeeded: sessionGeneration)),
                ]
            )
        }
    }

    func isGenerationCurrent(_ generation: UInt64) -> Bool {
        generation == sessionGeneration
    }

    private func fallbackBlankAreaOwnership(for side: FloatingJoystickSide, touchId: UInt) -> TouchOwnership {
        if config.floatingJoystickEnabled {
            switch side {
            case .left:
                if config.leftFloatingJoystickEnabled && (leftJoystickTouchId == nil || leftJoystickTouchId == touchId) {
                    leftJoystickTouchId = touchId
                    return .leftFloatingJoystick
                }
                return .ignored
            case .right:
                if config.rightFloatingJoystickEnabled && (rightJoystickTouchId == nil || rightJoystickTouchId == touchId) {
                    rightJoystickTouchId = touchId
                    return .rightFloatingJoystick
                }
                return .ignored
            }
        } else {
            return .mouseOrNativeTouch
        }
    }
}

// MARK: - Runtime ObjC-Accessible Touch Ownership Manager

@objcMembers
final class TouchOwnershipManager: NSObject {
    let arbitrator = TouchOwnershipArbitrator()
    private var liveTouchesById: [UInt: UITouch] = [:]

    @objc(touchIdentifierForTouch:)
    static func touchIdentifier(for touch: UITouch) -> UInt {
        UInt(bitPattern: Unmanaged.passUnretained(touch).toOpaque())
    }

    func liveTouch(for id: UInt) -> UITouch? {
        liveTouchesById[id]
    }

    @objc(updateConfigurationWithProfile:hasBoundGestures:maxCoarrivalWindow:maxHorizontalSpacing:maxVerticalDeviation:)
    func updateConfiguration(
        profile: OSCProfile,
        hasBoundGestures: Bool,
        maxCoarrivalWindow: TimeInterval,
        maxHorizontalSpacing: CGFloat,
        maxVerticalDeviation: CGFloat
    ) {
        arbitrator.config = TouchArbitrationConfig(
            floatingJoystickEnabled: profile.floatingJoystickEnabled,
            leftFloatingJoystickEnabled: profile.floatingLeftJoystickEnabled,
            rightFloatingJoystickEnabled: profile.floatingRightJoystickEnabled,
            splitRatio: profile.floatingJoystickSplitRatio,
            hasBoundMultiFingerGestures: hasBoundGestures,
            maxGestureCoarrivalWindow: maxCoarrivalWindow,
            maxGestureHorizontalSpacing: maxHorizontalSpacing,
            maxGestureVerticalDeviation: maxVerticalDeviation
        )
    }

    @objc(registerBeganTouch:inView:isSystemOrUI:isWidgetHit:)
    @discardableResult
    func registerBegan(
        touch: UITouch,
        in view: UIView,
        isSystemOrUI: Bool,
        isWidgetHit: Bool
    ) -> TouchOwnership {
        let id = Self.touchIdentifier(for: touch)
        liveTouchesById[id] = touch
        let loc = touch.location(in: view)
        let state = arbitrator.registerTouchBegan(
            touchId: id,
            location: loc,
            timestamp: touch.timestamp,
            canvasBounds: view.bounds,
            isSystemOrUI: isSystemOrUI,
            isWidgetHit: isWidgetHit
        )
        return state.ownership
    }

    @objc(ownershipForTouch:)
    func ownership(for touch: UITouch) -> TouchOwnership {
        let id = Self.touchIdentifier(for: touch)
        return arbitrator.state(for: id)?.ownership ?? .ignored
    }

    @objc(initialLocationForTouch:)
    func initialLocation(for touch: UITouch) -> CGPoint {
        let id = Self.touchIdentifier(for: touch)
        return arbitrator.state(for: id)?.initialLocation ?? .zero
    }

    @objc(beganTimestampForTouch:)
    func beganTimestamp(for touch: UITouch) -> TimeInterval {
        let id = Self.touchIdentifier(for: touch)
        return arbitrator.state(for: id)?.beganTimestamp ?? 0
    }

    @objc(registerMovedTouch:inView:)
    func registerMoved(touch: UITouch, in view: UIView) -> TouchOwnership {
        let id = Self.touchIdentifier(for: touch)
        liveTouchesById[id] = touch
        let loc = touch.location(in: view)
        return arbitrator.registerTouchMoved(touchId: id, location: loc, timestamp: touch.timestamp)?.state.ownership ?? .ignored
    }

    @objc(registerEndedOrCancelledTouch:)
    @discardableResult
    func registerEndedOrCancelled(touch: UITouch) -> TouchOwnership {
        let id = Self.touchIdentifier(for: touch)
        liveTouchesById.removeValue(forKey: id)
        return arbitrator.registerTouchEndedOrCancelled(touchId: id)?.ownership ?? .ignored
    }

    @objc(resetAll)
    func resetAll() {
        arbitrator.resetAll()
        liveTouchesById.removeAll()
    }
}
