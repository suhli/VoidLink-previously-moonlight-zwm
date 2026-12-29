//
//  GestureMappingController.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Gesture Mapping Data Model & Profile Persistence

enum MappedGestureKind: String, CaseIterable, Codable, Hashable {
    case twoFingerPress
    case threeFingerPress
    case twoFingerSwipeDown
    case threeFingerSwipeDown

    var requiredFingerCount: Int {
        switch self {
        case .twoFingerPress, .twoFingerSwipeDown: return 2
        case .threeFingerPress, .threeFingerSwipeDown: return 3
        }
    }

    var isSwipeDown: Bool {
        self == .twoFingerSwipeDown || self == .threeFingerSwipeDown
    }

    var isPress: Bool {
        self == .twoFingerPress || self == .threeFingerPress
    }

    var localizedTitle: String {
        switch self {
        case .twoFingerPress:
            return LocalizationHelper.localizedString(forKey: "Two-Finger Side-by-Side Press")
        case .threeFingerPress:
            return LocalizationHelper.localizedString(forKey: "Three-Finger Side-by-Side Press")
        case .twoFingerSwipeDown:
            return LocalizationHelper.localizedString(forKey: "Two-Finger Side-by-Side Swipe Down")
        case .threeFingerSwipeDown:
            return LocalizationHelper.localizedString(forKey: "Three-Finger Side-by-Side Swipe Down")
        }
    }
}

enum GestureOutputMode: String, Codable, Equatable {
    case pulse
    case holdUntilGestureEnd
}

struct GestureBinding: Codable, Equatable {
    /// VoidLink command string (e.g. "OSCA", "LB", "LT", "L3", "OSCSTART", "OSCUP", or "" for unbound).
    var commandString: String
    var outputMode: GestureOutputMode

    init(commandString: String = "", outputMode: GestureOutputMode = .pulse) {
        self.commandString = commandString
        self.outputMode = outputMode
    }

    var isBound: Bool {
        !commandString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct GestureMappingParameters: Codable, Equatable {
    var maxCoarrivalTimeMs: Double           // default 100ms
    var maxAdjacentHorizontalSpacing: CGFloat // default 80pt
    var maxInitialVerticalDeviation: CGFloat  // default 45pt
    var minSwipeDownDistance: CGFloat         // default 40pt
    var maxSwipeHorizontalDrift: CGFloat      // default 35pt
    var movementConsistencyThreshold: CGFloat // default 0.60
    var maxPressDisplacement: CGFloat         // default 16pt
    var pressConfirmDurationMs: Double        // default 140ms
    var keyPulseDurationMs: Double            // default 80ms

    init(
        maxCoarrivalTimeMs: Double = 100,
        maxAdjacentHorizontalSpacing: CGFloat = 80,
        maxInitialVerticalDeviation: CGFloat = 45,
        minSwipeDownDistance: CGFloat = 40,
        maxSwipeHorizontalDrift: CGFloat = 35,
        movementConsistencyThreshold: CGFloat = 0.60,
        maxPressDisplacement: CGFloat = 16,
        pressConfirmDurationMs: Double = 140,
        keyPulseDurationMs: Double = 80
    ) {
        self.maxCoarrivalTimeMs = min(max(maxCoarrivalTimeMs, 30), 300)
        self.maxAdjacentHorizontalSpacing = min(max(maxAdjacentHorizontalSpacing, 24), 220)
        self.maxInitialVerticalDeviation = min(max(maxInitialVerticalDeviation, 12), 140)
        self.minSwipeDownDistance = min(max(minSwipeDownDistance, 16), 160)
        self.maxSwipeHorizontalDrift = min(max(maxSwipeHorizontalDrift, 10), 120)
        self.movementConsistencyThreshold = min(max(movementConsistencyThreshold, 0.3), 0.95)
        self.maxPressDisplacement = min(max(maxPressDisplacement, 4), 48)
        self.pressConfirmDurationMs = min(max(pressConfirmDurationMs, 40), 500)
        self.keyPulseDurationMs = min(max(keyPulseDurationMs, 20), 500)
    }

    var maxCoarrivalSeconds: TimeInterval { maxCoarrivalTimeMs / 1000.0 }
    var pressConfirmSeconds: TimeInterval { pressConfirmDurationMs / 1000.0 }
    var keyPulseSeconds: TimeInterval { keyPulseDurationMs / 1000.0 }

    /// Scales point-based thresholds gently to the active layout canvas (baseline short side 390pt)
    /// while remaining clamped within sensible physical bounds across iPhone & iPad sizes.
    func scaled(forCanvasBounds bounds: CGRect) -> GestureMappingParameters {
        let shortSide = min(bounds.width, bounds.height)
        guard shortSide > 0 else { return self }
        let factor = min(max(shortSide / 390.0, 0.85), 1.45)
        return GestureMappingParameters(
            maxCoarrivalTimeMs: maxCoarrivalTimeMs,
            maxAdjacentHorizontalSpacing: maxAdjacentHorizontalSpacing * factor,
            maxInitialVerticalDeviation: maxInitialVerticalDeviation * factor,
            minSwipeDownDistance: minSwipeDownDistance * factor,
            maxSwipeHorizontalDrift: maxSwipeHorizontalDrift * factor,
            movementConsistencyThreshold: movementConsistencyThreshold,
            maxPressDisplacement: maxPressDisplacement * factor,
            pressConfirmDurationMs: pressConfirmDurationMs,
            keyPulseDurationMs: keyPulseDurationMs
        )
    }
}

struct GestureMappingConfiguration: Codable, Equatable {
    static let schemaVersion: Int = 1

    var version: Int
    var bindings: [MappedGestureKind: GestureBinding]
    var parameters: GestureMappingParameters

    init(
        version: Int = schemaVersion,
        bindings: [MappedGestureKind: GestureBinding] = [:],
        parameters: GestureMappingParameters = GestureMappingParameters()
    ) {
        self.version = version
        var normalized: [MappedGestureKind: GestureBinding] = [:]
        for kind in MappedGestureKind.allCases {
            normalized[kind] = bindings[kind] ?? GestureBinding()
        }
        self.bindings = normalized
        self.parameters = parameters
    }

    var hasAnyBinding: Bool {
        bindings.values.contains { $0.isBound }
    }

    func binding(for kind: MappedGestureKind) -> GestureBinding {
        bindings[kind] ?? GestureBinding()
    }

    func isBound(_ kind: MappedGestureKind) -> Bool {
        binding(for: kind).isBound
    }

    var hasThreeFingerBinding: Bool {
        isBound(.threeFingerPress) || isBound(.threeFingerSwipeDown)
    }

    var hasTwoFingerBinding: Bool {
        isBound(.twoFingerPress) || isBound(.twoFingerSwipeDown)
    }

    static func from(profile: OSCProfile) -> GestureMappingConfiguration {
        guard let data = profile.gestureMappingConfigData,
              let decoded = try? JSONDecoder().decode(GestureMappingConfiguration.self, from: data) else {
            return GestureMappingConfiguration()
        }
        return GestureMappingConfiguration(
            version: decoded.version,
            bindings: decoded.bindings,
            parameters: decoded.parameters
        )
    }

    func apply(to profile: OSCProfile) {
        if let data = try? JSONEncoder().encode(self) {
            profile.gestureMappingConfigData = data
        }
    }

    /// Standard gamepad command options reusing VoidLink's `CommandManager` token namespace.
    static let standardGamepadOptions: [(title: String, command: String)] = [
        ("Unbound", ""),
        ("A", "OSCA"),
        ("B", "OSCB"),
        ("X", "OSCX"),
        ("Y", "OSCY"),
        ("LB (L1)", "LB"),
        ("RB (R1)", "RB"),
        ("LT (L2)", "LT"),
        ("RT (R2)", "RT"),
        ("L3 (LS)", "L3"),
        ("R3 (RS)", "R3"),
        ("Start", "OSCSTART"),
        ("Back / Select", "OSCSELECT"),
        ("D-Pad Up", "OSCUP"),
        ("D-Pad Down", "OSCDOWN"),
        ("D-Pad Left", "OSCLEFT"),
        ("D-Pad Right", "OSCRIGHT"),
    ]
}

// MARK: - Pure Multi-Finger Gesture Recognition State Machine (Unit-Testable Core)

struct GestureFingerSample: Equatable {
    let touchId: UInt
    let initialLocation: CGPoint
    var currentLocation: CGPoint
    let beganTimestamp: TimeInterval
    var lastTimestamp: TimeInterval
    var isEnded: Bool

    var dx: CGFloat { currentLocation.x - initialLocation.x }
    var dy: CGFloat { currentLocation.y - initialLocation.y }
    var displacement: CGFloat { hypot(dx, dy) }
}

enum GestureEngineEvent: Equatable {
    case recognized(kind: MappedGestureKind, binding: GestureBinding, touchIds: Set<UInt>)
    case failedToFallback(touchIds: Set<UInt>)
    case solitaryTapFallback(touchId: UInt, location: CGPoint, beganTimestamp: TimeInterval)
    case gestureEnded(kind: MappedGestureKind, touchIds: Set<UInt>)
    case gestureCancelled(kind: MappedGestureKind?, touchIds: Set<UInt>)
}

/// Deterministic state machine that resolves:
/// - Staggered finger arrival within `maxCoarrivalTimeMs`
/// - Side-by-side horizontal alignment geometry
/// - 2-finger vs 3-finger disambiguation (never prematurely triggers 2-finger when 3-finger is bound)
/// - Press vs Swipe-Down prefix disambiguation (never fires a speculative press then cancels it)
/// - Single trigger per gesture lifecycle
/// - Clean failure fallback preserving initial touch locations
final class MultiFingerGestureStateMachine {
    enum Phase: Equatable {
        case idle
        case collecting
        case confirmed(MappedGestureKind)
    }

    var config: GestureMappingConfiguration
    var canvasBounds: CGRect
    private(set) var phase: Phase = .idle
    private(set) var activeTouchIds: Set<UInt> = []

    private var samples: [UInt: GestureFingerSample] = [:]
    private var firstBeganTimestamp: TimeInterval = 0
    private var clusterCompleteTimestamp: TimeInterval = 0
    private var confirmedKind: MappedGestureKind?

    init(config: GestureMappingConfiguration = GestureMappingConfiguration(), canvasBounds: CGRect = CGRect(x: 0, y: 0, width: 844, height: 390)) {
        self.config = config
        self.canvasBounds = canvasBounds
    }

    var effectiveParams: GestureMappingParameters {
        config.parameters.scaled(forCanvasBounds: canvasBounds)
    }

    func reset() -> [GestureEngineEvent] {
        var events: [GestureEngineEvent] = []
        if let kind = confirmedKind {
            events.append(.gestureCancelled(kind: kind, touchIds: activeTouchIds))
        } else if !samples.isEmpty {
            events.append(.failedToFallback(touchIds: Set(samples.keys)))
        }
        clearInternalState()
        return events
    }

    func handleTouchBegan(touchId: UInt, location: CGPoint, timestamp: TimeInterval) -> [GestureEngineEvent] {
        guard config.hasAnyBinding else {
            return [.failedToFallback(touchIds: [touchId])]
        }

        if case .confirmed = phase {
            // Do not merge extra touches into an already-confirmed gesture
            return [.failedToFallback(touchIds: [touchId])]
        }

        let params = effectiveParams

        if samples.isEmpty {
            firstBeganTimestamp = timestamp
            clusterCompleteTimestamp = timestamp
            phase = .collecting
            samples[touchId] = GestureFingerSample(
                touchId: touchId,
                initialLocation: location,
                currentLocation: location,
                beganTimestamp: timestamp,
                lastTimestamp: timestamp,
                isEnded: false
            )
            activeTouchIds = [touchId]
            return []
        }

        // Check co-arrival time window from first finger
        if timestamp - firstBeganTimestamp > params.maxCoarrivalSeconds {
            // Too late to join the cluster: fail only this late touch or evaluate existing cluster
            return [.failedToFallback(touchIds: [touchId])]
        }

        // Max supported finger count is 3 (or 2 if no 3-finger binding exists)
        let maxFingers = config.hasThreeFingerBinding ? 3 : 2
        if samples.count >= maxFingers {
            // More fingers than any supported gesture: fail the new touch (or fail cluster if ambiguous)
            let allIds = Set(samples.keys).union([touchId])
            clearInternalState()
            return [.failedToFallback(touchIds: allIds)]
        }

        let newSample = GestureFingerSample(
            touchId: touchId,
            initialLocation: location,
            currentLocation: location,
            beganTimestamp: timestamp,
            lastTimestamp: timestamp,
            isEnded: false
        )
        var candidateSamples = samples
        candidateSamples[touchId] = newSample

        // Validate side-by-side arrangement immediately when >= 2 fingers exist
        if !isSideBySide(Array(candidateSamples.values), params: params) {
            // Fails horizontal side-by-side constraint -> fail back immediately so e.g. left+right thumb dual-stick never stalls!
            let allIds = Set(candidateSamples.keys)
            clearInternalState()
            return [.failedToFallback(touchIds: allIds)]
        }

        samples = candidateSamples
        activeTouchIds.insert(touchId)
        clusterCompleteTimestamp = timestamp

        // Note: Do NOT prematurely trigger a press on touchesBegan!
        // Always allow time for potential 3rd finger (when 3-finger bound) and swipe-down disambiguation.
        return []
    }

    func handleTouchMoved(touchId: UInt, location: CGPoint, timestamp: TimeInterval) -> [GestureEngineEvent] {
        guard var sample = samples[touchId] else { return [] }
        sample.currentLocation = location
        sample.lastTimestamp = timestamp
        samples[touchId] = sample

        guard case .collecting = phase else { return [] }

        let params = effectiveParams
        let count = samples.count

        // If only 1 finger has moved significantly before a 2nd arrived, fail fast back to joystick/touch!
        if count == 1 {
            if sample.displacement > params.maxPressDisplacement {
                let ids = Set(samples.keys)
                clearInternalState()
                return [.failedToFallback(touchIds: ids)]
            }
            return []
        }

        // Check if we can confirm a swipe-down gesture for count == 2 or 3
        let allSamples = Array(samples.values)
        if count == 2 || count == 3 {
            // If 2 fingers and a 3-finger gesture is bound, wait until co-arrival window passes
            // UNLESS swipe-down distance is already clearly reached after a small grace time
            let waitForThird = (count == 2 && config.hasThreeFingerBinding && (timestamp - firstBeganTimestamp) < params.maxCoarrivalSeconds)
            if !waitForThird {
                let swipeKind: MappedGestureKind = (count == 2) ? .twoFingerSwipeDown : .threeFingerSwipeDown
                if config.isBound(swipeKind), matchesSwipeDown(allSamples, params: params) {
                    return confirmGesture(swipeKind)
                }
            }

            // If movement exceeds press displacement AND cannot be a valid swipe-down (e.g. moving up or sideways), fail cleanly!
            let maxDisp = allSamples.map(\.displacement).max() ?? 0
            if maxDisp > params.maxPressDisplacement {
                let swipeKind: MappedGestureKind = (count == 2) ? .twoFingerSwipeDown : .threeFingerSwipeDown
                let swipePossible = config.isBound(swipeKind) && isStillCompatibleWithSwipeDown(allSamples, params: params)
                if !swipePossible {
                    let ids = Set(samples.keys)
                    clearInternalState()
                    return [.failedToFallback(touchIds: ids)]
                }
            }
        }

        return []
    }

    /// Periodic / timer tick evaluated at `timestamp` to resolve co-arrival timeout and press confirmation.
    func evaluateTimeouts(at timestamp: TimeInterval) -> [GestureEngineEvent] {
        guard case .collecting = phase else { return [] }
        let params = effectiveParams
        let count = samples.count

        // 1. Single finger timed out waiting for a partner -> immediately hand back to joystick/touch!
        if count == 1 {
            if timestamp - firstBeganTimestamp >= params.maxCoarrivalSeconds {
                let ids = Set(samples.keys)
                clearInternalState()
                return [.failedToFallback(touchIds: ids)]
            }
            return []
        }

        guard count == 2 || count == 3 else { return [] }

        // If 2 fingers and a 3-finger gesture is bound, do NOT confirm 2-finger before co-arrival window finishes!
        if count == 2 && config.hasThreeFingerBinding && (timestamp - firstBeganTimestamp) < params.maxCoarrivalSeconds {
            return []
        }

        let allSamples = Array(samples.values)
        let pressKind: MappedGestureKind = (count == 2) ? .twoFingerPress : .threeFingerPress
        let swipeKind: MappedGestureKind = (count == 2) ? .twoFingerSwipeDown : .threeFingerSwipeDown

        // Check swipe-down first if movement already qualifies
        if config.isBound(swipeKind), matchesSwipeDown(allSamples, params: params) {
            return confirmGesture(swipeKind)
        }

        // Check press confirmation
        if config.isBound(pressKind) {
            let maxDisp = allSamples.map(\.displacement).max() ?? 0
            let elapsedSinceCluster = timestamp - clusterCompleteTimestamp
            let elapsedSinceFirst = timestamp - firstBeganTimestamp
            let requiredWait: TimeInterval = {
                if config.isBound(swipeKind) || config.binding(for: pressKind).outputMode == .holdUntilGestureEnd {
                    return params.pressConfirmSeconds
                }
                return min(params.pressConfirmSeconds, 0.06)
            }()

            let coarrivalSatisfied = !(count == 2 && config.hasThreeFingerBinding) || elapsedSinceFirst >= params.maxCoarrivalSeconds
            if coarrivalSatisfied && elapsedSinceCluster >= requiredWait {
                if maxDisp <= params.maxPressDisplacement {
                    return confirmGesture(pressKind)
                }
            }
        } else if !config.isBound(swipeKind) {
            // Neither press nor swipe-down is bound for this finger count -> fail back
            let ids = Set(samples.keys)
            clearInternalState()
            return [.failedToFallback(touchIds: ids)]
        }

        return []
    }

    func handleTouchEnded(touchId: UInt, timestamp: TimeInterval) -> [GestureEngineEvent] {
        guard var sample = samples[touchId] else { return [] }
        sample.isEnded = true
        sample.lastTimestamp = timestamp
        samples[touchId] = sample

        switch phase {
        case .idle:
            return []

        case .confirmed(let kind):
            activeTouchIds.remove(touchId)
            if activeTouchIds.isEmpty {
                let allIds = Set(samples.keys)
                clearInternalState()
                return [.gestureEnded(kind: kind, touchIds: allIds)]
            }
            return []

        case .collecting:
            let params = effectiveParams
            let count = samples.count
            let allSamples = Array(samples.values)

            // If user lifted after a quick clean side-by-side tap of 2 or 3 fingers:
            if count == 2 || count == 3 {
                let pressKind: MappedGestureKind = (count == 2) ? .twoFingerPress : .threeFingerPress
                let swipeKind: MappedGestureKind = (count == 2) ? .twoFingerSwipeDown : .threeFingerSwipeDown

                if config.isBound(swipeKind), matchesSwipeDown(allSamples, params: params) {
                    var evts = confirmGesture(swipeKind)
                    activeTouchIds.remove(touchId)
                    if activeTouchIds.isEmpty {
                        let allIds = Set(samples.keys)
                        clearInternalState()
                        evts.append(.gestureEnded(kind: swipeKind, touchIds: allIds))
                    }
                    return evts
                }

                let maxDisp = allSamples.map(\.displacement).max() ?? 0
                if config.isBound(pressKind), maxDisp <= params.maxPressDisplacement {
                    // Confirm quick side-by-side tap (pulse/press) on lift!
                    var evts = confirmGesture(pressKind)
                    activeTouchIds.remove(touchId)
                    if activeTouchIds.isEmpty {
                        let allIds = Set(samples.keys)
                        clearInternalState()
                        evts.append(.gestureEnded(kind: pressKind, touchIds: allIds))
                    }
                    return evts
                }
            }

            // A solitary pending touch that lifted before a second finger arrived was never a multi-finger gesture.
            // Report it as a quick tap fallback so features like Floating Joystick double-tap L3/R3 still receive it.
            if count == 1 {
                let loc = sample.initialLocation
                let began = sample.beganTimestamp
                clearInternalState()
                return [.solitaryTapFallback(touchId: touchId, location: loc, beganTimestamp: began)]
            }

            // Otherwise fail remaining un-ended touches back cleanly
            activeTouchIds.remove(touchId)
            let remaining = activeTouchIds
            clearInternalState()
            if remaining.isEmpty {
                return []
            }
            return [.failedToFallback(touchIds: remaining)]
        }
    }

    func handleTouchCancelled(touchId: UInt) -> [GestureEngineEvent] {
        guard samples[touchId] != nil else { return [] }
        let kind = confirmedKind
        let allIds = Set(samples.keys)
        clearInternalState()
        if let kind {
            return [.gestureCancelled(kind: kind, touchIds: allIds)]
        } else {
            return [.failedToFallback(touchIds: allIds.subtracting([touchId]))]
        }
    }

    // MARK: - Geometry Predicates

    func isSideBySide(_ fingerSamples: [GestureFingerSample], params: GestureMappingParameters) -> Bool {
        guard fingerSamples.count >= 2 else { return true }
        let sortedByX = fingerSamples.sorted { $0.initialLocation.x < $1.initialLocation.x }
        for i in 1..<sortedByX.count {
            let spacing = sortedByX[i].initialLocation.x - sortedByX[i - 1].initialLocation.x
            if spacing > params.maxAdjacentHorizontalSpacing {
                return false
            }
        }
        let ys = fingerSamples.map(\.initialLocation.y)
        guard let minY = ys.min(), let maxY = ys.max() else { return false }
        if (maxY - minY) > params.maxInitialVerticalDeviation {
            return false
        }
        return true
    }

    func matchesSwipeDown(_ fingerSamples: [GestureFingerSample], params: GestureMappingParameters) -> Bool {
        guard fingerSamples.count >= 2 else { return false }
        var deltasY: [CGFloat] = []
        for s in fingerSamples {
            // Must move downward (positive dy in UIKit coordinates)
            if s.dy < params.minSwipeDownDistance * params.movementConsistencyThreshold {
                return false
            }
            if abs(s.dx) > params.maxSwipeHorizontalDrift {
                return false
            }
            // Downward component must dominate horizontal component
            if abs(s.dx) > s.dy * 0.75 {
                return false
            }
            deltasY.append(s.dy)
        }
        let avgDy = deltasY.reduce(0, +) / CGFloat(deltasY.count)
        guard avgDy >= params.minSwipeDownDistance else { return false }
        guard let minDy = deltasY.min(), let maxDy = deltasY.max(), maxDy > 0.001 else { return false }
        return (minDy / maxDy) >= params.movementConsistencyThreshold
    }

    private func isStillCompatibleWithSwipeDown(_ fingerSamples: [GestureFingerSample], params: GestureMappingParameters) -> Bool {
        for s in fingerSamples {
            // Moving significantly upward or horizontally disqualifies swipe-down
            if s.dy < -params.maxPressDisplacement {
                return false
            }
            if abs(s.dx) > params.maxSwipeHorizontalDrift {
                return false
            }
        }
        return true
    }

    private func confirmGesture(_ kind: MappedGestureKind) -> [GestureEngineEvent] {
        confirmedKind = kind
        phase = .confirmed(kind)
        let ids = Set(samples.keys)
        return [.recognized(kind: kind, binding: config.binding(for: kind), touchIds: ids)]
    }

    private func clearInternalState() {
        phase = .idle
        confirmedKind = nil
        samples.removeAll()
        activeTouchIds.removeAll()
        firstBeganTimestamp = 0
        clusterCompleteTimestamp = 0
    }
}

// MARK: - Runtime Gesture Mapping Controller (Bridged to StreamView & TouchOwnershipManager)

@objcMembers
final class GestureMappingController: NSObject {
    let stateMachine = MultiFingerGestureStateMachine()
    private let inputState: VirtualInputStateManager
    private weak var ownershipManager: TouchOwnershipManager?

    private var timeoutTimer: SafeTimer?
    private var heldGestureKeyByKind: [MappedGestureKind: (key: LogicalInputKey, source: InputSourceToken)] = [:]
    private var pulseSequence: UInt64 = 0
    private var pendingPulseWorkItems: [UInt64: DispatchWorkItem] = [:]

    /// Callback invoked when failed pending touches should be replayed into Floating Joystick or Mouse/Native Touch.
    var onTouchesFallback: (([TrackedTouchState]) -> Void)?
    /// ObjC-friendly callback when a failed pending touch falls back to a Floating Joystick.
    @objc var onJoystickFallback: ((FloatingJoystickSide, UInt, CGPoint, CGPoint, TimeInterval) -> Void)?
    /// ObjC-friendly callback when a solitary quick tap lifts during pending gesture collection
    /// (allows Floating Joystick double-tap L3/R3 to work even when multi-finger gestures are bound).
    @objc var onSolitaryTapFallback: ((FloatingJoystickSide, CGPoint, TimeInterval) -> Void)?
    /// ObjC-friendly callback when failed pending touches fall back to the legacy mouse/native touch handler.
    @objc var onLegacyTouchFallback: ((NSSet) -> Void)?
    /// Callback invoked when a multi-finger gesture is confirmed so conflicting system/custom tap recognizers can be suppressed.
    @objc var onGestureConfirmed: ((Int) -> Void)?

    @objc override init() {
        self.inputState = .shared
        super.init()
    }

    init(inputState: VirtualInputStateManager) {
        self.inputState = inputState
        super.init()
    }

    deinit {
        resetAll()
    }

    var hasAnyBinding: Bool {
        stateMachine.config.hasAnyBinding
    }

    @objc(profileHasVirtualGamepadGestureBinding:)
    static func profileHasVirtualGamepadGestureBinding(_ profile: OSCProfile?) -> Bool {
        guard let profile, profile.gestureMappingConfigData != nil else { return false }
        let config = GestureMappingConfiguration.from(profile: profile)
        return config.bindings.values.contains { binding in
            binding.isBound && CommandManager.commandStringTargetsVirtualGamepad(binding.commandString)
        }
    }

    var maxCoarrivalWindow: TimeInterval {
        stateMachine.config.parameters.maxCoarrivalSeconds
    }

    var maxHorizontalSpacing: CGFloat {
        stateMachine.config.parameters.maxAdjacentHorizontalSpacing
    }

    var maxVerticalDeviation: CGFloat {
        stateMachine.config.parameters.maxInitialVerticalDeviation
    }

    @objc(configureWithProfile:canvasBounds:ownershipManager:)
    func configure(with profile: OSCProfile, canvasBounds: CGRect, ownershipManager: TouchOwnershipManager?) {
        resetAll()
        self.ownershipManager = ownershipManager
        stateMachine.config = GestureMappingConfiguration.from(profile: profile)
        stateMachine.canvasBounds = canvasBounds
    }

    @objc(updateCanvasBounds:)
    func updateCanvasBounds(_ bounds: CGRect) {
        stateMachine.canvasBounds = bounds
    }

    @objc(handlePendingTouchBegan:location:timestamp:)
    func handlePendingTouchBegan(touchId: UInt, location: CGPoint, timestamp: TimeInterval) {
        let events = stateMachine.handleTouchBegan(touchId: touchId, location: location, timestamp: timestamp)
        processEvents(events)
        ensureTimeoutPollingIfCollecting()
    }

    @objc(handlePendingTouchMoved:location:timestamp:)
    func handlePendingTouchMoved(touchId: UInt, location: CGPoint, timestamp: TimeInterval) {
        let events = stateMachine.handleTouchMoved(touchId: touchId, location: location, timestamp: timestamp)
        processEvents(events)
    }

    @objc(handleTouchEnded:timestamp:)
    func handleTouchEnded(touchId: UInt, timestamp: TimeInterval) {
        let events = stateMachine.handleTouchEnded(touchId: touchId, timestamp: timestamp)
        processEvents(events)
        if stateMachine.phase == .idle {
            stopTimeoutPolling()
        }
    }

    @objc(handleTouchCancelled:)
    func handleTouchCancelled(touchId: UInt) {
        let events = stateMachine.handleTouchCancelled(touchId: touchId)
        processEvents(events)
        if stateMachine.phase == .idle {
            stopTimeoutPolling()
        }
    }

    @objc(resetAll)
    func resetAll() {
        stopTimeoutPolling()
        for item in pendingPulseWorkItems.values {
            item.cancel()
        }
        pendingPulseWorkItems.removeAll()
        _ = stateMachine.reset()
        heldGestureKeyByKind.removeAll()
        inputState.releaseAll(ofKind: .gestureMapping)
    }

    private func ensureTimeoutPollingIfCollecting() {
        guard case .collecting = stateMachine.phase else {
            stopTimeoutPolling()
            return
        }
        guard timeoutTimer == nil else { return }
        let timer = SafeTimer(interval: 0.016, delay: 0.016, queueLabel: "com.voidlink.gesture.timeout") { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let events = self.stateMachine.evaluateTimeouts(at: now)
                self.processEvents(events)
                if self.stateMachine.phase != .collecting {
                    self.stopTimeoutPolling()
                }
            }
        }
        timeoutTimer = timer
        timer.restart(minimumRunCount: 0)
    }

    private func stopTimeoutPolling() {
        timeoutTimer?.clean()
        timeoutTimer = nil
    }

    private func processEvents(_ events: [GestureEngineEvent]) {
        for event in events {
            switch event {
            case .recognized(let kind, let binding, let touchIds):
                stopTimeoutPolling()
                let claimed = ownershipManager?.arbitrator.claimTouchesForGesture(touchIds) ?? []
                AppLogger.shared.debug(
                    .inputGesture,
                    event: "gesture.recognized",
                    "Multi-finger gesture recognized",
                    fields: [
                        "kind": .string(kind.rawValue),
                        "command": .string(binding.commandString),
                        "output_mode": .string(binding.outputMode.rawValue),
                        "touch_count": .int(Int64(touchIds.count)),
                        "claimed_count": .int(Int64(claimed.count)),
                    ]
                )
                onGestureConfirmed?(kind.requiredFingerCount)
                dispatchGestureInput(kind: kind, binding: binding)

            case .failedToFallback(let touchIds):
                stopTimeoutPolling()
                AppLogger.shared.debug(
                    .inputGesture,
                    event: "gesture.fallback",
                    "Pending gesture candidate fell back to normal input",
                    fields: ["touch_count": .int(Int64(touchIds.count))]
                )
                if let released = ownershipManager?.arbitrator.releasePendingTouchesToFallback(touchIds), !released.isEmpty {
                    onTouchesFallback?(released)
                    let legacySet = NSMutableSet()
                    for state in released {
                        switch state.ownership {
                        case .leftFloatingJoystick:
                            onJoystickFallback?(.left, state.touchId, state.initialLocation, state.currentLocation, state.beganTimestamp)
                        case .rightFloatingJoystick:
                            onJoystickFallback?(.right, state.touchId, state.initialLocation, state.currentLocation, state.beganTimestamp)
                        case .mouseOrNativeTouch:
                            if let touch = ownershipManager?.liveTouch(for: state.touchId) {
                                legacySet.add(touch)
                            }
                        default:
                            break
                        }
                    }
                    if legacySet.count > 0 {
                        onLegacyTouchFallback?(legacySet)
                    }
                }

            case .solitaryTapFallback(let touchId, let location, let beganTimestamp):
                stopTimeoutPolling()
                if let ownershipManager, ownershipManager.arbitrator.config.floatingJoystickEnabled {
                    let side = ownershipManager.arbitrator.side(for: location, in: stateMachine.canvasBounds)
                    AppLogger.shared.debug(
                        .inputGesture,
                        event: "gesture.solitary_tap_fallback",
                        "Solitary pending tap lifted and forwarded to floating joystick quick tap",
                        fields: [
                            "side": .string(side == .left ? "left" : "right"),
                            "touch_id": .int(Int64(truncatingIfNeeded: touchId)),
                        ],
                        operationId: "touch-\(touchId)"
                    )
                    onSolitaryTapFallback?(side, location, beganTimestamp)
                }

            case .gestureEnded(let kind, _):
                AppLogger.shared.debug(
                    .inputGesture,
                    event: "gesture.ended",
                    "Multi-finger gesture ended",
                    fields: ["kind": .string(kind.rawValue)]
                )
                releaseHeldGesture(kind)

            case .gestureCancelled(let kind, _):
                AppLogger.shared.debug(
                    .inputGesture,
                    event: "gesture.cancelled",
                    "Multi-finger gesture cancelled",
                    fields: ["kind": .string(kind?.rawValue ?? "all")]
                )
                if let kind {
                    releaseHeldGesture(kind)
                } else {
                    inputState.releaseAll(ofKind: .gestureMapping)
                    heldGestureKeyByKind.removeAll()
                }
            }
        }
    }

    private func dispatchGestureInput(kind: MappedGestureKind, binding: GestureBinding) {
        guard let key = VirtualInputStateManager.logicalKey(forCommandToken: binding.commandString) else { return }
        switch binding.outputMode {
        case .holdUntilGestureEnd:
            let source = InputSourceToken(kind: .gestureMapping, ownerId: "gesture.\(kind.rawValue)")
            inputState.press(key, source: source)
            heldGestureKeyByKind[kind] = (key, source)
        case .pulse:
            pulseSequence &+= 1
            let pulseId = pulseSequence
            let capturedSessionGen = OnScreenControls.currentInputSessionGeneration()
            let source = InputSourceToken(kind: .gestureMapping, ownerId: "gesture.\(kind.rawValue).p\(pulseId)")
            inputState.press(key, source: source)
            let pulseDuration = stateMachine.config.parameters.keyPulseSeconds
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingPulseWorkItems.removeValue(forKey: pulseId)
                guard capturedSessionGen == OnScreenControls.currentInputSessionGeneration() else { return }
                self.inputState.release(key, source: source)
            }
            pendingPulseWorkItems[pulseId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + pulseDuration, execute: work)
        }
    }

    private func releaseHeldGesture(_ kind: MappedGestureKind) {
        if let entry = heldGestureKeyByKind.removeValue(forKey: kind) {
            inputState.release(entry.key, source: entry.source)
        }
    }
}

// MARK: - Gesture Mapping Configuration Panel UI (iOS/iPadOS)

#if !os(tvOS)
final class GestureMappingSettingsViewController: UIViewController {
    private var config: GestureMappingConfiguration
    private let keyboardToggleFingers: Int
    private let onChanged: (GestureMappingConfiguration) -> Void

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let conflictNoticeLabel = UILabel()

    private var bindingButtons: [MappedGestureKind: UIButton] = [:]
    private var modeSegments: [MappedGestureKind: UISegmentedControl] = [:]

    private let coarrivalSlider = UISlider()
    private let coarrivalLabel = UILabel()
    private let spacingSlider = UISlider()
    private let spacingLabel = UILabel()
    private let vertDevSlider = UISlider()
    private let vertDevLabel = UILabel()
    private let swipeDistSlider = UISlider()
    private let swipeDistLabel = UILabel()
    private let swipeDriftSlider = UISlider()
    private let swipeDriftLabel = UILabel()
    private let consistencySlider = UISlider()
    private let consistencyLabel = UILabel()
    private let pressDispSlider = UISlider()
    private let pressDispLabel = UILabel()
    private let pressTimeSlider = UISlider()
    private let pressTimeLabel = UILabel()
    private let pulseSlider = UISlider()
    private let pulseLabel = UILabel()

    init(
        config: GestureMappingConfiguration,
        keyboardToggleFingers: Int = 3,
        onChanged: @escaping (GestureMappingConfiguration) -> Void
    ) {
        self.config = config
        self.keyboardToggleFingers = keyboardToggleFingers
        self.onChanged = onChanged
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 420, height: 620)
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
        syncUI()
    }

    private func setupUI() {
        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.distribution = .equalSpacing
        header.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = LocalizationHelper.localizedString(forKey: "Gesture Mapping")
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle(LocalizationHelper.localizedString(forKey: "Reset Defaults"), for: .normal)
        resetBtn.tintColor = .systemOrange
        resetBtn.addTarget(self, action: #selector(resetDefaultsTapped), for: .touchUpInside)

        let doneBtn = UIButton(type: .system)
        doneBtn.setTitle(LocalizationHelper.localizedString(forKey: "Done"), for: .normal)
        doneBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        doneBtn.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

        let rightGroup = UIStackView(arrangedSubviews: [resetBtn, doneBtn])
        rightGroup.axis = .horizontal
        rightGroup.spacing = 12

        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(rightGroup)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 12
        stackView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(scrollView)
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 6),
            stackView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
        ])

        conflictNoticeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        conflictNoticeLabel.textColor = .systemOrange
        conflictNoticeLabel.numberOfLines = 0
        conflictNoticeLabel.isHidden = true
        stackView.addArrangedSubview(conflictNoticeLabel)

        addSectionHeader(LocalizationHelper.localizedString(forKey: "Gesture Bindings"))
        for kind in MappedGestureKind.allCases {
            addGestureBindingCard(for: kind)
        }

        addSectionHeader(LocalizationHelper.localizedString(forKey: "Recognition Parameters"))
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Max Multi-Finger Arrival Diff"), valueLabel: coarrivalLabel, slider: coarrivalSlider, min: 40, max: 250)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Max Adjacent Finger Spacing"), valueLabel: spacingLabel, slider: spacingSlider, min: 30, max: 180)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Max Initial Vertical Deviation"), valueLabel: vertDevLabel, slider: vertDevSlider, min: 15, max: 120)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Min Swipe-Down Distance"), valueLabel: swipeDistLabel, slider: swipeDistSlider, min: 20, max: 140)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Max Swipe Horizontal Drift"), valueLabel: swipeDriftLabel, slider: swipeDriftSlider, min: 12, max: 100)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Direction Consistency Threshold"), valueLabel: consistencyLabel, slider: consistencySlider, min: 0.35, max: 0.90)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Max Press Displacement"), valueLabel: pressDispLabel, slider: pressDispSlider, min: 6, max: 40)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Press Confirmation Time"), valueLabel: pressTimeLabel, slider: pressTimeSlider, min: 50, max: 350)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Key Pulse Duration"), valueLabel: pulseLabel, slider: pulseSlider, min: 25, max: 300)
    }

    private func addSectionHeader(_ text: String) {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = .systemTeal
        stackView.addArrangedSubview(label)
    }

    private func addGestureBindingCard(for kind: MappedGestureKind) {
        let card = UIStackView()
        card.axis = .vertical
        card.spacing = 6

        let topRow = UIStackView()
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        let label = UILabel()
        label.text = kind.localizedTitle
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.numberOfLines = 2

        let pickerBtn = UIButton(type: .system)
        pickerBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        pickerBtn.contentHorizontalAlignment = .right
        pickerBtn.tag = MappedGestureKind.allCases.firstIndex(of: kind) ?? 0
        pickerBtn.addTarget(self, action: #selector(pickBindingTapped(_:)), for: .touchUpInside)

        topRow.addArrangedSubview(label)
        topRow.addArrangedSubview(UIView())
        topRow.addArrangedSubview(pickerBtn)

        let modeSeg = UISegmentedControl(items: [
            LocalizationHelper.localizedString(forKey: "Tap Once (Pulse)"),
            LocalizationHelper.localizedString(forKey: "Hold Until End")
        ])
        modeSeg.tag = pickerBtn.tag
        modeSeg.addTarget(self, action: #selector(modeSegmentChanged(_:)), for: .valueChanged)

        card.addArrangedSubview(topRow)
        card.addArrangedSubview(modeSeg)
        stackView.addArrangedSubview(card)

        bindingButtons[kind] = pickerBtn
        modeSegments[kind] = modeSeg
    }

    private func addSliderRow(title: String, valueLabel: UILabel, slider: UISlider, min: Float, max: Float) {
        let header = UIStackView()
        header.axis = .horizontal
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        header.addArrangedSubview(label)
        header.addArrangedSubview(UIView())
        header.addArrangedSubview(valueLabel)
        stackView.addArrangedSubview(header)

        slider.minimumValue = min
        slider.maximumValue = max
        slider.addTarget(self, action: #selector(parameterSliderChanged), for: .valueChanged)
        stackView.addArrangedSubview(slider)
    }

    private func displayName(forCommand cmd: String) -> String {
        if cmd.isEmpty {
            return LocalizationHelper.localizedString(forKey: "Unbound")
        }
        if let option = GestureMappingConfiguration.standardGamepadOptions.first(where: { $0.command == cmd }) {
            return option.title
        }
        return cmd
    }

    private func syncUI() {
        for kind in MappedGestureKind.allCases {
            let binding = config.binding(for: kind)
            bindingButtons[kind]?.setTitle(displayName(forCommand: binding.commandString), for: .normal)
            modeSegments[kind]?.selectedSegmentIndex = (binding.outputMode == .holdUntilGestureEnd) ? 1 : 0
            modeSegments[kind]?.isEnabled = binding.isBound
        }

        let p = config.parameters
        coarrivalSlider.value = Float(p.maxCoarrivalTimeMs)
        spacingSlider.value = Float(p.maxAdjacentHorizontalSpacing)
        vertDevSlider.value = Float(p.maxInitialVerticalDeviation)
        swipeDistSlider.value = Float(p.minSwipeDownDistance)
        swipeDriftSlider.value = Float(p.maxSwipeHorizontalDrift)
        consistencySlider.value = Float(p.movementConsistencyThreshold)
        pressDispSlider.value = Float(p.maxPressDisplacement)
        pressTimeSlider.value = Float(p.pressConfirmDurationMs)
        pulseSlider.value = Float(p.keyPulseDurationMs)

        updateReadoutsAndConflictNotice()
    }

    private func updateReadoutsAndConflictNotice() {
        let p = config.parameters
        coarrivalLabel.text = "\(Int(p.maxCoarrivalTimeMs.rounded())) ms"
        spacingLabel.text = "\(Int(p.maxAdjacentHorizontalSpacing.rounded())) pt"
        vertDevLabel.text = "\(Int(p.maxInitialVerticalDeviation.rounded())) pt"
        swipeDistLabel.text = "\(Int(p.minSwipeDownDistance.rounded())) pt"
        swipeDriftLabel.text = "\(Int(p.maxSwipeHorizontalDrift.rounded())) pt"
        consistencyLabel.text = "\(Int((p.movementConsistencyThreshold * 100).rounded()))%"
        pressDispLabel.text = "\(Int(p.maxPressDisplacement.rounded())) pt"
        pressTimeLabel.text = "\(Int(p.pressConfirmDurationMs.rounded())) ms"
        pulseLabel.text = "\(Int(p.keyPulseDurationMs.rounded())) ms"

        let conflict2 = (keyboardToggleFingers == 2 && config.isBound(.twoFingerPress))
        let conflict3 = (keyboardToggleFingers == 3 && config.isBound(.threeFingerPress))
        if conflict2 || conflict3 {
            conflictNoticeLabel.text = LocalizationHelper.localizedString(
                forKey: "Note: Bound press gesture matches soft-keyboard tap finger count (%d). Mapped gesture takes priority when side-by-side.",
                keyboardToggleFingers
            )
            conflictNoticeLabel.isHidden = false
        } else {
            conflictNoticeLabel.isHidden = true
        }
    }

    @objc private func pickBindingTapped(_ sender: UIButton) {
        let idx = sender.tag
        guard idx >= 0, idx < MappedGestureKind.allCases.count else { return }
        let kind = MappedGestureKind.allCases[idx]

        let sheet = UIAlertController(title: kind.localizedTitle, message: nil, preferredStyle: .actionSheet)
        for option in GestureMappingConfiguration.standardGamepadOptions {
            let label = option.command.isEmpty ? LocalizationHelper.localizedString(forKey: "Unbound") : option.title
            sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                guard let self else { return }
                var binding = self.config.binding(for: kind)
                binding.commandString = option.command
                self.config.bindings[kind] = binding
                self.syncUI()
                self.onChanged(self.config)
            })
        }
        sheet.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
        }
        present(sheet, animated: true)
    }

    @objc private func modeSegmentChanged(_ sender: UISegmentedControl) {
        let idx = sender.tag
        guard idx >= 0, idx < MappedGestureKind.allCases.count else { return }
        let kind = MappedGestureKind.allCases[idx]
        var binding = config.binding(for: kind)
        binding.outputMode = (sender.selectedSegmentIndex == 1) ? .holdUntilGestureEnd : .pulse
        config.bindings[kind] = binding
        onChanged(config)
    }

    @objc private func parameterSliderChanged() {
        config.parameters = GestureMappingParameters(
            maxCoarrivalTimeMs: Double(coarrivalSlider.value.rounded()),
            maxAdjacentHorizontalSpacing: CGFloat(spacingSlider.value.rounded()),
            maxInitialVerticalDeviation: CGFloat(vertDevSlider.value.rounded()),
            minSwipeDownDistance: CGFloat(swipeDistSlider.value.rounded()),
            maxSwipeHorizontalDrift: CGFloat(swipeDriftSlider.value.rounded()),
            movementConsistencyThreshold: CGFloat(consistencySlider.value),
            maxPressDisplacement: CGFloat(pressDispSlider.value.rounded()),
            pressConfirmDurationMs: Double(pressTimeSlider.value.rounded()),
            keyPulseDurationMs: Double(pulseSlider.value.rounded())
        )
        updateReadoutsAndConflictNotice()
        onChanged(config)
    }

    @objc private func resetDefaultsTapped() {
        config.parameters = GestureMappingParameters()
        syncUI()
        onChanged(config)
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }
}
#endif
