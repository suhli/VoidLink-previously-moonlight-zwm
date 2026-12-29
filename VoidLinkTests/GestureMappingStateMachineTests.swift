//
//  GestureMappingStateMachineTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for MultiFingerGestureStateMachine conflict resolution.
//

import CoreGraphics
import XCTest
@testable import VoidLink

final class GestureMappingStateMachineTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 844, height: 390)

    func testTwoFingerSideBySideSwipeDownAndSingleTrigger() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerSwipeDown: GestureBinding(commandString: "LB", outputMode: .pulse)
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        XCTAssertTrue(sm.handleTouchBegan(touchId: 1, location: CGPoint(x: 200, y: 100), timestamp: 1.00).isEmpty)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 2, location: CGPoint(x: 250, y: 105), timestamp: 1.04).isEmpty)

        // Move both fingers down by 50pt -> recognizes twoFingerSwipeDown once
        XCTAssertTrue(sm.handleTouchMoved(touchId: 1, location: CGPoint(x: 202, y: 150), timestamp: 1.12).isEmpty)
        let evts = sm.handleTouchMoved(touchId: 2, location: CGPoint(x: 252, y: 155), timestamp: 1.13)
        XCTAssertEqual(evts.count, 1)
        if case .recognized(let kind, let binding, let ids) = evts.first {
            XCTAssertEqual(kind, .twoFingerSwipeDown)
            XCTAssertEqual(binding.commandString, "LB")
            XCTAssertEqual(ids, [1, 2])
        } else {
            XCTFail("Expected recognized twoFingerSwipeDown")
        }

        // Further movement MUST NOT trigger a second time
        XCTAssertTrue(sm.handleTouchMoved(touchId: 1, location: CGPoint(x: 202, y: 210), timestamp: 1.18).isEmpty)
        XCTAssertTrue(sm.handleTouchMoved(touchId: 2, location: CGPoint(x: 252, y: 215), timestamp: 1.19).isEmpty)
    }

    func testThreeFingerGestureNotPrematurelyRecognizedAsTwoFinger() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerPress: GestureBinding(commandString: "OSCA", outputMode: .pulse),
            .threeFingerPress: GestureBinding(commandString: "OSCB", outputMode: .pulse),
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        // Fingers 1 and 2 arrive at t=1.00 and t=1.03
        XCTAssertTrue(sm.handleTouchBegan(touchId: 1, location: CGPoint(x: 200, y: 150), timestamp: 1.00).isEmpty)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 2, location: CGPoint(x: 245, y: 152), timestamp: 1.03).isEmpty)

        // At t=1.06 (< 100ms coarrival window), evaluating timeouts MUST NOT fire 2-finger press!
        XCTAssertTrue(sm.evaluateTimeouts(at: 1.06).isEmpty)

        // Finger 3 arrives at t=1.08 (within 100ms)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 3, location: CGPoint(x: 290, y: 148), timestamp: 1.08).isEmpty)

        // Confirm 3-finger press after press confirmation delay
        let evts = sm.evaluateTimeouts(at: 1.25)
        XCTAssertEqual(evts.count, 1)
        if case .recognized(let kind, let binding, let ids) = evts.first {
            XCTAssertEqual(kind, .threeFingerPress)
            XCTAssertEqual(binding.commandString, "OSCB")
            XCTAssertEqual(ids, [1, 2, 3])
        } else {
            XCTFail("Expected threeFingerPress, got \(evts)")
        }
    }

    func testPressAndSwipeDownPrefixConflictNeverFiresBoth() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerPress: GestureBinding(commandString: "OSCX", outputMode: .holdUntilGestureEnd),
            .twoFingerSwipeDown: GestureBinding(commandString: "OSCY", outputMode: .pulse),
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        // Case 1: User swipes down quickly -> fires ONLY swipe-down, never speculative press!
        XCTAssertTrue(sm.handleTouchBegan(touchId: 1, location: CGPoint(x: 300, y: 100), timestamp: 2.00).isEmpty)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 2, location: CGPoint(x: 350, y: 100), timestamp: 2.02).isEmpty)
        XCTAssertTrue(sm.handleTouchMoved(touchId: 1, location: CGPoint(x: 300, y: 155), timestamp: 2.08).isEmpty)
        let swipeEvts = sm.handleTouchMoved(touchId: 2, location: CGPoint(x: 350, y: 155), timestamp: 2.09)
        XCTAssertEqual(swipeEvts.count, 1)
        if case .recognized(let kind, _, _) = swipeEvts.first {
            XCTAssertEqual(kind, .twoFingerSwipeDown)
        } else {
            XCTFail("Expected twoFingerSwipeDown")
        }
        _ = sm.handleTouchEnded(touchId: 1, timestamp: 2.15)
        _ = sm.handleTouchEnded(touchId: 2, timestamp: 2.16)

        // Case 2: User holds stationary past pressConfirmDuration -> locks press; subsequent downward drag does NOT fire swipe!
        XCTAssertTrue(sm.handleTouchBegan(touchId: 3, location: CGPoint(x: 300, y: 100), timestamp: 3.00).isEmpty)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 4, location: CGPoint(x: 350, y: 100), timestamp: 3.01).isEmpty)
        let pressEvts = sm.evaluateTimeouts(at: 3.20)
        XCTAssertEqual(pressEvts.count, 1)
        if case .recognized(let kind, _, _) = pressEvts.first {
            XCTAssertEqual(kind, .twoFingerPress)
        } else {
            XCTFail("Expected twoFingerPress")
        }
        // Moving down after press confirmation must NOT trigger swipe-down
        XCTAssertTrue(sm.handleTouchMoved(touchId: 3, location: CGPoint(x: 300, y: 180), timestamp: 3.25).isEmpty)
        XCTAssertTrue(sm.handleTouchMoved(touchId: 4, location: CGPoint(x: 350, y: 180), timestamp: 3.26).isEmpty)
    }

    func testWideSpacedTouchesFailImmediatelyBackToDualJoysticks() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerPress: GestureBinding(commandString: "OSCA", outputMode: .pulse)
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        XCTAssertTrue(sm.handleTouchBegan(touchId: 1, location: CGPoint(x: 100, y: 250), timestamp: 1.00).isEmpty)
        // Second finger is 550pt away (opposite side of screen for right joystick) -> fails side-by-side immediately!
        let evts = sm.handleTouchBegan(touchId: 2, location: CGPoint(x: 650, y: 250), timestamp: 1.02)
        XCTAssertEqual(evts, [.failedToFallback(touchIds: [1, 2])])
        XCTAssertEqual(sm.phase, .idle)
    }

    func testCancellationEmitsGestureCancelledForCleanup() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerPress: GestureBinding(commandString: "RT", outputMode: .holdUntilGestureEnd)
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        _ = sm.handleTouchBegan(touchId: 1, location: CGPoint(x: 200, y: 200), timestamp: 1.00)
        _ = sm.handleTouchBegan(touchId: 2, location: CGPoint(x: 250, y: 200), timestamp: 1.01)
        let rec = sm.evaluateTimeouts(at: 1.20)
        XCTAssertEqual(rec.count, 1)

        let cancelEvts = sm.handleTouchCancelled(touchId: 1)
        XCTAssertEqual(cancelEvts, [.gestureCancelled(kind: .twoFingerPress, touchIds: [1, 2])])
        XCTAssertEqual(sm.phase, .idle)
    }

    func testSolitaryQuickTapEmitsSolitaryTapFallback() {
        let cfg = GestureMappingConfiguration(bindings: [
            .twoFingerSwipeDown: GestureBinding(commandString: "LB", outputMode: .pulse)
        ])
        let sm = MultiFingerGestureStateMachine(config: cfg, canvasBounds: canvas)

        let pt = CGPoint(x: 620, y: 200)
        XCTAssertTrue(sm.handleTouchBegan(touchId: 9, location: pt, timestamp: 4.00).isEmpty)
        let evts = sm.handleTouchEnded(touchId: 9, timestamp: 4.04)
        XCTAssertEqual(evts, [.solitaryTapFallback(touchId: 9, location: pt, beganTimestamp: 4.00)])
        XCTAssertEqual(sm.phase, .idle)
    }
}
