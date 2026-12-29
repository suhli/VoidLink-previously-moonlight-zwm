//
//  FloatingJoystickController.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Pure Configuration & Stick Math (Unit-Testable Core)

struct FloatingStickAxisConfig: Equatable {
    var enabled: Bool
    var radius: CGFloat          // default 40pt
    var sensitivity: CGFloat     // default 1.0
    var deadzone: CGFloat        // default 0.05 (5%)
    var invertX: Bool
    var invertY: Bool

    init(
        enabled: Bool = true,
        radius: CGFloat = 40.0,
        sensitivity: CGFloat = 1.0,
        deadzone: CGFloat = 0.05,
        invertX: Bool = false,
        invertY: Bool = false
    ) {
        self.enabled = enabled
        self.radius = min(max(radius, 20.0), 140.0)
        self.sensitivity = min(max(sensitivity, 0.2), 3.0)
        self.deadzone = min(max(deadzone, 0.0), 0.45)
        self.invertX = invertX
        self.invertY = invertY
    }
}

struct FloatingJoystickConfig: Equatable {
    var enabled: Bool
    var splitRatio: CGFloat
    var left: FloatingStickAxisConfig
    var right: FloatingStickAxisConfig
    var dynamicOrigin: Bool
    var showIndicator: Bool
    var indicatorSize: CGFloat
    var indicatorAlpha: CGFloat
    var doubleTapL3R3: Bool

    init(
        enabled: Bool = false,
        splitRatio: CGFloat = 0.5,
        left: FloatingStickAxisConfig = FloatingStickAxisConfig(),
        right: FloatingStickAxisConfig = FloatingStickAxisConfig(),
        dynamicOrigin: Bool = false,
        showIndicator: Bool = true,
        indicatorSize: CGFloat = 1.0,
        indicatorAlpha: CGFloat = 0.75,
        doubleTapL3R3: Bool = false
    ) {
        self.enabled = enabled
        self.splitRatio = min(max(splitRatio, 0.15), 0.85)
        self.left = left
        self.right = right
        self.dynamicOrigin = dynamicOrigin
        self.showIndicator = showIndicator
        self.indicatorSize = min(max(indicatorSize, 0.5), 2.0)
        self.indicatorAlpha = min(max(indicatorAlpha, 0.1), 1.0)
        self.doubleTapL3R3 = doubleTapL3R3
    }

    static func from(profile: OSCProfile) -> FloatingJoystickConfig {
        FloatingJoystickConfig(
            enabled: profile.floatingJoystickEnabled,
            splitRatio: profile.floatingJoystickSplitRatio,
            left: FloatingStickAxisConfig(
                enabled: profile.floatingLeftJoystickEnabled,
                radius: profile.floatingLeftStickRadius,
                sensitivity: profile.floatingLeftStickSensitivity,
                deadzone: profile.floatingLeftStickDeadzone,
                invertX: profile.floatingLeftInvertX,
                invertY: profile.floatingLeftInvertY
            ),
            right: FloatingStickAxisConfig(
                enabled: profile.floatingRightJoystickEnabled,
                radius: profile.floatingRightStickRadius,
                sensitivity: profile.floatingRightStickSensitivity,
                deadzone: profile.floatingRightStickDeadzone,
                invertX: profile.floatingRightInvertX,
                invertY: profile.floatingRightInvertY
            ),
            dynamicOrigin: profile.floatingJoystickDynamicOrigin,
            showIndicator: profile.floatingJoystickShowIndicator,
            indicatorSize: profile.floatingJoystickIndicatorSize,
            indicatorAlpha: profile.floatingJoystickIndicatorAlpha,
            doubleTapL3R3: profile.floatingJoystickDoubleTapL3R3
        )
    }

    func apply(to profile: OSCProfile) {
        profile.floatingJoystickEnabled = enabled
        profile.floatingJoystickSplitRatio = splitRatio
        profile.floatingLeftJoystickEnabled = left.enabled
        profile.floatingLeftStickRadius = left.radius
        profile.floatingLeftStickSensitivity = left.sensitivity
        profile.floatingLeftStickDeadzone = left.deadzone
        profile.floatingLeftInvertX = left.invertX
        profile.floatingLeftInvertY = left.invertY
        profile.floatingRightJoystickEnabled = right.enabled
        profile.floatingRightStickRadius = right.radius
        profile.floatingRightStickSensitivity = right.sensitivity
        profile.floatingRightStickDeadzone = right.deadzone
        profile.floatingRightInvertX = right.invertX
        profile.floatingRightInvertY = right.invertY
        profile.floatingJoystickDynamicOrigin = dynamicOrigin
        profile.floatingJoystickShowIndicator = showIndicator
        profile.floatingJoystickIndicatorSize = indicatorSize
        profile.floatingJoystickIndicatorAlpha = indicatorAlpha
        profile.floatingJoystickDoubleTapL3R3 = doubleTapL3R3
    }
}

struct FloatingStickOutput: Equatable {
    let origin: CGPoint
    let clampedThumbPoint: CGPoint
    let normalizedX: CGFloat   // -1...1 (screen-right positive unless inverted)
    let normalizedY: CGFloat   // -1...1 (gamepad-up positive unless inverted)
    let stickX: Int16          // -32766...32766
    let stickY: Int16          // -32766...32766

    static let zero = FloatingStickOutput(
        origin: .zero,
        clampedThumbPoint: .zero,
        normalizedX: 0,
        normalizedY: 0,
        stickX: 0,
        stickY: 0
    )
}

enum FloatingJoystickMath {
    static let maxStickValue: CGFloat = 32766.0 // 0x7FFE, matching OnScreenWidgetView

    /// Computes updated origin (if dynamic origin is enabled), circularly-clamped thumb point,
    /// deadzone-compensated normalized vector, and Moonlight Int16 stick values.
    static func evaluate(
        origin: CGPoint,
        touchPoint: CGPoint,
        axisConfig: FloatingStickAxisConfig,
        dynamicOrigin: Bool
    ) -> FloatingStickOutput {
        let radius = max(10.0, axisConfig.radius)
        var effectiveOrigin = origin
        var dx = touchPoint.x - effectiveOrigin.x
        var dy = touchPoint.y - effectiveOrigin.y
        var distance = hypot(dx, dy)

        // Dynamic follow origin: drag origin along behind finger when exceeding max radius
        if dynamicOrigin && distance > radius && distance > 0.0001 {
            let excess = distance - radius
            let ux = dx / distance
            let uy = dy / distance
            effectiveOrigin = CGPoint(
                x: effectiveOrigin.x + ux * excess,
                y: effectiveOrigin.y + uy * excess
            )
            dx = touchPoint.x - effectiveOrigin.x
            dy = touchPoint.y - effectiveOrigin.y
            distance = radius
        }

        // Circular clamp for visual thumb point & raw normalized displacement
        let clampedDist = min(distance, radius)
        let dirX = distance > 0.0001 ? (dx / distance) : 0
        let dirY = distance > 0.0001 ? (dy / distance) : 0
        let thumbPoint = CGPoint(
            x: effectiveOrigin.x + dirX * clampedDist,
            y: effectiveOrigin.y + dirY * clampedDist
        )

        let rawMag = clampedDist / radius // 0...1
        let deadzone = min(max(axisConfig.deadzone, 0.0), 0.95)
        let scaledMag: CGFloat
        if rawMag <= deadzone {
            scaledMag = 0
        } else {
            let rescaled = (rawMag - deadzone) / max(0.0001, 1.0 - deadzone)
            scaledMag = min(1.0, rescaled * axisConfig.sensitivity)
        }

        // Screen coordinates: +X is right, +Y is down; Moonlight stick: +X is right, +Y is UP
        var normX = dirX * scaledMag
        var normY = -dirY * scaledMag

        if axisConfig.invertX { normX = -normX }
        if axisConfig.invertY { normY = -normY }

        // Final circular clamp after sensitivity
        let finalMag = hypot(normX, normY)
        if finalMag > 1.0 {
            normX /= finalMag
            normY /= finalMag
        }

        let stickX = Int16(clamping: Int((normX * maxStickValue).rounded()))
        let stickY = Int16(clamping: Int((normY * maxStickValue).rounded()))

        return FloatingStickOutput(
            origin: effectiveOrigin,
            clampedThumbPoint: thumbPoint,
            normalizedX: normX,
            normalizedY: normY,
            stickX: stickX,
            stickY: stickY
        )
    }
}

// MARK: - Active Stick Indicator Layer (Visible Only During Active Touch)

private final class FloatingStickIndicatorView: UIView {
    private let ringLayer = CAShapeLayer()
    private let thumbLayer = CAShapeLayer()
    private let centerDotLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isHidden = true

        ringLayer.fillColor = UIColor.black.withAlphaComponent(0.22).cgColor
        ringLayer.strokeColor = UIColor.white.withAlphaComponent(0.75).cgColor
        ringLayer.lineWidth = 2.0
        layer.addSublayer(ringLayer)

        centerDotLayer.fillColor = UIColor.white.withAlphaComponent(0.5).cgColor
        layer.addSublayer(centerDotLayer)

        thumbLayer.fillColor = UIColor.systemTeal.withAlphaComponent(0.85).cgColor
        thumbLayer.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        thumbLayer.lineWidth = 1.5
        layer.addSublayer(thumbLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        origin: CGPoint,
        thumbPoint: CGPoint,
        radius: CGFloat,
        scale: CGFloat,
        opacity: CGFloat,
        accentColor: UIColor
    ) {
        isHidden = false
        alpha = opacity
        let visualRadius = max(24, radius * scale)
        let thumbRadius = max(12, visualRadius * 0.42)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let ringRect = CGRect(
            x: origin.x - visualRadius,
            y: origin.y - visualRadius,
            width: visualRadius * 2,
            height: visualRadius * 2
        )
        ringLayer.path = UIBezierPath(ovalIn: ringRect).cgPath

        let dotRect = CGRect(x: origin.x - 3, y: origin.y - 3, width: 6, height: 6)
        centerDotLayer.path = UIBezierPath(ovalIn: dotRect).cgPath

        // Scale visual thumb offset proportionally to visualRadius
        let offsetX = (thumbPoint.x - origin.x) * (visualRadius / max(1, radius))
        let offsetY = (thumbPoint.y - origin.y) * (visualRadius / max(1, radius))
        let visualThumbCenter = CGPoint(x: origin.x + offsetX, y: origin.y + offsetY)
        let thumbRect = CGRect(
            x: visualThumbCenter.x - thumbRadius,
            y: visualThumbCenter.y - thumbRadius,
            width: thumbRadius * 2,
            height: thumbRadius * 2
        )
        thumbLayer.fillColor = accentColor.withAlphaComponent(0.85).cgColor
        thumbLayer.path = UIBezierPath(ovalIn: thumbRect).cgPath

        CATransaction.commit()
    }

    func hideIndicator() {
        isHidden = true
    }
}

// MARK: - Runtime Floating Joystick Controller

@objcMembers
final class FloatingJoystickController: NSObject {
    var config = FloatingJoystickConfig()
    weak var hostOverlayContainer: UIView?
    weak var motionHandler: MotionHandler?
    weak var oscProfile: OSCProfile?

    private let inputState: VirtualInputStateManager
    var doubleTapPulseDuration: TimeInterval = 0.08

    @objc override init() {
        self.inputState = .shared
        super.init()
    }

    @nonobjc init(inputState: VirtualInputStateManager) {
        self.inputState = inputState
        super.init()
    }

    deinit {
        resetAllSticks()
    }

    private struct ActiveStickSession {
        let touchId: UInt
        let side: FloatingJoystickSide
        var origin: CGPoint
        let generation: UInt64
        var lastOutput: FloatingStickOutput
    }

    private var leftSession: ActiveStickSession?
    private var rightSession: ActiveStickSession?
    private var leftStickGeneration: UInt64 = 0
    private var rightStickGeneration: UInt64 = 0

    // Optional double-tap L3/R3 tracking
    private var lastLeftTapTime: TimeInterval = 0
    private var lastLeftTapPoint: CGPoint = .zero
    private var lastRightTapTime: TimeInterval = 0
    private var lastRightTapPoint: CGPoint = .zero
    private let doubleTapWindow: TimeInterval = 0.30
    private let doubleTapMaxDist: CGFloat = 36.0
    private var l3r3PulseSequence: UInt64 = 0
    private var pendingLeftClickReleaseWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var pendingRightClickReleaseWorkItems: [UInt64: DispatchWorkItem] = [:]

    // Transient widget & legacy layer suppression state (never mutates profile!)
    private var suppressedWidgetOriginalHidden: [ObjectIdentifier: (widget: OnScreenWidgetView, wasHidden: Bool, wasUserInteractionEnabled: Bool)] = [:]
    private var suppressedLegacyOriginalHidden: [ObjectIdentifier: (layer: CALayer, wasHidden: Bool)] = [:]

    private let leftIndicator = FloatingStickIndicatorView(frame: .zero)
    private let rightIndicator = FloatingStickIndicatorView(frame: .zero)

    var isEnabled: Bool {
        config.enabled
    }

    @objc(configureWithProfile:overlayContainer:motionHandler:)
    func configure(with profile: OSCProfile, overlayContainer: UIView?, motionHandler: MotionHandler?) {
        let wasEnabled = config.enabled
        self.oscProfile = profile
        self.config = FloatingJoystickConfig.from(profile: profile)
        self.hostOverlayContainer = overlayContainer
        self.motionHandler = motionHandler
        attachIndicatorsIfNeeded()

        if !config.enabled && wasEnabled {
            resetAllSticks()
            restoreSuppressedWidgetsAndLegacyLayers()
        }
    }

    private func attachIndicatorsIfNeeded() {
        guard let container = hostOverlayContainer else { return }
        if leftIndicator.superview !== container {
            leftIndicator.frame = container.bounds
            leftIndicator.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(leftIndicator)
        }
        if rightIndicator.superview !== container {
            rightIndicator.frame = container.bounds
            rightIndicator.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(rightIndicator)
        }
    }

    // MARK: - Mutual Exclusion with Fixed Virtual Joysticks & Touchpad Widgets

    /// Determines whether an `OnScreenWidgetView` should be transiently suppressed while Floating Joystick mode is active.
    /// Keeps normal buttons, combos, D-Pads, triggers, functional buttons, folders, and gyro buttons active!
    static func shouldSuppressWidget(_ widget: OnScreenWidgetView) -> Bool {
        guard widget.widgetType == .touchPad else { return false }
        let cmd = widget.touchPadString
        if CommandManager.stickTouchPads.contains(cmd) || CommandManager.stickWheels.contains(cmd) {
            return true
        }
        if CommandManager.mousePads.contains(cmd)
            || cmd == "DS4TOUCH"
            || cmd == "DUMMYPAD"
            || cmd == "MOUSEWHEEL"
            || cmd == "WHEEL"
            || cmd == "DISCRETEWHEEL"
            || cmd == "DSWHEEL" {
            return true
        }
        return false
    }

    @objc(applyMutualExclusionWithWidgets:onScreenControls:)
    func applyMutualExclusion(widgets: [OnScreenWidgetView], onScreenControls: OnScreenControls?) {
        restoreSuppressedWidgetsAndLegacyLayers()
        guard config.enabled else { return }

        for widget in widgets {
            guard Self.shouldSuppressWidget(widget) else { continue }
            let id = ObjectIdentifier(widget)
            suppressedWidgetOriginalHidden[id] = (widget, widget.isHidden, widget.isUserInteractionEnabled)
            widget.isSuppressedByFloatingJoystick = true
            widget.releaseActiveStreamingInputState()
            widget.isHidden = true
            widget.isUserInteractionEnabled = false
        }

        if let osc = onScreenControls {
            let legacyStickLayers: [CALayer] = [
                osc._leftStick,
                osc._leftStickBackground,
                osc._rightStick,
                osc._rightStickBackground,
            ].compactMap { $0 }
            for layer in legacyStickLayers {
                let id = ObjectIdentifier(layer)
                suppressedLegacyOriginalHidden[id] = (layer, layer.isHidden)
                layer.isHidden = true
            }
        }
        if !suppressedWidgetOriginalHidden.isEmpty || !suppressedLegacyOriginalHidden.isEmpty {
            AppLogger.shared.debug(
                .inputJoystick,
                event: "joystick.mutual_exclusion.applied",
                "Suppressed fixed stick/touchpad widgets for floating joystick",
                fields: [
                    "suppressed_widgets": .int(Int64(suppressedWidgetOriginalHidden.count)),
                    "suppressed_legacy_layers": .int(Int64(suppressedLegacyOriginalHidden.count)),
                ]
            )
        }
    }

    func restoreSuppressedWidgetsAndLegacyLayers() {
        let restoredWidgets = suppressedWidgetOriginalHidden.count
        let restoredLegacy = suppressedLegacyOriginalHidden.count
        for entry in suppressedWidgetOriginalHidden.values {
            entry.widget.isSuppressedByFloatingJoystick = false
            if let parentFolder = OnScreenWidgetView.mapping[entry.widget.parentSequence], parentFolder.isFolder {
                entry.widget.isHidden = parentFolder.folded
                entry.widget.isUserInteractionEnabled = !parentFolder.folded
            } else {
                entry.widget.isHidden = entry.wasHidden
                entry.widget.isUserInteractionEnabled = entry.wasUserInteractionEnabled
            }
        }
        suppressedWidgetOriginalHidden.removeAll()

        for entry in suppressedLegacyOriginalHidden.values {
            entry.layer.isHidden = entry.wasHidden
        }
        suppressedLegacyOriginalHidden.removeAll()
        if restoredWidgets > 0 || restoredLegacy > 0 {
            AppLogger.shared.debug(
                .inputJoystick,
                event: "joystick.mutual_exclusion.restored",
                "Restored suppressed widgets and legacy stick layers",
                fields: [
                    "restored_widgets": .int(Int64(restoredWidgets)),
                    "restored_legacy_layers": .int(Int64(restoredLegacy)),
                ]
            )
        }
    }

    // MARK: - Stick Touch Lifecycle

    @objc(beginStickSide:touchId:origin:currentPoint:timestamp:)
    func beginStick(
        side: FloatingJoystickSide,
        touchId: UInt,
        origin: CGPoint,
        currentPoint: CGPoint,
        timestamp: TimeInterval
    ) {
        guard config.enabled else { return }
        let axisConfig = (side == .left) ? config.left : config.right
        guard axisConfig.enabled else { return }

        // Prevent overwriting an already-active stick on the same side
        if side == .left, let existing = leftSession, existing.touchId != touchId { return }
        if side == .right, let existing = rightSession, existing.touchId != touchId { return }

        attachIndicatorsIfNeeded()

        // Optional double-tap L3 / R3
        if config.doubleTapL3R3 {
            checkDoubleTapL3R3(side: side, location: origin, timestamp: timestamp)
        }

        let gen: UInt64
        if side == .left {
            leftStickGeneration &+= 1
            gen = leftStickGeneration
        } else {
            rightStickGeneration &+= 1
            gen = rightStickGeneration
        }

        let output = FloatingJoystickMath.evaluate(
            origin: origin,
            touchPoint: currentPoint,
            axisConfig: axisConfig,
            dynamicOrigin: config.dynamicOrigin
        )
        let session = ActiveStickSession(
            touchId: touchId,
            side: side,
            origin: output.origin,
            generation: gen,
            lastOutput: output
        )
        if side == .left {
            leftSession = session
        } else {
            rightSession = session
        }

        dispatchStickOutput(side: side, output: output, generation: gen)
        updateIndicator(side: side, output: output, radius: axisConfig.radius)
        AppLogger.shared.debug(
            .inputJoystick,
            event: "joystick.stick.began",
            "Floating joystick session started",
            fields: [
                "side": .string(side == .left ? "left" : "right"),
                "radius": .double(Double(axisConfig.radius)),
                "deadzone": .double(Double(axisConfig.deadzone)),
                "dynamic_origin": .bool(config.dynamicOrigin),
            ],
            operationId: "touch-\(touchId)"
        )
    }

    @objc(moveStickSide:touchId:currentPoint:)
    func moveStick(
        side: FloatingJoystickSide,
        touchId: UInt,
        currentPoint: CGPoint
    ) {
        guard config.enabled else { return }
        let axisConfig = (side == .left) ? config.left : config.right
        guard axisConfig.enabled else { return }

        if side == .left {
            guard var session = leftSession, session.touchId == touchId, session.generation == leftStickGeneration else { return }
            let output = FloatingJoystickMath.evaluate(
                origin: session.origin,
                touchPoint: currentPoint,
                axisConfig: axisConfig,
                dynamicOrigin: config.dynamicOrigin
            )
            session.origin = output.origin
            session.lastOutput = output
            leftSession = session
            dispatchStickOutput(side: .left, output: output, generation: session.generation)
            updateIndicator(side: .left, output: output, radius: axisConfig.radius)
            if AppLogger.shared.configurationStore.snapshot.includeDetailedInputCoordinates {
                AppLogger.shared.trace(
                    .inputJoystick,
                    event: "joystick.stick.moved",
                    "Floating joystick axis updated",
                    fields: [
                        "side": .string("left"),
                        "stick_x": .int(Int64(output.stickX)),
                        "stick_y": .int(Int64(output.stickY)),
                    ],
                    operationId: "touch-\(touchId)",
                    rateLimitKey: "joystick.move.left",
                    minInterval: AppLogger.shared.configurationStore.snapshot.traceSamplingIntervalSeconds
                )
            }
        } else {
            guard var session = rightSession, session.touchId == touchId, session.generation == rightStickGeneration else { return }
            let output = FloatingJoystickMath.evaluate(
                origin: session.origin,
                touchPoint: currentPoint,
                axisConfig: axisConfig,
                dynamicOrigin: config.dynamicOrigin
            )
            session.origin = output.origin
            session.lastOutput = output
            rightSession = session
            dispatchStickOutput(side: .right, output: output, generation: session.generation)
            updateIndicator(side: .right, output: output, radius: axisConfig.radius)
            if AppLogger.shared.configurationStore.snapshot.includeDetailedInputCoordinates {
                AppLogger.shared.trace(
                    .inputJoystick,
                    event: "joystick.stick.moved",
                    "Floating joystick axis updated",
                    fields: [
                        "side": .string("right"),
                        "stick_x": .int(Int64(output.stickX)),
                        "stick_y": .int(Int64(output.stickY)),
                    ],
                    operationId: "touch-\(touchId)",
                    rateLimitKey: "joystick.move.right",
                    minInterval: AppLogger.shared.configurationStore.snapshot.traceSamplingIntervalSeconds
                )
            }
        }
    }

    @objc(handleQuickTapSide:location:timestamp:)
    func handleQuickTap(side: FloatingJoystickSide, location: CGPoint, timestamp: TimeInterval) {
        guard config.enabled, config.doubleTapL3R3 else { return }
        let axisConfig = (side == .left) ? config.left : config.right
        guard axisConfig.enabled else { return }
        if side == .left, leftSession != nil { return }
        if side == .right, rightSession != nil { return }
        checkDoubleTapL3R3(side: side, location: location, timestamp: timestamp)
    }

    @objc(endStickSide:touchId:)
    func endStick(side: FloatingJoystickSide, touchId: UInt) {
        if side == .left {
            guard leftSession?.touchId == touchId else { return }
            clearStick(.left, cancelPendingClickPulses: false)
        } else {
            guard rightSession?.touchId == touchId else { return }
            clearStick(.right, cancelPendingClickPulses: false)
        }
    }

    @nonobjc func clearStick(_ side: FloatingJoystickSide, cancelPendingClickPulses: Bool = true) {
        let hadSession = (side == .left) ? (leftSession != nil) : (rightSession != nil)
        if side == .left {
            leftStickGeneration &+= 1
            leftSession = nil
            leftIndicator.hideIndicator()
            sendClearStick(isLeft: true)
            if cancelPendingClickPulses {
                lastLeftTapTime = 0
                for item in pendingLeftClickReleaseWorkItems.values {
                    item.cancel()
                }
                pendingLeftClickReleaseWorkItems.removeAll()
                inputState.releaseAll(forOwnerIdPrefix: "floatingStick.left.")
            }
        } else {
            rightStickGeneration &+= 1
            rightSession = nil
            rightIndicator.hideIndicator()
            sendClearStick(isLeft: false)
            if cancelPendingClickPulses {
                lastRightTapTime = 0
                for item in pendingRightClickReleaseWorkItems.values {
                    item.cancel()
                }
                pendingRightClickReleaseWorkItems.removeAll()
                inputState.releaseAll(forOwnerIdPrefix: "floatingStick.right.")
            }
        }
        if hadSession {
            AppLogger.shared.debug(
                .inputJoystick,
                event: "joystick.stick.cleared",
                "Floating joystick centered and cleared",
                fields: [
                    "side": .string(side == .left ? "left" : "right"),
                    "cancelled_click_pulses": .bool(cancelPendingClickPulses),
                ]
            )
        }
    }

    @objc(resetAllSticks)
    func resetAllSticks() {
        clearStick(.left, cancelPendingClickPulses: true)
        clearStick(.right, cancelPendingClickPulses: true)
    }

    private func checkDoubleTapL3R3(side: FloatingJoystickSide, location: CGPoint, timestamp: TimeInterval) {
        let lastTime = (side == .left) ? lastLeftTapTime : lastRightTapTime
        let lastPoint = (side == .left) ? lastLeftTapPoint : lastRightTapPoint
        let dt = timestamp - lastTime
        let dist = hypot(location.x - lastPoint.x, location.y - lastPoint.y)

        if lastTime > 0 && dt > 0 && dt <= doubleTapWindow && dist <= doubleTapMaxDist {
            // Reset tap tracking so a triple-tap doesn't trigger two back-to-back clicks.
            if side == .left {
                lastLeftTapTime = 0
                lastLeftTapPoint = .zero
            } else {
                lastRightTapTime = 0
                lastRightTapPoint = .zero
            }

            let flag = (side == .left) ? Int32(LS_CLK_FLAG) : Int32(RS_CLK_FLAG)
            l3r3PulseSequence &+= 1
            let pulseId = l3r3PulseSequence
            let capturedSessionGen = OnScreenControls.currentInputSessionGeneration()
            let owner = (side == .left) ? "floatingStick.left.l3.p\(pulseId)" : "floatingStick.right.r3.p\(pulseId)"
            let source = InputSourceToken(kind: .normalTouch, ownerId: owner)
            inputState.press(.gamepadButton(flag), source: source)
            let releaseWork = DispatchWorkItem { [weak self] in
                if side == .left {
                    self?.pendingLeftClickReleaseWorkItems.removeValue(forKey: pulseId)
                } else {
                    self?.pendingRightClickReleaseWorkItems.removeValue(forKey: pulseId)
                }
                guard capturedSessionGen == OnScreenControls.currentInputSessionGeneration() else { return }
                self?.inputState.release(.gamepadButton(flag), source: source)
            }
            if side == .left {
                pendingLeftClickReleaseWorkItems[pulseId] = releaseWork
            } else {
                pendingRightClickReleaseWorkItems[pulseId] = releaseWork
            }
            let delay = max(0.01, doubleTapPulseDuration)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: releaseWork)
            AppLogger.shared.debug(
                .inputJoystick,
                event: "joystick.double_tap.triggered",
                "Floating joystick double-tap triggered stick click",
                fields: [
                    "side": .string(side == .left ? "left" : "right"),
                    "dt_ms": .double(dt * 1000.0),
                    "pulse_ms": .double(delay * 1000.0),
                ]
            )
            return
        }

        if side == .left {
            lastLeftTapTime = timestamp
            lastLeftTapPoint = location
        } else {
            lastRightTapTime = timestamp
            lastRightTapPoint = location
        }
    }

    private func dispatchStickOutput(side: FloatingJoystickSide, output: FloatingStickOutput, generation: UInt64) {
        let currentGen = (side == .left) ? leftStickGeneration : rightStickGeneration
        guard generation == currentGen else { return }

        let dx = CGFloat(output.stickX)
        let dy = CGFloat(output.stickY)
        let profile = oscProfile
        let sharedOSC = OnScreenControls.shared()
        if sharedOSC == nil {
            AppLogger.shared.warn(
                .inputJoystick,
                event: "joystick.stick.no_osc",
                "Floating joystick dropped output because OnScreenControls.shared() is nil",
                fields: [
                    "side": .string(side == .left ? "left" : "right"),
                    "session_gen": .int(Int64(OnScreenControls.currentInputSessionGeneration())),
                ],
                rateLimitKey: side == .left ? "joystick.no_osc.left" : "joystick.no_osc.right",
                minInterval: 1.0
            )
        }

        if side == .left {
            let mixToGyro = (profile?.mapGyroTo == .mapGyroToControllerStick && profile?.rollToLeftStick == true)
            if !mixToGyro || motionHandler?.gyroMixInputStarted() != true {
                sharedOSC?.sendLeftStickTouchPadEvent(dx, dy)
            }
            motionHandler?.mixOnScreenLeftStickAndGyroInput(x: dx, y: dy)
        } else {
            let mixToGyro = (profile?.mapGyroTo == .mapGyroToControllerStick && profile?.yawPitchToRightStick == true)
            if !mixToGyro || motionHandler?.gyroMixInputStarted() != true {
                sharedOSC?.sendRightStickTouchPadEvent(dx, dy)
            }
            motionHandler?.mixOnScreenRightStickAndGyroInput(x: dx, y: dy)
        }
        ControllerUtil.gamepadArrivalReported = true
    }

    private func sendClearStick(isLeft: Bool) {
        let profile = oscProfile
        let sharedOSC = OnScreenControls.shared()
        if isLeft {
            let mixToGyro = (profile?.mapGyroTo == .mapGyroToControllerStick && profile?.rollToLeftStick == true)
            if !mixToGyro || motionHandler?.gyroMixInputStarted() != true {
                sharedOSC?.clearLeftStickTouchPadFlag()
            }
            motionHandler?.mixOnScreenLeftStickAndGyroInput(x: 0, y: 0)
        } else {
            let mixToGyro = (profile?.mapGyroTo == .mapGyroToControllerStick && profile?.yawPitchToRightStick == true)
            if !mixToGyro || motionHandler?.gyroMixInputStarted() != true {
                sharedOSC?.clearRightStickTouchPadFlag()
            }
            motionHandler?.mixOnScreenRightStickAndGyroInput(x: 0, y: 0)
        }
    }

    private func updateIndicator(side: FloatingJoystickSide, output: FloatingStickOutput, radius: CGFloat) {
        guard config.showIndicator else {
            leftIndicator.hideIndicator()
            rightIndicator.hideIndicator()
            return
        }
        if side == .left {
            leftIndicator.update(
                origin: output.origin,
                thumbPoint: output.clampedThumbPoint,
                radius: radius,
                scale: config.indicatorSize,
                opacity: config.indicatorAlpha,
                accentColor: .systemTeal
            )
        } else {
            rightIndicator.update(
                origin: output.origin,
                thumbPoint: output.clampedThumbPoint,
                radius: radius,
                scale: config.indicatorSize,
                opacity: config.indicatorAlpha,
                accentColor: .systemOrange
            )
        }
    }
}

// MARK: - Layout Editor Split-Zone Divider Overlay (Edit Mode ONLY)

#if !os(tvOS)
final class FloatingJoystickEditorDividerView: UIView {
    var onSplitRatioChanged: ((CGFloat) -> Void)?
    var onSplitRatioDragEnded: ((CGFloat) -> Void)?

    private var canvasRect: CGRect = .zero
    private var config = FloatingJoystickConfig()

    private let leftZoneLayer = CALayer()
    private let rightZoneLayer = CALayer()
    private let dividerLineLayer = CAShapeLayer()
    private let handleView = UIView()
    private let leftBadge = UILabel()
    private let rightBadge = UILabel()

    private var isDraggingDivider = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isHidden = true

        leftZoneLayer.backgroundColor = UIColor.systemTeal.withAlphaComponent(0.08).cgColor
        rightZoneLayer.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.08).cgColor
        layer.addSublayer(leftZoneLayer)
        layer.addSublayer(rightZoneLayer)

        dividerLineLayer.strokeColor = UIColor.systemYellow.withAlphaComponent(0.85).cgColor
        dividerLineLayer.lineWidth = 2.0
        dividerLineLayer.lineDashPattern = [6, 4]
        layer.addSublayer(dividerLineLayer)

        handleView.backgroundColor = UIColor.systemYellow
        handleView.layer.cornerRadius = 12
        handleView.layer.shadowColor = UIColor.black.cgColor
        handleView.layer.shadowOpacity = 0.45
        handleView.layer.shadowRadius = 4
        handleView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(handleView)

        configureZoneBadge(leftBadge, color: .systemTeal)
        configureZoneBadge(rightBadge, color: .systemOrange)
        addSubview(leftBadge)
        addSubview(rightBadge)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureZoneBadge(_ label: UILabel, color: UIColor) {
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = color
        label.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        label.layer.cornerRadius = 6
        label.clipsToBounds = true
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
    }

    func update(config: FloatingJoystickConfig, canvasRect: CGRect) {
        self.config = config
        self.canvasRect = canvasRect
        isHidden = !config.enabled
        guard config.enabled, canvasRect.width > 0, canvasRect.height > 0 else { return }

        let splitX = canvasRect.minX + canvasRect.width * config.splitRatio
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        leftZoneLayer.isHidden = !config.left.enabled
        leftZoneLayer.frame = CGRect(x: canvasRect.minX, y: canvasRect.minY, width: splitX - canvasRect.minX, height: canvasRect.height)

        rightZoneLayer.isHidden = !config.right.enabled
        rightZoneLayer.frame = CGRect(x: splitX, y: canvasRect.minY, width: canvasRect.maxX - splitX, height: canvasRect.height)

        let path = UIBezierPath()
        path.move(to: CGPoint(x: splitX, y: canvasRect.minY))
        path.addLine(to: CGPoint(x: splitX, y: canvasRect.maxY))
        dividerLineLayer.path = path.cgPath

        handleView.frame = CGRect(x: splitX - 12, y: canvasRect.midY - 24, width: 24, height: 48)

        let leftPct = Int((config.splitRatio * 100).rounded())
        let rightPct = 100 - leftPct
        leftBadge.text = "  \(LocalizationHelper.localizedString(forKey: "Left Stick")) \(leftPct)%  "
        leftBadge.sizeToFit()
        leftBadge.isHidden = !config.left.enabled
        leftBadge.center = CGPoint(x: canvasRect.minX + (splitX - canvasRect.minX) * 0.5, y: canvasRect.maxY - 22)

        rightBadge.text = "  \(LocalizationHelper.localizedString(forKey: "Right Stick")) \(rightPct)%  "
        rightBadge.sizeToFit()
        rightBadge.isHidden = !config.right.enabled
        rightBadge.center = CGPoint(x: splitX + (canvasRect.maxX - splitX) * 0.5, y: canvasRect.maxY - 22)

        CATransaction.commit()
    }

    // Only intercept touches directly on the divider handle / vertical strip so widgets remain freely editable!
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, config.enabled, canvasRect.width > 0 else { return false }
        let splitX = canvasRect.minX + canvasRect.width * config.splitRatio
        let strip = CGRect(x: splitX - 20, y: canvasRect.minY, width: 40, height: canvasRect.height)
        return handleView.frame.insetBy(dx: -10, dy: -10).contains(point) || strip.contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        isDraggingDivider = true
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDraggingDivider, let touch = touches.first, canvasRect.width > 0 else { return }
        let x = touch.location(in: self).x
        let ratio = min(max((x - canvasRect.minX) / canvasRect.width, 0.15), 0.85)
        config.splitRatio = ratio
        update(config: config, canvasRect: canvasRect)
        onSplitRatioChanged?(ratio)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDraggingDivider else { return }
        isDraggingDivider = false
        onSplitRatioDragEnded?(config.splitRatio)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        isDraggingDivider = false
    }
}

// MARK: - Floating Joystick Settings Sheet (iOS/iPadOS)

final class FloatingJoystickSettingsViewController: UIViewController {
    private var config: FloatingJoystickConfig
    private let onChanged: (FloatingJoystickConfig) -> Void

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()

    private let enabledSwitch = UISwitch()
    private let leftEnabledSwitch = UISwitch()
    private let rightEnabledSwitch = UISwitch()
    private let splitSlider = UISlider()
    private let splitLabel = UILabel()

    private let leftRadiusSlider = UISlider()
    private let leftRadiusLabel = UILabel()
    private let leftSensSlider = UISlider()
    private let leftSensLabel = UILabel()
    private let leftDeadzoneSlider = UISlider()
    private let leftDeadzoneLabel = UILabel()
    private let leftInvertXSwitch = UISwitch()
    private let leftInvertYSwitch = UISwitch()

    private let rightRadiusSlider = UISlider()
    private let rightRadiusLabel = UILabel()
    private let rightSensSlider = UISlider()
    private let rightSensLabel = UILabel()
    private let rightDeadzoneSlider = UISlider()
    private let rightDeadzoneLabel = UILabel()
    private let rightInvertXSwitch = UISwitch()
    private let rightInvertYSwitch = UISwitch()

    private let originModeSegment = UISegmentedControl(items: [
        LocalizationHelper.localizedString(forKey: "Fixed Origin"),
        LocalizationHelper.localizedString(forKey: "Dynamic Follow")
    ])
    private let showIndicatorSwitch = UISwitch()
    private let indicatorSizeSlider = UISlider()
    private let indicatorSizeLabel = UILabel()
    private let indicatorAlphaSlider = UISlider()
    private let indicatorAlphaLabel = UILabel()
    private let doubleTapL3R3Switch = UISwitch()

    init(config: FloatingJoystickConfig, onChanged: @escaping (FloatingJoystickConfig) -> Void) {
        self.config = config
        self.onChanged = onChanged
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 400, height: 580)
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
        titleLabel.text = LocalizationHelper.localizedString(forKey: "Floating Joystick Mode")
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)

        let doneBtn = UIButton(type: .system)
        doneBtn.setTitle(LocalizationHelper.localizedString(forKey: "Done"), for: .normal)
        doneBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        doneBtn.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(doneBtn)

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

        addToggleRow(LocalizationHelper.localizedString(forKey: "Enable Floating Joystick"), enabledSwitch)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Left Zone Floating Joystick"), leftEnabledSwitch)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Right Zone Floating Joystick"), rightEnabledSwitch)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Left / Right Split Ratio"), valueLabel: splitLabel, slider: splitSlider, min: 0.15, max: 0.85)

        addSectionHeader(LocalizationHelper.localizedString(forKey: "Origin & Visuals"))
        originModeSegment.addTarget(self, action: #selector(controlChanged), for: .valueChanged)
        stackView.addArrangedSubview(originModeSegment)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Show Joystick Indicator"), showIndicatorSwitch)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Indicator Size"), valueLabel: indicatorSizeLabel, slider: indicatorSizeSlider, min: 0.5, max: 2.0)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Indicator Opacity"), valueLabel: indicatorAlphaLabel, slider: indicatorAlphaSlider, min: 0.1, max: 1.0)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Double-Tap for L3 / R3"), doubleTapL3R3Switch)

        addSectionHeader(LocalizationHelper.localizedString(forKey: "Left Joystick"))
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Active Radius"), valueLabel: leftRadiusLabel, slider: leftRadiusSlider, min: 20, max: 120)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Sensitivity"), valueLabel: leftSensLabel, slider: leftSensSlider, min: 0.3, max: 2.5)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Deadzone"), valueLabel: leftDeadzoneLabel, slider: leftDeadzoneSlider, min: 0.0, max: 0.40)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Invert X Axis"), leftInvertXSwitch)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Invert Y Axis"), leftInvertYSwitch)

        addSectionHeader(LocalizationHelper.localizedString(forKey: "Right Joystick"))
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Active Radius"), valueLabel: rightRadiusLabel, slider: rightRadiusSlider, min: 20, max: 120)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Sensitivity"), valueLabel: rightSensLabel, slider: rightSensSlider, min: 0.3, max: 2.5)
        addSliderRow(title: LocalizationHelper.localizedString(forKey: "Deadzone"), valueLabel: rightDeadzoneLabel, slider: rightDeadzoneSlider, min: 0.0, max: 0.40)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Invert X Axis"), rightInvertXSwitch)
        addToggleRow(LocalizationHelper.localizedString(forKey: "Invert Y Axis"), rightInvertYSwitch)
    }

    private func addSectionHeader(_ text: String) {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = .systemTeal
        stackView.addArrangedSubview(label)
    }

    private func addToggleRow(_ title: String, _ toggle: UISwitch) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15)
        label.numberOfLines = 2
        toggle.addTarget(self, action: #selector(controlChanged), for: .valueChanged)
        row.addArrangedSubview(label)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(toggle)
        stackView.addArrangedSubview(row)
    }

    private func addSliderRow(title: String, valueLabel: UILabel, slider: UISlider, min: Float, max: Float) {
        let header = UIStackView()
        header.axis = .horizontal
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 14)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        header.addArrangedSubview(label)
        header.addArrangedSubview(UIView())
        header.addArrangedSubview(valueLabel)
        stackView.addArrangedSubview(header)

        slider.minimumValue = min
        slider.maximumValue = max
        slider.addTarget(self, action: #selector(controlChanged), for: .valueChanged)
        stackView.addArrangedSubview(slider)
    }

    private func syncUI() {
        enabledSwitch.isOn = config.enabled
        leftEnabledSwitch.isOn = config.left.enabled
        rightEnabledSwitch.isOn = config.right.enabled
        splitSlider.value = Float(config.splitRatio)
        originModeSegment.selectedSegmentIndex = config.dynamicOrigin ? 1 : 0
        showIndicatorSwitch.isOn = config.showIndicator
        indicatorSizeSlider.value = Float(config.indicatorSize)
        indicatorAlphaSlider.value = Float(config.indicatorAlpha)
        doubleTapL3R3Switch.isOn = config.doubleTapL3R3

        leftRadiusSlider.value = Float(config.left.radius)
        leftSensSlider.value = Float(config.left.sensitivity)
        leftDeadzoneSlider.value = Float(config.left.deadzone)
        leftInvertXSwitch.isOn = config.left.invertX
        leftInvertYSwitch.isOn = config.left.invertY

        rightRadiusSlider.value = Float(config.right.radius)
        rightSensSlider.value = Float(config.right.sensitivity)
        rightDeadzoneSlider.value = Float(config.right.deadzone)
        rightInvertXSwitch.isOn = config.right.invertX
        rightInvertYSwitch.isOn = config.right.invertY

        updateReadouts()
    }

    private func updateReadouts() {
        let lp = Int((config.splitRatio * 100).rounded())
        splitLabel.text = "\(lp)% / \(100 - lp)%"
        indicatorSizeLabel.text = String(format: "%.2fx", config.indicatorSize)
        indicatorAlphaLabel.text = "\(Int((config.indicatorAlpha * 100).rounded()))%"
        leftRadiusLabel.text = "\(Int(config.left.radius.rounded())) pt"
        leftSensLabel.text = String(format: "%.2fx", config.left.sensitivity)
        leftDeadzoneLabel.text = "\(Int((config.left.deadzone * 100).rounded()))%"
        rightRadiusLabel.text = "\(Int(config.right.radius.rounded())) pt"
        rightSensLabel.text = String(format: "%.2fx", config.right.sensitivity)
        rightDeadzoneLabel.text = "\(Int((config.right.deadzone * 100).rounded()))%"
    }

    @objc private func controlChanged() {
        config.enabled = enabledSwitch.isOn
        config.left.enabled = leftEnabledSwitch.isOn
        config.right.enabled = rightEnabledSwitch.isOn
        config.splitRatio = CGFloat(splitSlider.value)
        config.dynamicOrigin = (originModeSegment.selectedSegmentIndex == 1)
        config.showIndicator = showIndicatorSwitch.isOn
        config.indicatorSize = CGFloat(indicatorSizeSlider.value)
        config.indicatorAlpha = CGFloat(indicatorAlphaSlider.value)
        config.doubleTapL3R3 = doubleTapL3R3Switch.isOn

        config.left.radius = CGFloat(leftRadiusSlider.value.rounded())
        config.left.sensitivity = CGFloat(leftSensSlider.value)
        config.left.deadzone = CGFloat(leftDeadzoneSlider.value)
        config.left.invertX = leftInvertXSwitch.isOn
        config.left.invertY = leftInvertYSwitch.isOn

        config.right.radius = CGFloat(rightRadiusSlider.value.rounded())
        config.right.sensitivity = CGFloat(rightSensSlider.value)
        config.right.deadzone = CGFloat(rightDeadzoneSlider.value)
        config.right.invertX = rightInvertXSwitch.isOn
        config.right.invertY = rightInvertYSwitch.isOn

        updateReadouts()
        onChanged(config)
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }
}
#endif
