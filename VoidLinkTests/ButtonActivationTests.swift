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

    // MARK: - End-to-End Gamepad Mask, Launch/Resume URL & Startup Arrival Matrix Tests

    private func encodeButtonState(name: String, widgetType: OnScreenWidgetType, isHidden: Bool = false) throws -> Data {
        let state = OnScreenButtonState()
        state.name = name
        state.alias = name
        state.widgetType = UInt8(widgetType.rawValue)
        state.isHidden = isHidden
        return try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
    }

    func testUnifiedGamepadMaskMatrixCoversIPadCustomFloatingGesturePureTouchAndMultiController() throws {
        // 1. Custom profile with virtual gamepad stick + button (iPad default TouchModeNative + multiController=YES + Magic Keyboard attached)
        let gamepadStates = NSMutableArray(array: [
            try encodeButtonState(name: "LSPAD", widgetType: .CustomOnScreenWidget),
            try encodeButtonState(name: "OSCA", widgetType: .CustomOnScreenWidget),
        ])
        let ipadGamepadProfile = OSCProfile(name: "iPadGamepad", buttonStates: gamepadStates, isSelected: true)
        ipadGamepadProfile.touchMode = Int32(TouchMode.native.rawValue)

        let ipadRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_PS),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.custom.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: ipadGamepadProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: true,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertTrue(ipadRes.virtualGamepadEnabled)
        XCTAssertEqual(ipadRes.gamepadMask, 0x1)
        XCTAssertEqual(ipadRes.virtualPlayerIndex, 0)
        XCTAssertTrue(ipadRes.virtualEnableReasons.contains("custom_widgets"))

        // iPhone with identical profile/settings produces identical mask (device parity)
        let iphoneRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_PS),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.custom.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: ipadGamepadProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPhone"
        )
        XCTAssertEqual(iphoneRes.gamepadMask, ipadRes.gamepadMask)
        XCTAssertEqual(iphoneRes.virtualGamepadEnabled, ipadRes.virtualGamepadEnabled)

        // 2. Floating Joystick enabled even when OSC level is Off and TouchMode is Absolute
        let floatingProfile = makeTestProfile(name: "FloatingOnly")
        floatingProfile.touchMode = Int32(TouchMode.absolute.rawValue)
        floatingProfile.floatingJoystickEnabled = true
        floatingProfile.floatingLeftJoystickEnabled = true
        floatingProfile.floatingRightJoystickEnabled = false
        let floatingRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.off.rawValue,
            settingsTouchMode: Int32(TouchMode.absolute.rawValue),
            profile: floatingProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: true,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertTrue(floatingRes.virtualGamepadEnabled)
        XCTAssertEqual(floatingRes.gamepadMask, 0x1)
        XCTAssertTrue(floatingRes.virtualEnableReasons.contains("floating_joystick"))

        // 3. Gesture Mapping bound to gamepad button with OSC Off
        let gestureProfile = makeTestProfile(name: "GestureGamepad")
        var gestureConfig = GestureMappingConfiguration()
        gestureConfig.bindings[.twoFingerPress] = GestureBinding(commandString: "OSCA", outputMode: .pulse)
        gestureConfig.apply(to: gestureProfile)
        let gestureRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.off.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: gestureProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertTrue(gestureRes.virtualGamepadEnabled)
        XCTAssertEqual(gestureRes.gamepadMask, 0x1)
        XCTAssertTrue(gestureRes.virtualEnableReasons.contains("gesture_gamepad"))

        // 4. Pure Touch / Keyboard+Mouse profile MUST keep gamepadMask == 0 (never blindly forced to 1)
        let kbMouseStates = NSMutableArray(array: [
            try encodeButtonState(name: "MOUSEPAD", widgetType: .CustomOnScreenWidget),
            try encodeButtonState(name: "SPACE", widgetType: .CustomOnScreenWidget),
            try encodeButtonState(name: "SETTINGS", widgetType: .CustomOnScreenWidget),
        ])
        let pureTouchProfile = OSCProfile(name: "PureTouchKBM", buttonStates: kbMouseStates, isSelected: true)
        pureTouchProfile.touchMode = Int32(TouchMode.native.rawValue)
        let pureTouchRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.custom.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: pureTouchProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: true,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertFalse(pureTouchRes.virtualGamepadEnabled)
        XCTAssertEqual(pureTouchRes.gamepadMask, 0x0)
        XCTAssertEqual(pureTouchRes.virtualEnableReasons, "none")

        // 5. Embedded Default layout inherits virtual gamepad controls from Default profile
        let childProfile = makeTestProfile(name: "ChildEmbedded")
        childProfile.embedWithDefaultLayout = true
        let embeddedRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.custom.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: childProfile,
            defaultProfile: ipadGamepadProfile,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertTrue(embeddedRes.virtualGamepadEnabled)
        XCTAssertEqual(embeddedRes.gamepadMask, 0x1)

        // 6. Multi-controller with physical controller + "Both" emulation (LI_CTYPE_UNKNOWN -> physical starts at index 1)
        let bothModeRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_UNKNOWN),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.custom.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: ipadGamepadProfile,
            defaultProfile: nil,
            physicalGamepadCount: 1,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertTrue(bothModeRes.virtualGamepadEnabled)
        XCTAssertEqual(bothModeRes.physicalGamepadMask, 0x2)
        XCTAssertEqual(bothModeRes.gamepadMask, 0x3)

        // 7. Physical controller only (pure touch) -> mask reflects only physical controller 0
        let physicalOnlyRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: true,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.off.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: pureTouchProfile,
            defaultProfile: nil,
            physicalGamepadCount: 1,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertFalse(physicalOnlyRes.virtualGamepadEnabled)
        XCTAssertEqual(physicalOnlyRes.physicalGamepadMask, 0x1)
        XCTAssertEqual(physicalOnlyRes.gamepadMask, 0x1)

        // 8. Non-multi-controller persistence mode reports mask 0x1 even in pure touch
        let singleCtrlRes = ControllerSupport.resolveGamepadConfiguration(
            withMultiController: false,
            emulatedControllerType: Int32(LI_CTYPE_XBOX),
            gyroMode: Int32(GyroMode.off.rawValue),
            oscLevel: OnScreenControlsLevel.off.rawValue,
            settingsTouchMode: Int32(TouchMode.native.rawValue),
            profile: pureTouchProfile,
            defaultProfile: nil,
            physicalGamepadCount: 0,
            hasKeyboardOrMouse: false,
            isTVOS: false,
            deviceIdiom: "iPad"
        )
        XCTAssertFalse(singleCtrlRes.virtualGamepadEnabled)
        XCTAssertEqual(singleCtrlRes.gamepadMask, 0x1)
    }

    func testProactiveStartupArrivalDoesNotSimulateAButtonAndResetsOnReconnect() throws {
        let delegate = MockControllerSupportDelegate()
        let config = makeTestStreamConfig(multiController: true)
        let cs = try XCTUnwrap(ControllerSupport(config: config, delegate: delegate))
        defer { cs.cleanup() }

        let oscController = try XCTUnwrap(cs.getOscController())
        XCTAssertFalse(cs.connectionEstablishedFlag)
        XCTAssertEqual(oscController.lastButtonFlags, 0)

        // Ensure virtual gamepad is enabled for startup test (e.g. default profile)
        if !cs.oscEnabled {
            cs.setButtonFlag(oscController, flags: 0)
            cs.updateFinished(oscController)
        }
        XCTAssertTrue(cs.oscEnabled)

        // Startup arrival must invoke LiSendControllerArrivalEvent proactively without pressing A_FLAG
        cs.connectionEstablished()
        XCTAssertTrue(cs.connectionEstablishedFlag)
        XCTAssertLessThan(cs.lastArrivalResult, 0) // -2 offline, proves LiSendControllerArrivalEvent was called
        XCTAssertEqual(oscController.lastButtonFlags, 0) // Zero synthetic A-button press!

        // Disconnect / cleanup must reset connectionEstablishedFlag, oscEnabled, and reportedArrival for clean reconnect
        oscController.reportedArrival = true
        cs.cleanup()
        XCTAssertFalse(cs.connectionEstablishedFlag)
        XCTAssertFalse(cs.oscEnabled)
        XCTAssertFalse(oscController.reportedArrival)
    }

    func testHttpManagerLaunchAndResumeRequestsEncodeGamepadMaskConsistently() throws {
        let hMan = try XCTUnwrap(HttpManager(address: "192.168.1.10", httpsPort: 47984, serverCert: Data()))
        let config = makeTestStreamConfig(multiController: true)
        config.appID = "12345"
        config.width = 1920
        config.height = 1080
        config.frameRate = 60
        config.riKey = Data(repeating: 0xAB, count: 16)
        config.riKeyId = 42
        config.appVersion = "7.1.431.-1"

        // Cold launch with virtual gamepad mask = 1
        config.gamepadMask = 1
        let launchReq = try XCTUnwrap(hMan.newLaunchOrResumeRequest("launch", config: config))
        let launchQuery = try XCTUnwrap(launchReq.url?.query)
        XCTAssertTrue(launchQuery.contains("remoteControllersBitmap=1"))
        XCTAssertTrue(launchQuery.contains("gcmap=1"))
        XCTAssertTrue(launchQuery.contains("gcpersist=0"))

        // Resume with virtual + physical mask = 3
        config.gamepadMask = 3
        let resumeReq = try XCTUnwrap(hMan.newLaunchOrResumeRequest("resume", config: config))
        let resumeQuery = try XCTUnwrap(resumeReq.url?.query)
        XCTAssertTrue(resumeQuery.contains("remoteControllersBitmap=3"))
        XCTAssertTrue(resumeQuery.contains("gcmap=3"))

        // Pure touch launch with mask = 0
        config.gamepadMask = 0
        let pureTouchReq = try XCTUnwrap(hMan.newLaunchOrResumeRequest("launch", config: config))
        let pureTouchQuery = try XCTUnwrap(pureTouchReq.url?.query)
        XCTAssertTrue(pureTouchQuery.contains("remoteControllersBitmap=0"))
        XCTAssertTrue(pureTouchQuery.contains("gcmap=0"))
    }

    // MARK: - Thread-Safe Lifecycle Registry & Deterministic Delayed Combo Input Tests

    private func makeIsolatedDelayedInputHarness(
        initialSessionGen: UInt64 = 1
    ) -> (
        sessionGenBox: UnsafeMutablePointer<UInt64>,
        sink: MockLogicalInputSink,
        inputState: VirtualInputStateManager,
        registry: WidgetInputLifecycleRegistry,
        scheduler: ManualWidgetTaskScheduler,
        coordinator: WidgetDelayedInputCoordinator
    ) {
        let sessionGenBox = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        sessionGenBox.initialize(to: initialSessionGen)
        let sink = MockLogicalInputSink()
        let inputState = VirtualInputStateManager(sink: sink)
        let registry = WidgetInputLifecycleRegistry(sessionGenerationProvider: { sessionGenBox.pointee })
        let scheduler = ManualWidgetTaskScheduler()
        let coordinator = WidgetDelayedInputCoordinator(
            registry: registry,
            inputState: inputState,
            scheduler: scheduler
        )
        return (sessionGenBox, sink, inputState, registry, scheduler, coordinator)
    }

    func testStickReleaseDelayedClearCancelledOnImmediateLayoutSwitch() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 10)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 101, sequence: 1, sessionGeneration: 10, isAttached: true, isInteractive: true)
        let opGen = h.registry.currentOperationGeneration(forWidget: 101)
        let oldCtx = WidgetInputContext(sessionGeneration: 10, widgetInstanceId: 101, sequence: 1, operationGeneration: opGen)

        var clearInvocations = 0
        h.coordinator.scheduleGuardedAction(after: 0.008, context: oldCtx) {
            clearInvocations += 1
        }

        // Immediately switch layout (clears old mapping and registers new stick at sequence 1)
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 101, sessionGeneration: 10)
        h.registry.clearAllWidgets()
        h.registry.registerWidget(instanceId: 202, sequence: 1, sessionGeneration: 10, isAttached: true, isInteractive: true)

        h.scheduler.advance(by: 0.05)
        XCTAssertEqual(clearInvocations, 0, "Stale stick release clear must never fire after layout switch")
    }

    func testDpadDelayedCleanupDoesNotReleaseReplacementWidgetSameSequence() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 3)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 10, sequence: 5, sessionGeneration: 3, isAttached: true, isInteractive: true)
        let oldCtx = WidgetInputContext(
            sessionGeneration: 3,
            widgetInstanceId: 10,
            sequence: 5,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 10)
        )
        let upKey = LogicalInputKey.gamepadButton(Int32(UP_FLAG))
        h.inputState.press(upKey, source: oldCtx.inputSourceToken)

        // Schedule delayed DPAD release for old widget
        h.coordinator.scheduleGuardedAction(after: 0.01, context: oldCtx) {
            h.inputState.release(upKey, source: oldCtx.inputSourceToken)
        }

        // Replace widget at same sequence 5 and hold UP on new widget before delayed release fires
        let replacedId = h.registry.registerWidget(instanceId: 20, sequence: 5, sessionGeneration: 3, isAttached: true, isInteractive: true)
        XCTAssertEqual(replacedId, 10)
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 10, sessionGeneration: 3)

        let newCtx = WidgetInputContext(
            sessionGeneration: 3,
            widgetInstanceId: 20,
            sequence: 5,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 20)
        )
        h.inputState.press(upKey, source: newCtx.inputSourceToken)

        h.scheduler.advance(by: 0.05)
        XCTAssertTrue(h.inputState.isPressed(upKey), "Old DPAD cleanup must never release replacement widget's held UP button")
        XCTAssertEqual(h.inputState.ownerCount(for: upKey), 1)
    }

    func testClearedMappingAndRemovedWidgetWithoutReplacementRejectStaleCallbacks() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 7)
        defer { h.sessionGenBox.deallocate() }

        // Case 1: mapping removed for sequence 9 with NO replacement widget created
        h.registry.registerWidget(instanceId: 50, sequence: 9, sessionGeneration: 7, isAttached: true, isInteractive: true)
        let ctx1 = WidgetInputContext(
            sessionGeneration: 7,
            widgetInstanceId: 50,
            sequence: 9,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 50)
        )
        XCTAssertTrue(h.registry.isValid(context: ctx1))

        var fired = 0
        h.coordinator.scheduleGuardedAction(after: 0.02, context: ctx1) { fired += 1 }
        _ = h.registry.removeSequence(9)
        XCTAssertFalse(h.registry.isValid(context: ctx1), "Unmapped widget must NOT validate as active")
        h.scheduler.advance(by: 0.05)
        XCTAssertEqual(fired, 0)

        // Case 2: entire mapping cleared
        h.registry.registerWidget(instanceId: 51, sequence: 12, sessionGeneration: 7, isAttached: true, isInteractive: true)
        let ctx2 = WidgetInputContext(
            sessionGeneration: 7,
            widgetInstanceId: 51,
            sequence: 12,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 51)
        )
        h.coordinator.scheduleGuardedAction(after: 0.02, context: ctx2) { fired += 1 }
        h.registry.clearAllWidgets()
        XCTAssertFalse(h.registry.isValid(context: ctx2))
        h.scheduler.advance(by: 0.05)
        XCTAssertEqual(fired, 0)
    }

    func testInvalidatedWidgetNeverAutoRebindsToNewSessionOnScreenControls() throws {
        let savedMapping = OnScreenWidgetView.mapping
        let savedEditMode = OnScreenWidgetView.editMode
        let savedSharedOSC = OnScreenControls.shared()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let delegate = MockControllerSupportDelegate()
        let cs1 = try XCTUnwrap(ControllerSupport(config: makeTestStreamConfig(), delegate: delegate))
        let cs2 = try XCTUnwrap(ControllerSupport(config: makeTestStreamConfig(), delegate: delegate))
        defer {
            VirtualInputStateManager.shared.releaseAllVirtualInputs()
            OnScreenWidgetView.clearMappings()
            OnScreenWidgetView.mapping = savedMapping
            OnScreenWidgetView.editMode = savedEditMode
            OnScreenControls.setShared(savedSharedOSC)
            cs1.cleanup()
            cs2.cleanup()
        }

        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.clearMappings()

        let osc1 = try XCTUnwrap(OnScreenControls(view: hostView, controllerSup: cs1, streamConfig: makeTestStreamConfig()))
        let profile = makeTestProfile()
        let oldWidget = try XCTUnwrap(OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: profile))
        oldWidget.sequence = 3
        hostView.addSubview(oldWidget)
        OnScreenWidgetView.set(widget: oldWidget, for: 3)
        XCTAssertEqual(oldWidget.boundInputSessionGeneration, osc1.sessionGeneration)

        // Detach old widget and tear down session 1 -> start session 2
        OnScreenWidgetView.removeWidgetFromMappings(key: 3)
        oldWidget.removeFromSuperview()
        OnScreenControls.clearSharedIf(matching: osc1)

        let osc2 = try XCTUnwrap(OnScreenControls(view: hostView, controllerSup: cs2, streamConfig: makeTestStreamConfig()))
        XCTAssertGreaterThan(osc2.sessionGeneration, osc1.sessionGeneration)

        // Rebind active widgets (oldWidget is no longer mapped/attached)
        OnScreenWidgetView.rebindActiveOnScreenControls(osc2)
        XCTAssertEqual(oldWidget.boundInputSessionGeneration, osc1.sessionGeneration, "Invalidated widget must not rebind to session 2")
        XCTAssertNil(WidgetInputLifecycleRegistry.shared.activeInstanceId(forSequence: 3))
    }

    func testConcurrentRegistryMutationsAndValidityChecksAreThreadSafe() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        let group = DispatchGroup()
        let writerQueue = DispatchQueue(label: "test.registry.writer")
        let readerQueue = DispatchQueue(label: "test.registry.reader", attributes: .concurrent)

        group.enter()
        writerQueue.async {
            for i in 1...400 {
                let seq = Int16(i % 12)
                let id = UInt64(i)
                h.registry.registerWidget(instanceId: id, sequence: seq, sessionGeneration: 1, isAttached: true, isInteractive: true)
                if i % 15 == 0 {
                    h.registry.clearAllWidgets()
                } else if i % 5 == 0 {
                    _ = h.registry.removeSequence(seq)
                }
            }
            group.leave()
        }

        for r in 0..<4 {
            group.enter()
            readerQueue.async {
                for i in 1...400 {
                    let ctx = WidgetInputContext(
                        sessionGeneration: 1,
                        widgetInstanceId: UInt64(i),
                        sequence: Int16((i + r) % 12),
                        operationGeneration: 1
                    )
                    _ = h.registry.isValid(context: ctx, requireMatchingOperationGeneration: false)
                    _ = h.registry.performIfValid(context: ctx, requireMatchingOperationGeneration: false) {}
                }
                group.leave()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
    }

    func testAfterReleaseDelayed1SecondActionCancelledOnLayoutSwitch() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 77, sequence: 2, sessionGeneration: 1, isAttached: true, isInteractive: true)
        let ctx = WidgetInputContext(
            sessionGeneration: 1,
            widgetInstanceId: 77,
            sequence: 2,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 77),
            sourceKind: .comboWidget
        )

        // Release action: wait 1000ms, then press OSCA for 50ms
        h.coordinator.scheduleAfterRelease(commands: ["1000MS", "OSCA.50MS"], context: ctx)
        h.scheduler.advance(by: 0.4)
        XCTAssertTrue(h.sink.events.isEmpty)

        // Layout switch occurs at t=0.4s before the 1s delayed press fires
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 77, sessionGeneration: 1)
        h.registry.clearAllWidgets()

        h.scheduler.advance(by: 1.0)
        XCTAssertTrue(h.sink.events.isEmpty, "Cancelled after-release action must never press OSCA after layout switch")
        XCTAssertTrue(h.sink.pressedButtons.isEmpty)
    }

    func testComboMidSequenceWidgetDeletionCancelsRemainingAndReleasesPressedWithoutStuckKeys() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 88, sequence: 4, sessionGeneration: 1, isAttached: true, isInteractive: true)
        let ctx = WidgetInputContext(
            sessionGeneration: 1,
            widgetInstanceId: 88,
            sequence: 4,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 88),
            sourceKind: .comboWidget
        )

        // OSCA immediately, wait 100ms, OSCB, wait 100ms, OSCX (uniform 100MS interval)
        h.coordinator.scheduleComboDown(commands: ["OSCA", "OSCB", "OSCX", "100MS"], context: ctx)
        let keyA = LogicalInputKey.gamepadButton(Int32(A_FLAG))
        let keyB = LogicalInputKey.gamepadButton(Int32(B_FLAG))
        let keyX = LogicalInputKey.gamepadButton(Int32(X_FLAG))

        // At t=0: OSCA pressed
        XCTAssertTrue(h.inputState.isPressed(keyA))
        XCTAssertFalse(h.inputState.isPressed(keyB))

        // At t=0.10s: OSCB pressed
        h.scheduler.advance(by: 0.10)
        XCTAssertTrue(h.inputState.isPressed(keyA))
        XCTAssertTrue(h.inputState.isPressed(keyB))
        XCTAssertFalse(h.inputState.isPressed(keyX))

        // At t=0.12s: widget deleted mid-combo!
        h.registry.unregisterWidget(instanceId: 88, sequence: 4)
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 88, sessionGeneration: 1)

        // Already pressed keys (A, B) MUST be released immediately (no stuck keys!)
        XCTAssertFalse(h.inputState.isPressed(keyA))
        XCTAssertFalse(h.inputState.isPressed(keyB))

        // Advance past remaining 100ms -> OSCX MUST NEVER be pressed!
        h.scheduler.advance(by: 0.5)
        XCTAssertFalse(h.inputState.isPressed(keyX))
        let xEvents = h.sink.events.filter { $0.desc.contains("btn:\(X_FLAG):") }
        XCTAssertTrue(xEvents.isEmpty, "Cancelled combo must not emit future key presses")
        XCTAssertTrue(h.sink.pressedButtons.isEmpty)
    }

    func testPressThenOscRebindBeforeReleaseLeavesNoStuckKeysAndPreservesNewSession() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 99, sequence: 6, sessionGeneration: 1, isAttached: true, isInteractive: true)
        let pressCtx = WidgetInputContext(
            sessionGeneration: 1,
            widgetInstanceId: 99,
            sequence: 6,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 99),
            sourceKind: .normalTouch
        )

        let keyA = LogicalInputKey.gamepadButton(Int32(A_FLAG))
        h.coordinator.scheduleComboDown(commands: ["OSCA"], context: pressCtx)
        XCTAssertTrue(h.inputState.isPressed(keyA))

        // Simulate OSC rebind (session gen 1 -> 2): cancels/releases old generation holds before bumping gen
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 99, sessionGeneration: 1)
        h.sessionGenBox.pointee = 2
        let prevGen = h.registry.rebindWidget(instanceId: 99, sequence: 6, toSessionGeneration: 2)
        XCTAssertEqual(prevGen, 1)
        XCTAssertFalse(h.inputState.isPressed(keyA), "Press held before OSC rebind must be released cleanly")

        // New press on gen 2
        let pressCtxGen2 = WidgetInputContext(
            sessionGeneration: 2,
            widgetInstanceId: 99,
            sequence: 6,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 99),
            sourceKind: .normalTouch
        )
        h.coordinator.scheduleComboDown(commands: ["OSCA"], context: pressCtxGen2)
        XCTAssertTrue(h.inputState.isPressed(keyA))

        // Late release using OLD gen-1 pressCtx MUST NOT release gen-2 hold!
        h.coordinator.scheduleComboUp(commands: ["OSCA"], context: pressCtx)
        h.scheduler.advance(by: 0.1)
        XCTAssertTrue(h.inputState.isPressed(keyA), "Stale gen-1 release must not release gen-2 press")

        // Proper gen-2 release releases cleanly
        h.coordinator.scheduleComboUp(commands: ["OSCA"], context: pressCtxGen2)
        h.scheduler.advance(by: 0.1)
        XCTAssertFalse(h.inputState.isPressed(keyA))
    }

    func testDelayedComboDuringDisconnectAndImmediateReconnectDoesNotPolluteNewSession() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 5)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 301, sequence: 1, sessionGeneration: 5, isAttached: true, isInteractive: true)
        let oldCtx = WidgetInputContext(
            sessionGeneration: 5,
            widgetInstanceId: 301,
            sequence: 1,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 301),
            sourceKind: .comboWidget
        )

        h.coordinator.scheduleAfterRelease(commands: ["50MS", "OSCB.80MS"], context: oldCtx)

        // Disconnect session 5 and immediately reconnect session 6 with a new widget at sequence 1
        h.coordinator.cancelAllPendingTasks(releaseActiveSessionInputs: true)
        h.registry.clearAllWidgets()
        h.sessionGenBox.pointee = 6
        h.registry.registerWidget(instanceId: 302, sequence: 1, sessionGeneration: 6, isAttached: true, isInteractive: true)
        let newCtx = WidgetInputContext(
            sessionGeneration: 6,
            widgetInstanceId: 302,
            sequence: 1,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 302),
            sourceKind: .normalTouch
        )
        let keyB = LogicalInputKey.gamepadButton(Int32(B_FLAG))
        h.coordinator.scheduleComboDown(commands: ["OSCB"], context: newCtx)
        let eventsAfterNewPress = h.sink.events

        // Advance past old after-release press & release timestamps
        h.scheduler.advance(by: 0.5)
        XCTAssertEqual(h.sink.events, eventsAfterNewPress, "Old session delayed task must not press or release in new session")
        XCTAssertTrue(h.inputState.isPressed(keyB))
    }

    func testOldAndNewWidgetSharingSameLogicalKeyRespectsMultiSourceRefCount() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 401, sequence: 1, sessionGeneration: 1, isAttached: true, isInteractive: true)
        h.registry.registerWidget(instanceId: 402, sequence: 2, sessionGeneration: 1, isAttached: true, isInteractive: true)
        let ctx1 = WidgetInputContext(sessionGeneration: 1, widgetInstanceId: 401, sequence: 1, operationGeneration: h.registry.currentOperationGeneration(forWidget: 401))
        let ctx2 = WidgetInputContext(sessionGeneration: 1, widgetInstanceId: 402, sequence: 2, operationGeneration: h.registry.currentOperationGeneration(forWidget: 402))
        let keyA = LogicalInputKey.gamepadButton(Int32(A_FLAG))

        h.coordinator.scheduleComboDown(commands: ["OSCA"], context: ctx1)
        h.coordinator.scheduleComboDown(commands: ["OSCA"], context: ctx2)
        XCTAssertEqual(h.inputState.ownerCount(for: keyA), 2)

        // Cancel & delete widget 401 -> widget 402 MUST remain holding OSCA with zero UP event
        h.registry.unregisterWidget(instanceId: 401, sequence: 1)
        h.coordinator.cancelAndRelease(forWidgetInstanceId: 401, sessionGeneration: 1)
        XCTAssertTrue(h.inputState.isPressed(keyA))
        XCTAssertEqual(h.inputState.ownerCount(for: keyA), 1)
        XCTAssertEqual(h.sink.events.map(\.desc), ["btn:\(A_FLAG):down"])

        // Releasing widget 402 emits the single UP event
        h.coordinator.scheduleComboUp(commands: ["OSCA"], context: ctx2)
        XCTAssertFalse(h.inputState.isPressed(keyA))
        XCTAssertEqual(h.sink.events.map(\.desc), ["btn:\(A_FLAG):down", "btn:\(A_FLAG):up"])
    }

    func testRapidConsecutiveTriggersOnSameWidgetPreserveOrderAndDoNotPrematurelyRelease() {
        let h = makeIsolatedDelayedInputHarness(initialSessionGen: 1)
        defer { h.sessionGenBox.deallocate() }

        h.registry.registerWidget(instanceId: 501, sequence: 8, sessionGeneration: 1, isAttached: true, isInteractive: true)
        let ctx = WidgetInputContext(
            sessionGeneration: 1,
            widgetInstanceId: 501,
            sequence: 8,
            operationGeneration: h.registry.currentOperationGeneration(forWidget: 501),
            sourceKind: .comboWidget
        )
        let keyA = LogicalInputKey.gamepadButton(Int32(A_FLAG))

        // Trigger 1 at t=0: hold OSCA for 60ms
        h.coordinator.scheduleAfterRelease(commands: ["OSCA.60MS"], context: ctx)
        h.scheduler.advance(by: 0.0)
        XCTAssertTrue(h.inputState.isPressed(keyA))
        XCTAssertEqual(h.inputState.ownerCount(for: keyA), 1)

        // Trigger 2 at t=30ms: hold OSCA for 60ms (ends at t=90ms)
        h.scheduler.advance(by: 0.03)
        h.coordinator.scheduleAfterRelease(commands: ["OSCA.60MS"], context: ctx)
        h.scheduler.advance(by: 0.0)
        XCTAssertEqual(h.inputState.ownerCount(for: keyA), 2)

        // At t=60ms: Trigger 1 releases its own token; Trigger 2 STILL holds OSCA!
        h.scheduler.advance(by: 0.03)
        XCTAssertTrue(h.inputState.isPressed(keyA))
        XCTAssertEqual(h.inputState.ownerCount(for: keyA), 1)
        XCTAssertEqual(h.sink.events.map(\.desc), ["btn:\(A_FLAG):down"])

        // At t=90ms: Trigger 2 releases -> single balanced UP event!
        h.scheduler.advance(by: 0.03)
        XCTAssertFalse(h.inputState.isPressed(keyA))
        XCTAssertEqual(h.sink.events.map(\.desc), ["btn:\(A_FLAG):down", "btn:\(A_FLAG):up"])
    }

    func testLongPressLockAndAutoTapTerminateOnLayoutSwitch() throws {
        let savedMapping = OnScreenWidgetView.mapping
        let savedEditMode = OnScreenWidgetView.editMode
        let savedSharedOSC = OnScreenControls.shared()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let delegate = MockControllerSupportDelegate()
        let cs = try XCTUnwrap(ControllerSupport(config: makeTestStreamConfig(), delegate: delegate))
        defer {
            VirtualInputStateManager.shared.releaseAllVirtualInputs()
            OnScreenWidgetView.clearMappings()
            OnScreenWidgetView.mapping = savedMapping
            OnScreenWidgetView.editMode = savedEditMode
            OnScreenControls.setShared(savedSharedOSC)
            cs.cleanup()
        }

        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.clearMappings()
        _ = OnScreenControls(view: hostView, controllerSup: cs, streamConfig: makeTestStreamConfig())

        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)
        var layoutActive = true
        let ctrl = ButtonActivationController(
            ownerId: "widget:g1:i700:s1",
            hostWidget: nil,
            config: ButtonActivationConfig(longPressLockEnabled: true, continuousAutoTapEnabled: true),
            inputState: manager
        )
        ctrl.isLifecycleValid = { layoutActive }
        let key = LogicalInputKey.gamepadButton(Int32(A_FLAG))

        // Enter locked mode, then simulate layout switch cleanup
        _ = ctrl.handleTouchBegan(touch: nil, keys: [key], containerView: nil)
        ctrl.simulateLongPressTargetDrop(keys: [key], target: .lock)
        XCTAssertEqual(ctrl.activeMode, .locked)
        XCTAssertTrue(manager.isPressed(key))

        layoutActive = false
        ButtonActivationRegistry.shared.stopAllActiveWidgets()
        XCTAssertEqual(ctrl.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))

        // Enter continuous auto-tap, then simulate layout switch cleanup
        layoutActive = true
        ctrl.simulateLongPressTargetDrop(keys: [key], target: .continuousAutoTap)
        XCTAssertEqual(ctrl.activeMode, .continuousAutoTap)

        layoutActive = false
        ButtonActivationRegistry.shared.stopAllActiveWidgets()
        XCTAssertEqual(ctrl.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))
    }

    func testHoldTargetToTriggerActivatesOnHoverAndStopsOnExitOrRelease() {
        let sink = MockLogicalInputSink()
        let manager = VirtualInputStateManager(sink: sink)
        let controller = ButtonActivationController(
            ownerId: "widget:hold-target-1",
            hostWidget: nil,
            config: ButtonActivationConfig(
                longPressLockEnabled: true,
                continuousAutoTapEnabled: true,
                holdTargetToTrigger: true,
                continuousAutoTapIntervalMs: 50,
                continuousAutoTapHoldDurationMs: 15
            ),
            inputState: manager
        )
        let key = LogicalInputKey.gamepadButton(Int32(A_FLAG))

        // 1. Touch begins -> normal press active, mode idle
        let consumed1 = controller.handleTouchBegan(touch: nil, keys: [key], containerView: nil)
        XCTAssertFalse(consumed1)
        XCTAssertTrue(manager.isPressed(key))
        XCTAssertEqual(controller.activeMode, .idle)

        // 2. Slide onto Lock target -> transfers seamlessly with zero release gap while held
        controller.simulateHoldTargetHover(keys: [key], target: .lock)
        XCTAssertEqual(controller.activeMode, .locked)
        XCTAssertTrue(manager.isPressed(key))
        XCTAssertEqual(sink.events.map(\.desc), ["btn:\(A_FLAG):down"])

        // 3. Slide off Lock target -> immediately stops & releases while finger is still down
        controller.simulateHoldTargetHover(keys: [key], target: nil)
        XCTAssertEqual(controller.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))
        XCTAssertEqual(sink.events.map(\.desc), ["btn:\(A_FLAG):down", "btn:\(A_FLAG):up"])

        // 4. Slide onto Continuous Auto-Tap target -> starts auto-tap immediately while held
        controller.simulateHoldTargetHover(keys: [key], target: .continuousAutoTap)
        XCTAssertEqual(controller.activeMode, .continuousAutoTap)

        // 5. Release finger while hovering Auto-Tap -> immediately stops and NEVER latches
        controller.handleTouchEnded(touch: nil, locationInContainer: nil, cancelled: false)
        XCTAssertEqual(controller.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))

        // 6. Slide onto Lock target in a new touch, then release -> stops immediately, next tap is NOT consumed
        XCTAssertFalse(controller.handleTouchBegan(touch: nil, keys: [key], containerView: nil))
        controller.simulateHoldTargetHover(keys: [key], target: .lock)
        XCTAssertEqual(controller.activeMode, .locked)
        controller.handleTouchEnded(touch: nil, locationInContainer: nil, cancelled: false)
        XCTAssertEqual(controller.activeMode, .idle)
        XCTAssertFalse(manager.isPressed(key))

        let consumedNextTap = controller.handleTouchBegan(touch: nil, keys: [key], containerView: nil)
        XCTAssertFalse(consumedNextTap)
        XCTAssertTrue(manager.isPressed(key))
        controller.handleTouchEnded(touch: nil, locationInContainer: nil, cancelled: false)
        XCTAssertFalse(manager.isPressed(key))
    }

    func testHoldTargetToTriggerPersistsInOnScreenButtonState() throws {
        let state = OnScreenButtonState(
            buttonName: "OSCA",
            buttonType: UInt8(OnScreenWidgetType.customOnScreenWidget.rawValue),
            andPosition: CGPoint(x: 0.5, y: 0.5)
        )
        XCTAssertFalse(state.holdTargetToTrigger)
        state.longPressLockEnabled = true
        state.continuousAutoTapEnabled = true
        state.holdTargetToTrigger = true

        let encoded = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
        let decoded = try XCTUnwrap(
            NSKeyedUnarchiver.unarchivedObject(ofClass: OnScreenButtonState.self, from: encoded)
        )
        XCTAssertTrue(decoded.longPressLockEnabled)
        XCTAssertTrue(decoded.continuousAutoTapEnabled)
        XCTAssertTrue(decoded.holdTargetToTrigger)
    }
}
