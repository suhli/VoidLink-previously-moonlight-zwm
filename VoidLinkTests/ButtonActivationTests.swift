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
}
