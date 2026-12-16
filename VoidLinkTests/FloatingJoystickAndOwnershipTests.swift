//
//  FloatingJoystickAndOwnershipTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for FloatingJoystickMath and TouchOwnershipArbitrator.
//

import CoreGraphics
import XCTest
@testable import VoidLink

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
}
