//
//  ButtonActivationTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for VirtualInputStateManager (multi-source ownership),
//  ButtonActivationTargetLayout, and ButtonActivationController.
//

import UIKit
import XCTest
@testable import VoidLink

private final class MockLogicalInputSink: LogicalInputSink {
    struct Event: Equatable {
        let desc: String
    }
    var events: [Event] = []
    var pressedButtons: Set<Int32> = []
    var leftTrigger: UInt8 = 0
    var rightTrigger: UInt8 = 0

    func setGamepadButton(_ flag: Int32, pressed: Bool) {
        events.append(Event(desc: "btn:\(flag):\(pressed ? "down" : "up")"))
        if pressed { pressedButtons.insert(flag) } else { pressedButtons.remove(flag) }
    }

    func setLeftTrigger(_ value: UInt8) {
        leftTrigger = value
        events.append(Event(desc: "lt:\(value)"))
    }

    func setRightTrigger(_ value: UInt8) {
        rightTrigger = value
        events.append(Event(desc: "rt:\(value)"))
    }

    func setKeyboardKey(_ keyCode: Int16, pressed: Bool) {
        events.append(Event(desc: "key:\(keyCode):\(pressed ? "down" : "up")"))
    }

    func setMouseButton(_ button: Int32, pressed: Bool) {
        events.append(Event(desc: "mouse:\(button):\(pressed ? "down" : "up")"))
    }
}

final class ButtonActivationTests: XCTestCase {
    func testMultiSourceReferenceCountingPreventsPrematureRelease() {
        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)

        let widgetA = InputSourceToken(kind: .normalTouch, ownerId: "widget:1")
        let widgetB = InputSourceToken(kind: .normalTouch, ownerId: "widget:2")
        let gesture = InputSourceToken(kind: .gestureMapping, ownerId: "gesture.twoFingerPress")
        let keyA = LogicalInputKey.gamepadButton(0x1000)

        manager.press(keyA, source: widgetA)
        manager.press(keyA, source: widgetB)
        manager.press(keyA, source: gesture)

        // Only 1 hardware DOWN event sent on 0->1 transition
        XCTAssertEqual(sink.events.count, 1)
        XCTAssertTrue(manager.isPressed(keyA))
        XCTAssertEqual(manager.ownerCount(for: keyA), 3)

        // Releasing widgetA and widgetB keeps keyA pressed because gesture still holds it
        manager.release(keyA, source: widgetA)
        manager.release(keyA, source: widgetB)
        XCTAssertTrue(manager.isPressed(keyA))
        XCTAssertEqual(sink.events.count, 1)

        // Releasing final owner emits UP event
        manager.release(keyA, source: gesture)
        XCTAssertFalse(manager.isPressed(keyA))
        XCTAssertEqual(sink.events.count, 2)
        XCTAssertEqual(sink.events.last?.desc, "btn:4096:up")
    }

    func testAtomicLockTransferEmitsNoReleaseGap() {
        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)

        let normal = InputSourceToken(kind: .normalTouch, ownerId: "widget:7")
        let locked = InputSourceToken(kind: .longPressLock, ownerId: "widget:7")
        let key = LogicalInputKey.gamepadButton(0x2000)

        manager.press(key, source: normal)
        manager.transferOwnership(of: key, from: normal, to: locked)

        // Strictly ONE event (down), ZERO up/re-down gap!
        XCTAssertEqual(sink.events.map(\.desc), ["btn:8192:down"])
        XCTAssertTrue(manager.isPressed(key))

        // Releasing normal touch does nothing now; releasing lock releases key
        manager.release(key, source: normal)
        XCTAssertTrue(manager.isPressed(key))
        manager.release(key, source: locked)
        XCTAssertFalse(manager.isPressed(key))
        XCTAssertEqual(sink.events.map(\.desc), ["btn:8192:down", "btn:8192:up"])
    }

    func testAnalogTriggerMaxAggregationAcrossSources() {
        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)

        let analogPad = InputSourceToken(kind: .normalTouch, ownerId: "ltpad")
        let gesture = InputSourceToken(kind: .gestureMapping, ownerId: "gesture.swipe")

        manager.setAnalogTrigger(120, isLeft: true, source: analogPad)
        XCTAssertEqual(sink.leftTrigger, 120)

        manager.press(.leftTrigger, source: gesture)
        XCTAssertEqual(sink.leftTrigger, 255)

        manager.release(.leftTrigger, source: gesture)
        XCTAssertEqual(sink.leftTrigger, 120)

        manager.setAnalogTrigger(0, isLeft: true, source: analogPad)
        XCTAssertEqual(sink.leftTrigger, 0)
    }

    func testLongPressLockAndUnlockConsumesUnlockTapWithoutExtraPress() {
        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)
        let controller = ButtonActivationController(
            ownerId: "widget:10",
            hostWidget: nil,
            config: ButtonActivationConfig(longPressLockEnabled: true, continuousAutoTapEnabled: true),
            inputState: manager
        )
        let key = LogicalInputKey.gamepadButton(0x1000)

        // Press down -> drag to lock target -> release into lock
        let consumed1 = controller.handleTouchBegan(touch: nil, keys: [key], containerView: nil)
        XCTAssertFalse(consumed1)
        controller.simulateLongPressTargetDrop(keys: [key], target: .lock)
        XCTAssertEqual(controller.activeMode, .locked)
        XCTAssertEqual(sink.events.map(\.desc), ["btn:4096:down"])

        // Next tap immediately unlocks and consumes the tap without sending another press
        let consumed2 = controller.handleTouchBegan(touch: nil, keys: [key], containerView: nil)
        XCTAssertTrue(consumed2)
        XCTAssertEqual(controller.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))
        XCTAssertEqual(sink.events.map(\.desc), ["btn:4096:down", "btn:4096:up"])
    }

    func testDualTargetPlacementKeepsBothInsideSafeBoundsWithSeparation() {
        let container = CGRect(x: 0, y: 0, width: 844, height: 390)
        let safe = UIEdgeInsets(top: 12, left: 44, bottom: 20, right: 44)
        let widgetFrame = CGRect(x: 720, y: 20, width: 60, height: 60)

        let targets = ButtonActivationTargetLayout.computeTargets(
            for: widgetFrame,
            in: container,
            safeAreaInsets: safe,
            lockEnabled: true,
            autoTapEnabled: true
        )
        XCTAssertEqual(targets.count, 2)
        let dist = hypot(targets[0].center.x - targets[1].center.x, targets[0].center.y - targets[1].center.y)
        XCTAssertGreaterThanOrEqual(dist, 44)
        for t in targets {
            XCTAssertGreaterThanOrEqual(t.center.x, safe.left)
            XCTAssertLessThanOrEqual(t.center.x, container.width - safe.right)
            XCTAssertGreaterThanOrEqual(t.center.y, safe.top)
            XCTAssertLessThanOrEqual(t.center.y, container.height - safe.bottom)
        }
    }
}
