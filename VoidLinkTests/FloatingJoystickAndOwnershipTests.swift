//
//  FloatingJoystickAndOwnershipTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for FloatingJoystickMath and TouchOwnershipArbitrator.
//

import CoreGraphics
import XCTest
@testable import VoidLink

private final class MockFloatingJoystickSink: LogicalInputSink {
    var events: [String] = []
    var pressedButtons: Set<Int32> = []

    func setGamepadButton(_ flag: Int32, pressed: Bool) {
        events.append("btn:\(flag):\(pressed ? "down" : "up")")
        if pressed { pressedButtons.insert(flag) } else { pressedButtons.remove(flag) }
    }

    func setLeftTrigger(_ value: UInt8) {}
    func setRightTrigger(_ value: UInt8) {}
    func setKeyboardKey(_ keyCode: Int16, pressed: Bool) {}
    func setMouseButton(_ button: Int32, pressed: Bool) {}
}

final class FloatingJoystickAndOwnershipTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 800, height: 400)

    func testFloatingStickCircularClampDeadzoneAndInversion() {
        let axis = FloatingStickAxisConfig(
            enabled: true,
            radius: 40,
            sensitivity: 1.0,
            deadzone: 0.10,
            invertX: false,
            invertY: false
        )

        // Inside deadzone (3pt / 40pt = 0.075 <= 0.10) -> zero
        let dead = FloatingJoystickMath.evaluate(
            origin: CGPoint(x: 100, y: 100),
            touchPoint: CGPoint(x: 103, y: 100),
            axisConfig: axis,
            dynamicOrigin: false
        )
        XCTAssertEqual(dead.stickX, 0)
        XCTAssertEqual(dead.stickY, 0)

        // Diagonal beyond radius (100, 100) -> (200, 0): screen-right + screen-up -> (+0.707, +0.707) clamped to unit circle
        let diag = FloatingJoystickMath.evaluate(
            origin: CGPoint(x: 100, y: 100),
            touchPoint: CGPoint(x: 200, y: 0),
            axisConfig: axis,
            dynamicOrigin: false
        )
        XCTAssertEqual(hypot(diag.normalizedX, diag.normalizedY), 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(diag.stickX, 20000)
        XCTAssertGreaterThan(diag.stickY, 20000)
        XCTAssertEqual(diag.origin, CGPoint(x: 100, y: 100))

        // Axis inversion flips signs
        let inverted = FloatingStickAxisConfig(enabled: true, radius: 40, sensitivity: 1.0, deadzone: 0.0, invertX: true, invertY: true)
        let invOut = FloatingJoystickMath.evaluate(
            origin: CGPoint(x: 100, y: 100),
            touchPoint: CGPoint(x: 140, y: 100),
            axisConfig: inverted,
            dynamicOrigin: false
        )
        XCTAssertEqual(invOut.stickX, -32766)
    }

    func testDynamicFollowOriginMovesWhenExceedingRadius() {
        let axis = FloatingStickAxisConfig(enabled: true, radius: 40, sensitivity: 1.0, deadzone: 0.05)
        let out = FloatingJoystickMath.evaluate(
            origin: CGPoint(x: 100, y: 100),
            touchPoint: CGPoint(x: 170, y: 100), // 70pt right -> exceeds 40pt by 30pt
            axisConfig: axis,
            dynamicOrigin: true
        )
        XCTAssertEqual(out.origin.x, 130, accuracy: 0.001)
        XCTAssertEqual(out.origin.y, 100, accuracy: 0.001)
        XCTAssertEqual(out.stickX, 32766)
    }

    func testOwnershipPriorityAndDualStickSideLockAcrossDivider() {
        let arb = TouchOwnershipArbitrator(config: TouchArbitrationConfig(
            floatingJoystickEnabled: true,
            leftFloatingJoystickEnabled: true,
            rightFloatingJoystickEnabled: true,
            splitRatio: 0.5,
            hasBoundMultiFingerGestures: false
        ))

        // Priority 1: System/UI
        let sys = arb.registerTouchBegan(touchId: 1, location: CGPoint(x: 100, y: 100), timestamp: 1.0, canvasBounds: canvas, isSystemOrUI: true, isWidgetHit: false)
        XCTAssertEqual(sys.ownership, .systemOrUI)

        // Priority 2: Valid Widget
        let wid = arb.registerTouchBegan(touchId: 2, location: CGPoint(x: 120, y: 100), timestamp: 1.0, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: true)
        XCTAssertEqual(wid.ownership, .widget)

        // Left blank touch -> Left Floating Joystick (zero latency because no gestures bound)
        let left = arb.registerTouchBegan(touchId: 3, location: CGPoint(x: 200, y: 200), timestamp: 1.0, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: false)
        XCTAssertEqual(left.ownership, .leftFloatingJoystick)

        // Right blank touch -> Right Floating Joystick simultaneously
        let right = arb.registerTouchBegan(touchId: 4, location: CGPoint(x: 600, y: 200), timestamp: 1.0, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: false)
        XCTAssertEqual(right.ownership, .rightFloatingJoystick)

        // Extra touch in left half MUST NOT hijack left joystick
        let extraLeft = arb.registerTouchBegan(touchId: 5, location: CGPoint(x: 150, y: 250), timestamp: 1.1, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: false)
        XCTAssertEqual(extraLeft.ownership, .ignored)
        XCTAssertEqual(arb.leftJoystickTouchId, 3)

        // Moving left touch across the 50% divider (x = 400 -> 550) MUST keep its left joystick ownership!
        let movedLeft = arb.registerTouchMoved(touchId: 3, location: CGPoint(x: 550, y: 200), timestamp: 1.2)
        XCTAssertEqual(movedLeft?.state.ownership, .leftFloatingJoystick)
        XCTAssertEqual(movedLeft?.state.initialSide, .left)

        // Ending left touch frees left slot; confirmed joystick touch cannot be stolen by gesture
        XCTAssertTrue(arb.claimTouchesForGesture([4]).isEmpty)
        XCTAssertEqual(arb.state(for: 4)?.ownership, .rightFloatingJoystick)

        _ = arb.registerTouchEndedOrCancelled(touchId: 3)
        XCTAssertNil(arb.leftJoystickTouchId)
    }

    func testConfirmedDualSticksCoexistWithBoundGestures() {
        let arb = TouchOwnershipArbitrator(config: TouchArbitrationConfig(
            floatingJoystickEnabled: true,
            leftFloatingJoystickEnabled: true,
            rightFloatingJoystickEnabled: true,
            splitRatio: 0.5,
            hasBoundMultiFingerGestures: true,
            maxGestureHorizontalSpacing: 80,
            joystickEarlyCommitDisplacement: 12
        ))

        // Left thumb touches down -> pendingGesture
        let t1 = arb.registerTouchBegan(touchId: 10, location: CGPoint(x: 120, y: 250), timestamp: 1.0, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: false)
        XCTAssertEqual(t1.ownership, .pendingGesture)

        // Right thumb touches down simultaneously far away (680pt away) -> immediately Right Floating Joystick, not stalled!
        let t2 = arb.registerTouchBegan(touchId: 20, location: CGPoint(x: 680, y: 250), timestamp: 1.02, canvasBounds: canvas, isSystemOrUI: false, isWidgetHit: false)
        XCTAssertEqual(t2.ownership, .rightFloatingJoystick)

        // Left thumb moves 15pt -> promotes early to Left Floating Joystick preserving initialLocation (120, 250)!
        let moved1 = arb.registerTouchMoved(touchId: 10, location: CGPoint(x: 135, y: 250), timestamp: 1.04)
        XCTAssertEqual(moved1?.state.ownership, .leftFloatingJoystick)
        XCTAssertEqual(moved1?.state.initialLocation, CGPoint(x: 120, y: 250))
        XCTAssertTrue(moved1?.promotedFromPending == true)
    }

    func testDoubleTapR3PulseSurvivesQuickFingerLiftAndClearsOnHardReset() {
        let sink = MockFloatingJoystickSink()
        let inputState = VirtualInputStateManager(sink: sink)
        let controller = FloatingJoystickController(inputState: inputState)
        controller.config = FloatingJoystickConfig(enabled: true, doubleTapL3R3: true)
        controller.doubleTapPulseDuration = 0.05

        let r3Key = LogicalInputKey.gamepadButton(Int32(RS_CLK_FLAG))
        let tapPoint = CGPoint(x: 640, y: 240)

        // Tap 1 down & lift
        controller.beginStick(side: .right, touchId: 101, origin: tapPoint, currentPoint: tapPoint, timestamp: 1.00)
        controller.endStick(side: .right, touchId: 101)
        XCTAssertFalse(inputState.isPressed(r3Key))

        // Tap 2 down triggers R3; immediate lift MUST NOT cancel the in-flight 50ms pulse
        controller.beginStick(side: .right, touchId: 102, origin: tapPoint, currentPoint: tapPoint, timestamp: 1.14)
        XCTAssertTrue(inputState.isPressed(r3Key))
        controller.endStick(side: .right, touchId: 102)
        XCTAssertTrue(inputState.isPressed(r3Key))

        // Wait for scheduled pulse release
        let releasedExp = expectation(description: "R3 pulse releases after pulse duration")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            releasedExp.fulfill()
        }
        wait(for: [releasedExp], timeout: 1.0)
        XCTAssertFalse(inputState.isPressed(r3Key))

        // Hard reset (layout switch / disconnect) MUST cancel pending pulse immediately
        controller.beginStick(side: .right, touchId: 103, origin: tapPoint, currentPoint: tapPoint, timestamp: 2.00)
        controller.endStick(side: .right, touchId: 103)
        controller.beginStick(side: .right, touchId: 104, origin: tapPoint, currentPoint: tapPoint, timestamp: 2.12)
        XCTAssertTrue(inputState.isPressed(r3Key))
        controller.resetAllSticks()
        XCTAssertFalse(inputState.isPressed(r3Key))
    }

    func testDoubleTapR3WorksWithBoundMultiFingerGesturesViaSolitaryTapFallback() {
        let sink = MockFloatingJoystickSink()
        let inputState = VirtualInputStateManager(sink: sink)
        let joystick = FloatingJoystickController(inputState: inputState)
        let gestures = GestureMappingController(inputState: inputState)
        let ownership = TouchOwnershipManager()

        let profile = OSCProfile(name: "DoubleTapGestureProfile", buttonStates: NSMutableArray(), isSelected: true)
        profile.floatingJoystickEnabled = true
        profile.floatingLeftJoystickEnabled = true
        profile.floatingRightJoystickEnabled = true
        profile.floatingJoystickSplitRatio = 0.5
        profile.floatingJoystickDoubleTapL3R3 = true
        let gestureCfg = GestureMappingConfiguration(bindings: [
            .twoFingerSwipeDown: GestureBinding(commandString: "LB", outputMode: .pulse),
        ])
        gestureCfg.apply(to: profile)

        joystick.configure(with: profile, overlayContainer: nil, motionHandler: nil)
        joystick.doubleTapPulseDuration = 0.05
        gestures.configure(with: profile, canvasBounds: canvas, ownershipManager: ownership)
        ownership.updateConfiguration(
            profile: profile,
            hasBoundGestures: gestures.hasAnyBinding,
            maxCoarrivalWindow: gestures.maxCoarrivalWindow,
            maxHorizontalSpacing: gestures.maxHorizontalSpacing,
            maxVerticalDeviation: gestures.maxVerticalDeviation
        )
        gestures.onSolitaryTapFallback = { side, location, timestamp in
            joystick.handleQuickTap(side: side, location: location, timestamp: timestamp)
        }

        let r3Key = LogicalInputKey.gamepadButton(Int32(RS_CLK_FLAG))
        let pt = CGPoint(x: 650, y: 220)

        // Two rapid right-side taps that lift inside the 100ms gesture co-arrival window
        gestures.handlePendingTouchBegan(touchId: 201, location: pt, timestamp: 5.00)
        gestures.handleTouchEnded(touchId: 201, timestamp: 5.04)
        XCTAssertFalse(inputState.isPressed(r3Key))

        gestures.handlePendingTouchBegan(touchId: 202, location: CGPoint(x: pt.x + 4, y: pt.y - 3), timestamp: 5.15)
        gestures.handleTouchEnded(touchId: 202, timestamp: 5.19)
        XCTAssertTrue(inputState.isPressed(r3Key))

        let releasedExp = expectation(description: "R3 quick-tap pulse releases")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            releasedExp.fulfill()
        }
        wait(for: [releasedExp], timeout: 1.0)
        XCTAssertFalse(inputState.isPressed(r3Key))
    }
}
