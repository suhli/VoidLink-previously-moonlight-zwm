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

    // MARK: - Virtual Gamepad Input Lifecycle, Rebinding & Delayed Cleanup Regressions

    private final class MockControllerSupportDelegate: NSObject, ControllerSupportDelegate {
        func gamepadPresenceChanged() {}
        func mousePresenceChanged() {}
        func mouseConnected() {}
        func keyboardConnected() {}
        func streamExitRequested() {}
        func controllerArrival(withPlayerIndex index: Int8) {}
    }

    private func makeTestProfile(name: String = "TestLifecycleProfile") -> OSCProfile {
        return OSCProfile(name: name, buttonStates: NSMutableArray(), isSelected: true)
    }

    private func makeTestStreamConfig(multiController: Bool = true) -> StreamConfiguration {
        let config = StreamConfiguration()
        config.multiController = multiController
        config.gamepadMask = 1
        return config
    }

    func testWidgetInputOwnerIdDistinguishesInstancesAndSessionGenerations() throws {
        let savedMapping = OnScreenWidgetView.mapping
        let savedEditMode = OnScreenWidgetView.editMode
        let savedSharedOSC = OnScreenControls.shared()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let delegate = MockControllerSupportDelegate()
        let cs1 = ControllerSupport(config: makeTestStreamConfig(), delegate: delegate)!
        let cs2 = ControllerSupport(config: makeTestStreamConfig(), delegate: delegate)!
        defer {
            VirtualInputStateManager.shared.releaseAllVirtualInputs()
            OnScreenWidgetView.mapping = savedMapping
            OnScreenWidgetView.editMode = savedEditMode
            OnScreenControls.setShared(savedSharedOSC)
            cs1.cleanup()
            cs2.cleanup()
        }

        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.mapping.removeAll()
        VirtualInputStateManager.shared.releaseAllVirtualInputs()

        let osc1 = OnScreenControls(view: hostView, controllerSup: cs1, streamConfig: makeTestStreamConfig())!
        let profile = makeTestProfile()
        let oldWidget = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: profile))
        oldWidget.sequence = 7
        hostView.addSubview(oldWidget)
        OnScreenWidgetView.mapping[7] = oldWidget

        // Simulate a layout reload / new stream session creating a replacement widget with the same sequence
        let osc2 = OnScreenControls(view: hostView, controllerSup: cs2, streamConfig: makeTestStreamConfig())!
        XCTAssertGreaterThan(osc2.sessionGeneration, osc1.sessionGeneration)

        let newWidget = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: profile))
        newWidget.sequence = 7
        hostView.addSubview(newWidget)
        OnScreenWidgetView.mapping[7] = newWidget

        XCTAssertNotEqual(oldWidget.widgetInstanceId, newWidget.widgetInstanceId)
        XCTAssertNotEqual(oldWidget.boundInputSessionGeneration, newWidget.boundInputSessionGeneration)
        XCTAssertNotEqual(oldWidget.widgetInputOwnerId, newWidget.widgetInputOwnerId)

        // Press A on the new widget; then tear down & release the old widget
        let keyA = LogicalInputKey.gamepadButton(0x1000)
        let newSource = InputSourceToken(kind: .normalTouch, ownerId: newWidget.widgetInputOwnerId)
        VirtualInputStateManager.shared.press(keyA, source: newSource)
        XCTAssertTrue(VirtualInputStateManager.shared.isPressed(keyA))

        oldWidget.releaseActiveStreamingInputState()
        oldWidget.removeFromSuperview()

        // The old widget's teardown must NEVER release the replacement widget's active input
        XCTAssertTrue(VirtualInputStateManager.shared.isPressed(keyA))
        XCTAssertEqual(VirtualInputStateManager.shared.ownerCount(for: keyA), 1)
    }

    func testOnScreenControlsRebindAndTeardownLifecycle() throws {
        let savedMapping = OnScreenWidgetView.mapping
        let savedEditMode = OnScreenWidgetView.editMode
        let savedSharedOSC = OnScreenControls.shared()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let delegate = MockControllerSupportDelegate()
        let cs1 = ControllerSupport(config: makeTestStreamConfig(), delegate: delegate)!
        let cs2 = ControllerSupport(config: makeTestStreamConfig(), delegate: delegate)!
        defer {
            VirtualInputStateManager.shared.releaseAllVirtualInputs()
            OnScreenWidgetView.mapping = savedMapping
            OnScreenWidgetView.editMode = savedEditMode
            OnScreenControls.setShared(savedSharedOSC)
            cs1.cleanup()
            cs2.cleanup()
        }

        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.mapping.removeAll()

        let osc1 = OnScreenControls(view: hostView, controllerSup: cs1, streamConfig: makeTestStreamConfig())!
        XCTAssertTrue(OnScreenControls.shared() === osc1)
        XCTAssertTrue(osc1.controllerSupport === cs1)
        XCTAssertNotNil(osc1.oscController)

        let profile = makeTestProfile()
        let widget = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCB", buttonLabel: "B", shape: "round", profile: profile))
        widget.sequence = 11
        hostView.addSubview(widget)
        OnScreenWidgetView.mapping[11] = widget
        XCTAssertTrue(widget.onScreenControls === osc1)
        XCTAssertEqual(widget.boundInputSessionGeneration, osc1.sessionGeneration)

        // An unbacked OnScreenControls (nil controllerSupport) must NOT clobber OnScreenControls.shared()
        let unbackedOSC = OnScreenControls(view: hostView, controllerSup: nil, streamConfig: nil)!
        XCTAssertTrue(OnScreenControls.shared() === osc1)
        XCTAssertNil(unbackedOSC.controllerSupport)

        // Recreating OnScreenControls on iPad resize/reload and rebinding updates existing widgets
        let osc2 = OnScreenControls(view: hostView, controllerSup: cs2, streamConfig: makeTestStreamConfig())!
        XCTAssertTrue(OnScreenControls.shared() === osc2)
        OnScreenWidgetView.rebindActiveOnScreenControls(osc2)
        XCTAssertTrue(widget.onScreenControls === osc2)
        XCTAssertEqual(widget.boundInputSessionGeneration, osc2.sessionGeneration)

        // Clearing stale osc1 must NOT clear active osc2; clearing osc2 clears shared cleanly
        OnScreenControls.clearSharedIf(matching: osc1)
        XCTAssertTrue(OnScreenControls.shared() === osc2)
        OnScreenControls.clearSharedIf(matching: osc2)
        XCTAssertNil(OnScreenControls.shared())
    }

    func testControllerSupportAutoEnablesOscMaskAndTracksArrivalFailure() throws {
        let delegate = MockControllerSupportDelegate()
        let config = makeTestStreamConfig(multiController: true)
        let cs = try XCTUnwrap(ControllerSupport(config: config, delegate: delegate))
        defer { cs.cleanup() }

        let oscController = try XCTUnwrap(cs.getOscController())
        // Simulate starting with OSC disabled (e.g. onscreenControls == Off / Floating Joystick / custom widgets only)
        cs.cleanup()
        XCTAssertFalse(cs.oscEnabled)
        XCTAssertEqual(cs.getActiveGamepadMask(), 0)
        XCTAssertFalse(oscController.reportedArrival)

        // Sending virtual controller input must auto-enable oscEnabled so activeGamepadMask includes bit 0.
        cs.setButtonFlag(oscController, flags: 0x1000)
        cs.updateFinished(oscController)

        XCTAssertTrue(cs.oscEnabled)
        XCTAssertNotEqual(cs.getActiveGamepadMask() & 1, 0)
        // Without an active Limelight connection, LiSendControllerArrivalEvent returns LI_ERR_UNSUPPORTED (-5501)
        // or a negative error code; reportedArrival must stay false so arrival is retried once connected.
        XCTAssertLessThan(cs.lastArrivalResult, 0)
        XCTAssertFalse(oscController.reportedArrival)

        // Cleanup must reset oscEnabled and reportedArrival for clean session teardown
        oscController.reportedArrival = true
        cs.cleanup()
        XCTAssertFalse(cs.oscEnabled)
        XCTAssertFalse(oscController.reportedArrival)
    }

    func testOldWidgetDelayedFoldCleanupDoesNotAffectReplacementWidget() throws {
        let savedMapping = OnScreenWidgetView.mapping
        let savedEditMode = OnScreenWidgetView.editMode
        let savedSharedOSC = OnScreenControls.shared()
        let savedFolderAnim = OnScreenWidgetView.enableFolderAnimation
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let delegate = MockControllerSupportDelegate()
        let cs = try XCTUnwrap(ControllerSupport(config: makeTestStreamConfig(), delegate: delegate))
        defer {
            VirtualInputStateManager.shared.releaseAllVirtualInputs()
            OnScreenWidgetView.mapping = savedMapping
            OnScreenWidgetView.editMode = savedEditMode
            OnScreenWidgetView.enableFolderAnimation = savedFolderAnim
            OnScreenControls.setShared(savedSharedOSC)
            cs.cleanup()
        }

        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.enableFolderAnimation = false
        OnScreenWidgetView.mapping.removeAll()
        VirtualInputStateManager.shared.releaseAllVirtualInputs()

        _ = OnScreenControls(view: hostView, controllerSup: cs, streamConfig: makeTestStreamConfig())
        let profile = makeTestProfile()

        let folder = try XCTUnwrap(OnScreenWidgetView(cmdString: "FOLDER", buttonLabel: "F", shape: "round", profile: profile))
        folder.sequence = 40
        folder.isFolder = true
        folder.folded = false
        folder.sequenceSet = [42]
        hostView.addSubview(folder)
        OnScreenWidgetView.mapping[40] = folder

        let oldChild = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: profile))
        oldChild.sequence = 42
        oldChild.parentSequence = 40
        hostView.addSubview(oldChild)
        OnScreenWidgetView.mapping[42] = oldChild

        // Enqueue asynchronous fold cleanup for oldChild
        OnScreenWidgetView.setCollection(folded: true, for: folder)

        // Before the queued main-queue block runs, simulate layout reload replacing widget 42
        oldChild.removeFromSuperview()
        let newChild = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: profile))
        newChild.sequence = 42
        newChild.isHidden = false
        newChild.isUserInteractionEnabled = true
        hostView.addSubview(newChild)
        OnScreenWidgetView.mapping[42] = newChild

        let keyA = LogicalInputKey.gamepadButton(0x1000)
        let newSource = InputSourceToken(kind: .normalTouch, ownerId: newChild.widgetInputOwnerId)
        VirtualInputStateManager.shared.press(keyA, source: newSource)

        // Drain the main queue so the queued fold block runs
        let exp = expectation(description: "Drain main queue fold cleanup")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        // Replacement widget must remain interactive, visible, and holding its pressed button
        XCTAssertTrue(newChild.isUserInteractionEnabled)
        XCTAssertFalse(newChild.isHidden)
        XCTAssertTrue(VirtualInputStateManager.shared.isPressed(keyA))
    }
}
