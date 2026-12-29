//
//  ButtonActivationController.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Multi-Source Logical Input Ownership Registry (Pure Logic + Dispatch)

enum LogicalInputKey: Hashable {
    case gamepadButton(Int32)
    case leftTrigger
    case rightTrigger
    case keyboardKey(Int16)
    case mouseButton(Int32)
}

enum InputSourceKind: String, Hashable {
    case normalTouch
    case longPressLock
    case continuousAutoTap
    case gestureMapping
    case comboWidget
    case otherVirtual
}

struct InputSourceToken: Hashable {
    let kind: InputSourceKind
    let ownerId: String

    init(kind: InputSourceKind, ownerId: String) {
        self.kind = kind
        self.ownerId = ownerId
    }
}

protocol LogicalInputSink: AnyObject {
    func setGamepadButton(_ flag: Int32, pressed: Bool)
    func setLeftTrigger(_ value: UInt8)
    func setRightTrigger(_ value: UInt8)
    func setKeyboardKey(_ keyCode: Int16, pressed: Bool)
    func setMouseButton(_ button: Int32, pressed: Bool)
}

/// Thread-safe reference-counted input ownership hub for all virtual input sources
/// (normal touch, long-press lock, continuous auto-tap, multi-finger gestures, combo widgets).
/// Physical controller inputs live on separate `VoidController` instances and are OR-merged
/// inside `ControllerSupport.updateFinished:`, so releasing virtual sources never disturbs
/// physical controllers.
final class VirtualInputStateManager {
    static let shared = VirtualInputStateManager()

    private let lock = NSRecursiveLock()
    private var buttonOwners: [LogicalInputKey: Set<InputSourceToken>] = [:]
    private var leftTriggerValues: [InputSourceToken: UInt8] = [:]
    private var rightTriggerValues: [InputSourceToken: UInt8] = [:]
    private var currentLeftTrigger: UInt8 = 0
    private var currentRightTrigger: UInt8 = 0

    /// Injectable sink for unit testing; defaults to live VoidLink `OnScreenControls` / `Limelight` sink.
    var sink: LogicalInputSink?

    init(sink: LogicalInputSink? = nil) {
        self.sink = sink
    }

    private var activeSink: LogicalInputSink {
        sink ?? DefaultVoidLinkInputSink.shared
    }

    func isPressed(_ key: LogicalInputKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch key {
        case .leftTrigger:
            return currentLeftTrigger > 0
        case .rightTrigger:
            return currentRightTrigger > 0
        default:
            return !(buttonOwners[key]?.isEmpty ?? true)
        }
    }

    func ownerCount(for key: LogicalInputKey) -> Int {
        lock.lock()
        defer { lock.unlock() }
        switch key {
        case .leftTrigger:
            return leftTriggerValues.values.filter { $0 > 0 }.count
        case .rightTrigger:
            return rightTriggerValues.values.filter { $0 > 0 }.count
        default:
            return buttonOwners[key]?.count ?? 0
        }
    }

    func press(_ key: LogicalInputKey, source: InputSourceToken) {
        lock.lock()
        defer { lock.unlock() }
        switch key {
        case .leftTrigger:
            setTriggerValue(0xFF, isLeft: true, source: source)
        case .rightTrigger:
            setTriggerValue(0xFF, isLeft: false, source: source)
        case .gamepadButton(let flag):
            var owners = buttonOwners[key] ?? []
            let wasEmpty = owners.isEmpty
            owners.insert(source)
            buttonOwners[key] = owners
            if wasEmpty {
                activeSink.setGamepadButton(flag, pressed: true)
            }
        case .keyboardKey(let code):
            var owners = buttonOwners[key] ?? []
            let wasEmpty = owners.isEmpty
            owners.insert(source)
            buttonOwners[key] = owners
            if wasEmpty {
                activeSink.setKeyboardKey(code, pressed: true)
            }
        case .mouseButton(let btn):
            var owners = buttonOwners[key] ?? []
            let wasEmpty = owners.isEmpty
            owners.insert(source)
            buttonOwners[key] = owners
            if wasEmpty {
                activeSink.setMouseButton(btn, pressed: true)
            }
        }
    }

    func release(_ key: LogicalInputKey, source: InputSourceToken) {
        lock.lock()
        defer { lock.unlock() }
        switch key {
        case .leftTrigger:
            setTriggerValue(0, isLeft: true, source: source)
        case .rightTrigger:
            setTriggerValue(0, isLeft: false, source: source)
        case .gamepadButton(let flag):
            guard var owners = buttonOwners[key], owners.remove(source) != nil else { return }
            if owners.isEmpty {
                buttonOwners.removeValue(forKey: key)
                activeSink.setGamepadButton(flag, pressed: false)
            } else {
                buttonOwners[key] = owners
            }
        case .keyboardKey(let code):
            guard var owners = buttonOwners[key], owners.remove(source) != nil else { return }
            if owners.isEmpty {
                buttonOwners.removeValue(forKey: key)
                activeSink.setKeyboardKey(code, pressed: false)
            } else {
                buttonOwners[key] = owners
            }
        case .mouseButton(let btn):
            guard var owners = buttonOwners[key], owners.remove(source) != nil else { return }
            if owners.isEmpty {
                buttonOwners.removeValue(forKey: key)
                activeSink.setMouseButton(btn, pressed: false)
            } else {
                buttonOwners[key] = owners
            }
        }
    }

    /// Transfers ownership of `key` from `fromSource` to `toSource` atomically without emitting
    /// a brief release-then-repress gap (critical for entering long-press lock seamlessly).
    func transferOwnership(of key: LogicalInputKey, from fromSource: InputSourceToken, to toSource: InputSourceToken) {
        guard fromSource != toSource else { return }
        lock.lock()
        defer { lock.unlock() }
        switch key {
        case .leftTrigger:
            let val = leftTriggerValues.removeValue(forKey: fromSource) ?? 0xFF
            leftTriggerValues[toSource] = max(val, 0xFF)
            recomputeTrigger(isLeft: true)
        case .rightTrigger:
            let val = rightTriggerValues.removeValue(forKey: fromSource) ?? 0xFF
            rightTriggerValues[toSource] = max(val, 0xFF)
            recomputeTrigger(isLeft: false)
        default:
            var owners = buttonOwners[key] ?? []
            let wasEmpty = owners.isEmpty
            owners.insert(toSource)
            owners.remove(fromSource)
            buttonOwners[key] = owners
            if wasEmpty {
                switch key {
                case .gamepadButton(let flag): activeSink.setGamepadButton(flag, pressed: true)
                case .keyboardKey(let code): activeSink.setKeyboardKey(code, pressed: true)
                case .mouseButton(let btn): activeSink.setMouseButton(btn, pressed: true)
                case .leftTrigger, .rightTrigger: break
                }
            }
        }
    }

    func setAnalogTrigger(_ value: UInt8, isLeft: Bool, source: InputSourceToken) {
        lock.lock()
        defer { lock.unlock() }
        setTriggerValue(value, isLeft: isLeft, source: source)
    }

    private func setTriggerValue(_ value: UInt8, isLeft: Bool, source: InputSourceToken) {
        if isLeft {
            if value == 0 {
                leftTriggerValues.removeValue(forKey: source)
            } else {
                leftTriggerValues[source] = value
            }
            recomputeTrigger(isLeft: true)
        } else {
            if value == 0 {
                rightTriggerValues.removeValue(forKey: source)
            } else {
                rightTriggerValues[source] = value
            }
            recomputeTrigger(isLeft: false)
        }
    }

    private func recomputeTrigger(isLeft: Bool) {
        if isLeft {
            let next = leftTriggerValues.values.max() ?? 0
            if next != currentLeftTrigger {
                currentLeftTrigger = next
                activeSink.setLeftTrigger(next)
            }
        } else {
            let next = rightTriggerValues.values.max() ?? 0
            if next != currentRightTrigger {
                currentRightTrigger = next
                activeSink.setRightTrigger(next)
            }
        }
    }

    func releaseAll(forSource source: InputSourceToken) {
        lock.lock()
        defer { lock.unlock() }
        let keysToRelease = buttonOwners.compactMap { (key, owners) in
            owners.contains(source) ? key : nil
        }
        for key in keysToRelease {
            release(key, source: source)
        }
        if leftTriggerValues[source] != nil {
            setTriggerValue(0, isLeft: true, source: source)
        }
        if rightTriggerValues[source] != nil {
            setTriggerValue(0, isLeft: false, source: source)
        }
    }

    func releaseAll(forOwnerId ownerId: String) {
        lock.lock()
        defer { lock.unlock() }
        var matchedSources = Set<InputSourceToken>()
        for owners in buttonOwners.values {
            for s in owners where s.ownerId == ownerId {
                matchedSources.insert(s)
            }
        }
        for s in leftTriggerValues.keys where s.ownerId == ownerId {
            matchedSources.insert(s)
        }
        for s in rightTriggerValues.keys where s.ownerId == ownerId {
            matchedSources.insert(s)
        }
        for s in matchedSources {
            releaseAll(forSource: s)
        }
    }

    func releaseAll(forOwnerIdPrefix ownerIdPrefix: String) {
        lock.lock()
        defer { lock.unlock() }
        var matchedSources = Set<InputSourceToken>()
        for owners in buttonOwners.values {
            for s in owners where s.ownerId.hasPrefix(ownerIdPrefix) {
                matchedSources.insert(s)
            }
        }
        for s in leftTriggerValues.keys where s.ownerId.hasPrefix(ownerIdPrefix) {
            matchedSources.insert(s)
        }
        for s in rightTriggerValues.keys where s.ownerId.hasPrefix(ownerIdPrefix) {
            matchedSources.insert(s)
        }
        for s in matchedSources {
            releaseAll(forSource: s)
        }
    }

    func releaseAll(ofKind kind: InputSourceKind) {
        lock.lock()
        defer { lock.unlock() }
        var matchedSources = Set<InputSourceToken>()
        for owners in buttonOwners.values {
            for s in owners where s.kind == kind {
                matchedSources.insert(s)
            }
        }
        for s in leftTriggerValues.keys where s.kind == kind {
            matchedSources.insert(s)
        }
        for s in rightTriggerValues.keys where s.kind == kind {
            matchedSources.insert(s)
        }
        for s in matchedSources {
            releaseAll(forSource: s)
        }
    }

    func releaseAllVirtualInputs() {
        lock.lock()
        defer { lock.unlock() }
        let allKeys = Array(buttonOwners.keys)
        let hadTriggers = (currentLeftTrigger != 0 || currentRightTrigger != 0)
        buttonOwners.removeAll()
        for key in allKeys {
            switch key {
            case .gamepadButton(let flag): activeSink.setGamepadButton(flag, pressed: false)
            case .keyboardKey(let code): activeSink.setKeyboardKey(code, pressed: false)
            case .mouseButton(let btn): activeSink.setMouseButton(btn, pressed: false)
            case .leftTrigger, .rightTrigger: break
            }
        }
        leftTriggerValues.removeAll()
        rightTriggerValues.removeAll()
        if currentLeftTrigger != 0 {
            currentLeftTrigger = 0
            activeSink.setLeftTrigger(0)
        }
        if currentRightTrigger != 0 {
            currentRightTrigger = 0
            activeSink.setRightTrigger(0)
        }
        if !allKeys.isEmpty || hadTriggers {
            AppLogger.shared.debug(
                .inputMapping,
                event: "virtual_input.released_all",
                "Released all active virtual inputs",
                fields: [
                    "button_count": .int(Int64(allKeys.count)),
                    "had_triggers": .bool(hadTriggers),
                ]
            )
        }
    }

    /// Resolves a VoidLink command token (e.g. `"OSCA"`, `"LT"`, `"W"`, `"M_LEFT"`) into a `LogicalInputKey`.
    static func logicalKey(forCommandToken rawToken: String) -> LogicalInputKey? {
        let token = rawToken.split(separator: ".").first.map(String.init)?.uppercased() ?? rawToken.uppercased()
        if token.isEmpty || token == "NULL" { return nil }
        if token == "OSCL2" || token == "L2" || token == "LT" {
            return .leftTrigger
        }
        if token == "OSCR2" || token == "R2" || token == "RT" {
            return .rightTrigger
        }
        if let flag = CommandManager.oscButtonMappings[token], flag != 0 {
            return .gamepadButton(Int32(flag))
        }
        if let keyCode = CommandManager.keyboardButtonMappings[token] {
            return .keyboardKey(Int16(keyCode))
        }
        if let mouseBtn = CommandManager.mouseButtonMappings[token], abs(mouseBtn) != 0xFF {
            return .mouseButton(Int32(mouseBtn))
        }
        return nil
    }
}

private final class DefaultVoidLinkInputSink: LogicalInputSink {
    static let shared = DefaultVoidLinkInputSink()

    func setGamepadButton(_ flag: Int32, pressed: Bool) {
        guard let osc = OnScreenControls.shared() else {
            AppLogger.shared.warn(
                .inputGamepad,
                event: "virtual_input.sink.no_osc",
                "Dropped virtual gamepad button because OnScreenControls.shared() is nil",
                fields: [
                    "flag": .int(Int64(flag)),
                    "pressed": .bool(pressed),
                    "session_gen": .int(Int64(OnScreenControls.currentInputSessionGeneration())),
                ],
                rateLimitKey: "vis.no_osc.btn",
                minInterval: 1.0
            )
            return
        }
        AppLogger.shared.trace(
            .inputGamepad,
            event: "virtual_input.sink.gamepad_button",
            "Dispatching virtual gamepad button via OnScreenControls",
            fields: [
                "flag": .int(Int64(flag)),
                "pressed": .bool(pressed),
                "osc_id": .int(Int64(osc.instanceId)),
                "session_gen": .int(Int64(osc.sessionGeneration)),
            ],
            rateLimitKey: "vis.btn",
            minInterval: 0.25
        )
        if pressed {
            osc.pressDownControllerButton(flag)
            ControllerUtil.gamepadArrivalReported = true
        } else {
            osc.releaseControllerButton(flag)
        }
    }

    func setLeftTrigger(_ value: UInt8) {
        guard let osc = OnScreenControls.shared() else {
            AppLogger.shared.warn(
                .inputGamepad,
                event: "virtual_input.sink.no_osc",
                "Dropped virtual left trigger because OnScreenControls.shared() is nil",
                fields: [
                    "value": .int(Int64(value)),
                    "session_gen": .int(Int64(OnScreenControls.currentInputSessionGeneration())),
                ],
                rateLimitKey: "vis.no_osc.lt",
                minInterval: 1.0
            )
            return
        }
        osc.updateLeftTrigger(value)
        if value > 0 { ControllerUtil.gamepadArrivalReported = true }
    }

    func setRightTrigger(_ value: UInt8) {
        guard let osc = OnScreenControls.shared() else {
            AppLogger.shared.warn(
                .inputGamepad,
                event: "virtual_input.sink.no_osc",
                "Dropped virtual right trigger because OnScreenControls.shared() is nil",
                fields: [
                    "value": .int(Int64(value)),
                    "session_gen": .int(Int64(OnScreenControls.currentInputSessionGeneration())),
                ],
                rateLimitKey: "vis.no_osc.rt",
                minInterval: 1.0
            )
            return
        }
        osc.updateRightTrigger(value)
        if value > 0 { ControllerUtil.gamepadArrivalReported = true }
    }

    func setKeyboardKey(_ keyCode: Int16, pressed: Bool) {
        LiSendKeyboardEvent(keyCode, pressed ? Int8(KEY_ACTION_DOWN) : Int8(KEY_ACTION_UP), 0)
    }

    func setMouseButton(_ button: Int32, pressed: Bool) {
        LiSendMouseButtonEvent(pressed ? CChar(BUTTON_ACTION_PRESS) : CChar(BUTTON_ACTION_RELEASE), button)
    }
}

// MARK: - ObjC Bridge for Cleanup

@objcMembers
final class VirtualInputCleanupBridge: NSObject {
    static func releaseAllVirtualInputs() {
        ButtonActivationRegistry.shared.stopAllActiveWidgets()
        WidgetDelayedInputCoordinator.shared.cancelAllPendingTasks(releaseActiveSessionInputs: true)
        VirtualInputStateManager.shared.releaseAllVirtualInputs()
    }
}

// MARK: - Long-Press Lock & Continuous Auto-Tap Configuration & State Machine

struct ButtonActivationConfig: Equatable {
    var longPressLockEnabled: Bool
    var continuousAutoTapEnabled: Bool
    var holdTargetToTrigger: Bool
    var longPressTriggerDurationMs: UInt16
    var continuousAutoTapIntervalMs: UInt16
    var continuousAutoTapHoldDurationMs: UInt16
    var continuousAutoTapRepeatCount: UInt32 // 0 = infinite

    init(
        longPressLockEnabled: Bool = false,
        continuousAutoTapEnabled: Bool = false,
        holdTargetToTrigger: Bool = false,
        longPressTriggerDurationMs: UInt16 = 450,
        continuousAutoTapIntervalMs: UInt16 = 100,
        continuousAutoTapHoldDurationMs: UInt16 = 25,
        continuousAutoTapRepeatCount: UInt32 = 0
    ) {
        self.longPressLockEnabled = longPressLockEnabled
        self.continuousAutoTapEnabled = continuousAutoTapEnabled
        self.holdTargetToTrigger = holdTargetToTrigger
        self.longPressTriggerDurationMs = max(200, min(2000, longPressTriggerDurationMs))
        let clampedInterval = max(50, min(10000, continuousAutoTapIntervalMs))
        self.continuousAutoTapIntervalMs = clampedInterval
        self.continuousAutoTapHoldDurationMs = max(10, min(clampedInterval - 10, continuousAutoTapHoldDurationMs))
        self.continuousAutoTapRepeatCount = continuousAutoTapRepeatCount
    }

    var isAnyFeatureEnabled: Bool {
        longPressLockEnabled || continuousAutoTapEnabled
    }

    var triggerDurationSeconds: TimeInterval {
        TimeInterval(longPressTriggerDurationMs) / 1000.0
    }

    var intervalSeconds: TimeInterval {
        TimeInterval(max(50, continuousAutoTapIntervalMs)) / 1000.0
    }

    var holdDurationSeconds: TimeInterval {
        let maxHold = max(10, Int(continuousAutoTapIntervalMs) - 10)
        return TimeInterval(min(Int(continuousAutoTapHoldDurationMs), maxHold)) / 1000.0
    }
}

enum ButtonActivationMode: Int, Equatable {
    case idle = 0
    case locked = 1
    case continuousAutoTap = 2
}

enum ButtonActivationTargetKind: Equatable {
    case lock
    case continuousAutoTap
}

struct ButtonActivationTargetPlacement: Equatable {
    let kind: ButtonActivationTargetKind
    let center: CGPoint
    let hitRadius: CGFloat

    init(kind: ButtonActivationTargetKind, center: CGPoint, hitRadius: CGFloat) {
        self.kind = kind
        self.center = center
        self.hitRadius = hitRadius
    }

    func contains(_ point: CGPoint) -> Bool {
        hypot(point.x - center.x, point.y - center.y) <= hitRadius
    }
}

/// Pure placement & state-transition engine for long-press Lock / Continuous Auto-Tap targets.
enum ButtonActivationTargetLayout {
    static let iconDiameter: CGFloat = 46
    static let hitRadius: CGFloat = 34
    static let radialDistance: CGFloat = 72
    static let edgePadding: CGFloat = 28

    /// Computes edge-safe target icon centers near `widgetFrame` inside `containerBounds`.
    static func computeTargets(
        for widgetFrame: CGRect,
        in containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets,
        lockEnabled: Bool,
        autoTapEnabled: Bool
    ) -> [ButtonActivationTargetPlacement] {
        var kinds: [ButtonActivationTargetKind] = []
        if lockEnabled { kinds.append(.lock) }
        if autoTapEnabled { kinds.append(.continuousAutoTap) }
        guard !kinds.isEmpty else { return [] }

        let safeRect = CGRect(
            x: containerBounds.minX + safeAreaInsets.left + edgePadding,
            y: containerBounds.minY + safeAreaInsets.top + edgePadding,
            width: max(1, containerBounds.width - safeAreaInsets.left - safeAreaInsets.right - edgePadding * 2),
            height: max(1, containerBounds.height - safeAreaInsets.top - safeAreaInsets.bottom - edgePadding * 2)
        )

        let origin = CGPoint(x: widgetFrame.midX, y: widgetFrame.midY)
        let radius = max(radialDistance, max(widgetFrame.width, widgetFrame.height) * 0.5 + 36)

        // Choose preferred primary direction pointing away from nearest screen edges
        let preferDown = (origin.y - radius) < safeRect.minY
        let preferRight = (origin.x - radius) < safeRect.minX
        let preferLeft = (origin.x + radius) > safeRect.maxX

        let angles: [CGFloat]
        if kinds.count == 1 {
            if preferDown {
                angles = [.pi * 0.5] // below
            } else if preferLeft {
                angles = [-.pi * 0.75] // upper-left
            } else if preferRight {
                angles = [-.pi * 0.25] // upper-right
            } else {
                angles = [-.pi * 0.5] // directly above
            }
        } else {
            // Two targets separated by ~64 degrees (~80pt+ apart)
            if preferDown {
                if preferLeft {
                    angles = [.pi * 0.65, .pi * 0.95]
                } else if preferRight {
                    angles = [.pi * 0.05, .pi * 0.35]
                } else {
                    angles = [.pi * 0.32, .pi * 0.68]
                }
            } else {
                if preferLeft {
                    angles = [-.pi * 0.65, -.pi * 0.95]
                } else if preferRight {
                    angles = [-.pi * 0.05, -.pi * 0.35]
                } else {
                    angles = [-.pi * 0.68, -.pi * 0.32]
                }
            }
        }

        return zip(kinds, angles).map { kind, angle in
            let rawX = origin.x + cos(angle) * radius
            let rawY = origin.y + sin(angle) * radius
            let clamped = CGPoint(
                x: min(max(rawX, safeRect.minX), safeRect.maxX),
                y: min(max(rawY, safeRect.minY), safeRect.maxY)
            )
            return ButtonActivationTargetPlacement(kind: kind, center: clamped, hitRadius: hitRadius)
        }
    }
}

// MARK: - Global Registry for Active Activation Controllers (Cleanup on Disconnect / Profile Switch)

final class ButtonActivationRegistry {
    static let shared = ButtonActivationRegistry()
    private let lock = NSLock()
    private let table = NSHashTable<ButtonActivationController>.weakObjects()

    private init() {}

    func register(_ controller: ButtonActivationController) {
        lock.lock()
        table.add(controller)
        lock.unlock()
    }

    func unregister(_ controller: ButtonActivationController) {
        lock.lock()
        table.remove(controller)
        lock.unlock()
    }

    func stopAllActiveWidgets() {
        lock.lock()
        let controllers = table.allObjects
        lock.unlock()
        for controller in controllers {
            controller.stopAllActiveModes(releaseInputs: true)
        }
    }
}

// MARK: - Floating Target Icons Overlay View (iOS/iPadOS)

#if !os(tvOS)
private final class ActivationTargetOverlayView: UIView {
    private var itemViews: [(placement: ButtonActivationTargetPlacement, container: UIView, iconView: UIImageView)] = []
    private(set) var hoveredKind: ButtonActivationTargetKind?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(targets: [ButtonActivationTargetPlacement]) {
        subviews.forEach { $0.removeFromSuperview() }
        itemViews.removeAll()
        hoveredKind = nil

        let diameter = ButtonActivationTargetLayout.iconDiameter
        for target in targets {
            let circle = UIView(frame: CGRect(
                x: target.center.x - diameter * 0.5,
                y: target.center.y - diameter * 0.5,
                width: diameter,
                height: diameter
            ))
            circle.layer.cornerRadius = diameter * 0.5
            circle.backgroundColor = UIColor.black.withAlphaComponent(0.75)
            circle.layer.borderWidth = 2.0
            circle.layer.borderColor = (target.kind == .lock ? UIColor.systemOrange : UIColor.systemTeal).cgColor
            circle.layer.shadowColor = UIColor.black.cgColor
            circle.layer.shadowOpacity = 0.4
            circle.layer.shadowRadius = 6
            circle.layer.shadowOffset = CGSize(width: 0, height: 2)

            let icon = UIImageView(frame: circle.bounds.insetBy(dx: 10, dy: 10))
            icon.contentMode = .scaleAspectFit
            if #available(iOS 13.0, *) {
                let symbolName = (target.kind == .lock) ? "lock.fill" : "bolt.fill"
                icon.image = UIImage(systemName: symbolName)
            }
            icon.tintColor = (target.kind == .lock) ? .systemOrange : .systemTeal
            circle.addSubview(icon)
            addSubview(circle)

            circle.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            circle.alpha = 0
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut]) {
                circle.transform = .identity
                circle.alpha = 1
            }

            itemViews.append((target, circle, icon))
        }
    }

    @discardableResult
    func updateHover(at point: CGPoint) -> ButtonActivationTargetKind? {
        var matched: ButtonActivationTargetKind?
        for item in itemViews {
            if item.placement.contains(point) {
                matched = item.placement.kind
                break
            }
        }
        if matched != hoveredKind {
            hoveredKind = matched
            for item in itemViews {
                let isSelected = (item.placement.kind == matched)
                let accent: UIColor = (item.placement.kind == .lock) ? .systemOrange : .systemTeal
                UIView.animate(withDuration: 0.1) {
                    item.container.transform = isSelected ? CGAffineTransform(scaleX: 1.22, y: 1.22) : .identity
                    item.container.backgroundColor = isSelected ? accent : UIColor.black.withAlphaComponent(0.75)
                    item.iconView.tintColor = isSelected ? .white : accent
                }
            }
        }
        return matched
    }
}
#endif

// MARK: - Per-Widget Long-Press Lock & Continuous Auto-Tap Controller

final class ButtonActivationController: NSObject {
    let ownerId: String
    var config: ButtonActivationConfig
    private(set) var activeMode: ButtonActivationMode = .idle
    private(set) var isTargetOverlayVisible: Bool = false

    private weak var hostWidget: UIView?
    private let inputState: VirtualInputStateManager
    private let stateLock = NSRecursiveLock()
    private var logicalKeys: [LogicalInputKey] = []

    private var activeTouch: UITouch?
    private var longPressWorkItem: DispatchWorkItem?
    private var autoTapTimer: SafeTimer?
    private var pendingHoldReleaseWorkItem: DispatchWorkItem?
    private var autoTapCompletedCount: UInt32 = 0
    private var autoTapGeneration: UInt64 = 0
    private var hoveredTarget: ButtonActivationTargetKind?
    private var targetPlacements: [ButtonActivationTargetPlacement] = []
    /// Optional lifecycle predicate checked before auto-tap fires a new press.
    var isLifecycleValid: (() -> Bool)?

#if !os(tvOS)
    private var overlayView: ActivationTargetOverlayView?
    private let badgeView = UIView()
    private let badgeIcon = UIImageView()
#endif

    var onVisualStateChanged: ((ButtonActivationMode) -> Void)?

    init(
        ownerId: String,
        hostWidget: UIView?,
        config: ButtonActivationConfig = ButtonActivationConfig(),
        inputState: VirtualInputStateManager = .shared
    ) {
        self.ownerId = ownerId
        self.hostWidget = hostWidget
        self.config = config
        self.inputState = inputState
        super.init()
        ButtonActivationRegistry.shared.register(self)
        setupBadgeView()
    }

    deinit {
        stopAllActiveModes(releaseInputs: true)
        ButtonActivationRegistry.shared.unregister(self)
    }

    private var normalSourceToken: InputSourceToken {
        InputSourceToken(kind: .normalTouch, ownerId: ownerId)
    }
    private var lockSourceToken: InputSourceToken {
        InputSourceToken(kind: .longPressLock, ownerId: ownerId)
    }
    private var autoTapSourceToken: InputSourceToken {
        InputSourceToken(kind: .continuousAutoTap, ownerId: ownerId)
    }

    private func setupBadgeView() {
#if !os(tvOS)
        badgeView.isUserInteractionEnabled = false
        badgeView.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        badgeView.layer.cornerRadius = 9
        badgeView.layer.borderWidth = 1.2
        badgeView.isHidden = true

        badgeIcon.contentMode = .scaleAspectFit
        badgeView.addSubview(badgeIcon)
#endif
    }

    func updateBadgeFrame() {
#if !os(tvOS)
        guard let widget = hostWidget else { return }
        if badgeView.superview !== widget {
            widget.addSubview(badgeView)
        }
        let size: CGFloat = 18
        badgeView.frame = CGRect(x: max(2, widget.bounds.width - size - 2), y: 2, width: size, height: size)
        badgeIcon.frame = badgeView.bounds.insetBy(dx: 3, dy: 3)
        widget.bringSubviewToFront(badgeView)
#endif
    }

    private func refreshBadgeVisual() {
#if !os(tvOS)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateBadgeFrame()
            switch self.activeMode {
            case .idle:
                self.badgeView.isHidden = true
            case .locked:
                self.badgeView.isHidden = false
                self.badgeView.layer.borderColor = UIColor.systemOrange.cgColor
                if #available(iOS 13.0, *) {
                    self.badgeIcon.image = UIImage(systemName: "lock.fill")
                }
                self.badgeIcon.tintColor = .systemOrange
            case .continuousAutoTap:
                self.badgeView.isHidden = false
                self.badgeView.layer.borderColor = UIColor.systemTeal.cgColor
                if #available(iOS 13.0, *) {
                    self.badgeIcon.image = UIImage(systemName: "bolt.fill")
                }
                self.badgeIcon.tintColor = .systemTeal
            }
            self.onVisualStateChanged?(self.activeMode)
        }
#else
        onVisualStateChanged?(activeMode)
#endif
    }

    /// Call on `touchesBegan` for a widget supporting lock / continuous auto-tap.
    /// Returns `true` if this tap was consumed solely to cancel an active lock/auto-tap state
    /// (so the caller MUST NOT send an extra normal press!).
    func handleTouchBegan(
        touch: UITouch?,
        keys: [LogicalInputKey],
        containerView: UIView?
    ) -> Bool {
        self.logicalKeys = keys

        // If already locked or auto-tapping, this tap IMMEDIATELY cancels the active mode and consumes the tap!
        if activeMode != .idle {
            AppLogger.shared.debug(
                .inputActivation,
                event: "activation.cancelled_by_tap",
                "Active lock or auto-tap cancelled by tap",
                fields: [
                    "owner_id": .string(ownerId),
                    "prev_mode": .string(String(describing: activeMode)),
                ]
            )
            stopAllActiveModes(releaseInputs: true)
            return true
        }

        // Press keys under `.normalTouch` ownership immediately (normal press semantics preserved)
        for key in keys {
            inputState.press(key, source: normalSourceToken)
        }

        guard config.isAnyFeatureEnabled, !keys.isEmpty else {
            return false
        }

        activeTouch = touch
        cancelPendingLongPress()

        let work = DispatchWorkItem { [weak self, weak containerView] in
            guard let self else { return }
            self.presentTargetOverlay(in: containerView)
        }
        longPressWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + config.triggerDurationSeconds, execute: work)
        return false
    }

    func handleTouchMoved(touch: UITouch?, locationInContainer: CGPoint) {
        guard touch == nil || touch === activeTouch else { return }
        guard isTargetOverlayVisible else { return }
        updateTargetHover(at: locationInContainer)
    }

    /// Call on `touchesEnded` / `touchesCancelled`.
    /// - If cancelled, always releases normal press and tears down overlay without locking/auto-tapping.
    /// - When `config.holdTargetToTrigger` is enabled, lifting the finger ALWAYS stops any active
    ///   hold-target mode and releases all inputs (never stays latched after release).
    /// - Otherwise, if ended while hovering a target icon, transitions cleanly to `.locked` (zero release gap!)
    ///   or `.continuousAutoTap`!
    /// - Otherwise releases normal press as usual (long press alone NEVER auto-locks).
    func handleTouchEnded(touch: UITouch?, locationInContainer: CGPoint?, cancelled: Bool) {
        guard touch == nil || activeTouch == nil || touch === activeTouch else { return }
        cancelPendingLongPress()

        if config.holdTargetToTrigger {
            let previousMode = activeMode
            dismissTargetOverlay()
            activeTouch = nil
            stopAutoTapTimerOnly(releaseInputs: true)
            inputState.releaseAll(forSource: lockSourceToken)
            inputState.releaseAll(forSource: normalSourceToken)
            stateLock.lock()
            let wasActive = (activeMode != .idle)
            activeMode = .idle
            stateLock.unlock()
            if wasActive {
                refreshBadgeVisual()
                AppLogger.shared.debug(
                    .inputActivation,
                    event: "activation.hold_target.released",
                    "Stopped hold-to-trigger mode on touch end",
                    fields: [
                        "owner_id": .string(ownerId),
                        "prev_mode": .string(String(describing: previousMode)),
                        "cancelled": .bool(cancelled),
                    ]
                )
            }
            return
        }

        if isTargetOverlayVisible, let loc = locationInContainer, !cancelled {
            updateTargetHover(at: loc)
        }

        let chosen = (!cancelled && isTargetOverlayVisible) ? hoveredTarget : nil
        dismissTargetOverlay()
        activeTouch = nil

        switch chosen {
        case .lock:
            enterLockedMode()
        case .continuousAutoTap:
            enterContinuousAutoTapMode()
        case .none:
            // Normal release (no auto-lock on plain long-press)
            inputState.releaseAll(forSource: normalSourceToken)
        }
    }

    /// Pure programmatic trigger helper (for unit tests without UIKit touches).
    func simulateLongPressTargetDrop(
        keys: [LogicalInputKey],
        target: ButtonActivationTargetKind?
    ) {
        self.logicalKeys = keys
        if config.holdTargetToTrigger {
            applyHoldTargetHoverTransition(from: hoveredTarget, to: target)
            hoveredTarget = target
            handleTouchEnded(touch: nil, locationInContainer: nil, cancelled: false)
            return
        }
        switch target {
        case .lock:
            enterLockedMode()
        case .continuousAutoTap:
            enterContinuousAutoTapMode()
        case .none:
            inputState.releaseAll(forSource: normalSourceToken)
        }
    }

    /// Pure programmatic helper for unit testing hold-to-trigger hover transitions while touch remains active.
    func simulateHoldTargetHover(
        keys: [LogicalInputKey],
        target: ButtonActivationTargetKind?
    ) {
        self.logicalKeys = keys
        let previous = hoveredTarget
        hoveredTarget = target
        if config.holdTargetToTrigger, previous != target {
            applyHoldTargetHoverTransition(from: previous, to: target)
        }
    }

    private func applyHoldTargetHoverTransition(
        from previous: ButtonActivationTargetKind?,
        to next: ButtonActivationTargetKind?
    ) {
        guard previous != next else { return }
        switch next {
        case .lock:
            enterLockedMode()
        case .continuousAutoTap:
            enterContinuousAutoTapMode()
        case .none:
            stopAutoTapTimerOnly(releaseInputs: true)
            inputState.releaseAll(forSource: lockSourceToken)
            inputState.releaseAll(forSource: normalSourceToken)
            stateLock.lock()
            let wasActive = (activeMode != .idle)
            activeMode = .idle
            stateLock.unlock()
            if wasActive {
                refreshBadgeVisual()
            }
            AppLogger.shared.debug(
                .inputActivation,
                event: "activation.hold_target.exited",
                "Finger moved off hold-to-trigger target; stopped active trigger",
                fields: [
                    "owner_id": .string(ownerId),
                    "prev_target": .string(String(describing: previous)),
                ]
            )
        }
    }

    private func enterLockedMode() {
        stopAutoTapTimerOnly(releaseInputs: true)
        // Atomically transfer ownership from normalTouch -> longPressLock (NO brief release gap!)
        for key in logicalKeys {
            inputState.transferOwnership(of: key, from: normalSourceToken, to: lockSourceToken)
        }
        activeMode = .locked
        refreshBadgeVisual()
        AppLogger.shared.debug(
            .inputActivation,
            event: "activation.locked.entered",
            "Entered long-press lock mode",
            fields: [
                "owner_id": .string(ownerId),
                "key_count": .int(Int64(logicalKeys.count)),
            ]
        )
#if !os(tvOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
#endif
    }

    private func enterContinuousAutoTapMode() {
        // Release normal hold and any previous lock before starting auto-tap cycles
        inputState.releaseAll(forSource: lockSourceToken)
        inputState.releaseAll(forSource: normalSourceToken)
        stopAutoTapTimerOnly(releaseInputs: true)

        stateLock.lock()
        activeMode = .continuousAutoTap
        autoTapCompletedCount = 0
        autoTapGeneration &+= 1
        let generation = autoTapGeneration
        let keysSnapshot = logicalKeys
        let maxRepeats = config.continuousAutoTapRepeatCount
        let interval = config.intervalSeconds
        let holdDuration = config.holdDurationSeconds
        stateLock.unlock()

        let timer = SafeTimer(
            interval: interval,
            delay: 0,
            queueLabel: "com.voidlink.continuousAutoTap.\(ownerId)"
        ) { [weak self] in
            guard let self else { return }
            self.fireAutoTapCycle(
                generation: generation,
                keys: keysSnapshot,
                maxRepeats: maxRepeats,
                holdDuration: holdDuration
            )
        }
        autoTapTimer = timer
        timer.restart(minimumRunCount: 0)
        refreshBadgeVisual()
        AppLogger.shared.debug(
            .inputActivation,
            event: "activation.autotap.started",
            "Started continuous auto-tap mode",
            fields: [
                "owner_id": .string(ownerId),
                "interval_ms": .double(interval * 1000.0),
                "hold_ms": .double(holdDuration * 1000.0),
                "max_repeats": .int(Int64(maxRepeats)),
            ]
        )
#if !os(tvOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
#endif
    }

    private func fireAutoTapCycle(
        generation: UInt64,
        keys: [LogicalInputKey],
        maxRepeats: UInt32,
        holdDuration: TimeInterval
    ) {
        let shouldStop: Bool
        let isFinalTap: Bool
        let isStillValid = isLifecycleValid?() ?? true

        stateLock.lock()
        guard generation == autoTapGeneration, activeMode == .continuousAutoTap else {
            stateLock.unlock()
            return
        }
        if !isStillValid {
            stateLock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stopAllActiveModes(releaseInputs: true)
            }
            return
        }
        if maxRepeats > 0, autoTapCompletedCount >= maxRepeats {
            shouldStop = true
            isFinalTap = false
        } else {
            shouldStop = false
            autoTapCompletedCount += 1
            isFinalTap = (maxRepeats > 0 && autoTapCompletedCount >= maxRepeats)
        }
        stateLock.unlock()

        if shouldStop {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let matches = (self.autoTapGeneration == generation)
                self.stateLock.unlock()
                if matches {
                    self.stopAllActiveModes(releaseInputs: true)
                }
            }
            return
        }

        let capturedSource = autoTapSourceToken
        for key in keys {
            inputState.press(key, source: capturedSource)
        }

        let releaseWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for key in keys {
                self.inputState.release(key, source: capturedSource)
            }
            self.stateLock.lock()
            let shouldFinalize = isFinalTap && self.autoTapGeneration == generation
            self.stateLock.unlock()
            if shouldFinalize {
                self.stopAllActiveModes(releaseInputs: true)
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                releaseWork.perform()
                return
            }
            self.stateLock.lock()
            let matches = (self.autoTapGeneration == generation && self.activeMode == .continuousAutoTap)
            if matches {
                self.pendingHoldReleaseWorkItem?.cancel()
                self.pendingHoldReleaseWorkItem = releaseWork
            }
            self.stateLock.unlock()
            guard matches else {
                releaseWork.perform()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: releaseWork)
        }
    }

    func stopAllActiveModes(releaseInputs: Bool) {
        cancelPendingLongPress()
        dismissTargetOverlay()
        activeTouch = nil
        stopAutoTapTimerOnly(releaseInputs: releaseInputs)
        if releaseInputs {
            inputState.releaseAll(forSource: lockSourceToken)
            inputState.releaseAll(forSource: normalSourceToken)
        }
        stateLock.lock()
        let wasActive = (activeMode != .idle)
        activeMode = .idle
        stateLock.unlock()
        if wasActive {
            refreshBadgeVisual()
        }
    }

    private func stopAutoTapTimerOnly(releaseInputs: Bool) {
        stateLock.lock()
        autoTapGeneration &+= 1
        let pending = pendingHoldReleaseWorkItem
        pendingHoldReleaseWorkItem = nil
        let timer = autoTapTimer
        autoTapTimer = nil
        stateLock.unlock()

        pending?.cancel()
        timer?.clean()
        if releaseInputs {
            inputState.releaseAll(forSource: autoTapSourceToken)
        }
    }

    private func cancelPendingLongPress() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
    }

    private func presentTargetOverlay(in containerView: UIView?) {
        guard activeTouch != nil, config.isAnyFeatureEnabled else { return }
        guard let widget = hostWidget, let container = containerView ?? widget.superview else { return }

        let widgetFrameInContainer = widget.convert(widget.bounds, to: container)
        let placements = ButtonActivationTargetLayout.computeTargets(
            for: widgetFrameInContainer,
            in: container.bounds,
            safeAreaInsets: container.safeAreaInsets,
            lockEnabled: config.longPressLockEnabled,
            autoTapEnabled: config.continuousAutoTapEnabled
        )
        guard !placements.isEmpty else { return }

        targetPlacements = placements
        isTargetOverlayVisible = true
        hoveredTarget = nil

#if !os(tvOS)
        let overlay = ActivationTargetOverlayView(frame: container.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(overlay)
        container.bringSubviewToFront(overlay)
        overlay.show(targets: placements)
        overlayView = overlay
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
#endif
    }

    private func updateTargetHover(at point: CGPoint) {
        let previous = hoveredTarget
#if !os(tvOS)
        let next = overlayView?.updateHover(at: point)
#else
        let next = targetPlacements.first(where: { $0.contains(point) })?.kind
#endif
        hoveredTarget = next
        if config.holdTargetToTrigger, previous != next {
            applyHoldTargetHoverTransition(from: previous, to: next)
        }
    }

    private func dismissTargetOverlay() {
        isTargetOverlayVisible = false
        hoveredTarget = nil
        targetPlacements.removeAll()
#if !os(tvOS)
        overlayView?.removeFromSuperview()
        overlayView = nil
#endif
    }
}
