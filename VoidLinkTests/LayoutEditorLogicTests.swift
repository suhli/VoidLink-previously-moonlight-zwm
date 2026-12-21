//
//  LayoutEditorLogicTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for OverlapSelectionResolver, WidgetQuickActionBar placement,
//  and LayoutUndoManager.
//

import UIKit
import XCTest
@testable import VoidLink

final class LayoutEditorLogicTests: XCTestCase {
    func testOverlapCyclingThroughAllLayersWithoutMutatingOrder() {
        let resolver = OverlapSelectionResolver(doubleTapThreshold: 0.42, locationTolerance: 24)
        let stack = ["topWidget", "midWidget", "bottomLegacy"]
        let point = CGPoint(x: 150, y: 200)

        // Tap 1 -> top-most
        let d1 = resolver.resolveSelection(hitIdentifiersFrontToBack: stack, at: point, timestamp: 1.0, currentlySelectedIdentifier: nil)
        XCTAssertEqual(d1.selectedIdentifier, "topWidget")
        XCTAssertFalse(d1.didCycle)

        // Rapid Tap 2 -> middle
        let d2 = resolver.resolveSelection(hitIdentifiersFrontToBack: stack, at: CGPoint(x: 154, y: 202), timestamp: 1.25, currentlySelectedIdentifier: d1.selectedIdentifier)
        XCTAssertEqual(d2.selectedIdentifier, "midWidget")
        XCTAssertTrue(d2.didCycle)

        // Rapid Tap 3 -> bottom
        let d3 = resolver.resolveSelection(hitIdentifiersFrontToBack: stack, at: point, timestamp: 1.50, currentlySelectedIdentifier: d2.selectedIdentifier)
        XCTAssertEqual(d3.selectedIdentifier, "bottomLegacy")
        XCTAssertTrue(d3.didCycle)

        // Rapid Tap 4 -> wraps back to top
        let d4 = resolver.resolveSelection(hitIdentifiersFrontToBack: stack, at: point, timestamp: 1.75, currentlySelectedIdentifier: d3.selectedIdentifier)
        XCTAssertEqual(d4.selectedIdentifier, "topWidget")
        XCTAssertTrue(d4.didCycle)

        // After timeout -> resets back to top-most
        let d5 = resolver.resolveSelection(hitIdentifiersFrontToBack: stack, at: point, timestamp: 3.0, currentlySelectedIdentifier: "midWidget")
        XCTAssertEqual(d5.selectedIdentifier, "topWidget")
        XCTAssertFalse(d5.didCycle)
    }

    func testQuickActionBarAvoidsOccludingComponentNearScreenEdges() {
        let container = CGRect(x: 0, y: 0, width: 844, height: 390)
        let safeInsets = UIEdgeInsets(top: 12, left: 44, bottom: 20, right: 44)

        // Component near top-left safe corner -> should flip below component
        let topLeftTarget = CGRect(x: 50, y: 18, width: 64, height: 64)
        let barFrameTopLeft = WidgetQuickActionBar.computeFrame(
            targetFrame: topLeftTarget,
            containerBounds: container,
            safeAreaInsets: safeInsets
        )
        XCTAssertFalse(barFrameTopLeft.intersects(topLeftTarget))
        XCTAssertGreaterThanOrEqual(barFrameTopLeft.minX, safeInsets.left)
        XCTAssertGreaterThanOrEqual(barFrameTopLeft.minY, topLeftTarget.maxY)

        // Component near bottom-right safe corner -> should flip above component
        let bottomRightTarget = CGRect(x: 720, y: 300, width: 64, height: 64)
        let barFrameBottomRight = WidgetQuickActionBar.computeFrame(
            targetFrame: bottomRightTarget,
            containerBounds: container,
            safeAreaInsets: safeInsets
        )
        XCTAssertFalse(barFrameBottomRight.intersects(bottomRightTarget))
        XCTAssertLessThanOrEqual(barFrameBottomRight.maxX, container.width - safeInsets.right)
        XCTAssertLessThanOrEqual(barFrameBottomRight.maxY, bottomRightTarget.minY)
    }

    func testUnifiedUndoCoalescesContinuousEditsAndPreventsReentrantPush() {
        let undo = LayoutUndoManager(maxHistoryCount: 3)

        let snap0 = LayoutEditorSnapshot(
            actionName: "initial",
            widgets: [LayoutWidgetUndoRecord(sequence: 1, zIndex: 0, isHidden: false, storedCenter: CGPoint(x: 100, y: 100), encodedButtonState: Data([1]))],
            legacyLayers: []
        )
        let snap1 = LayoutEditorSnapshot(
            actionName: "moved",
            widgets: [LayoutWidgetUndoRecord(sequence: 1, zIndex: 0, isHidden: false, storedCenter: CGPoint(x: 200, y: 150), encodedButtonState: Data([2]))],
            legacyLayers: []
        )

        // Continuous edit with no actual change should NOT create an undo entry
        undo.beginContinuousEdit(beforeSnapshot: snap0)
        XCTAssertFalse(undo.commitContinuousEdit(afterSnapshot: snap0))
        XCTAssertFalse(undo.canUndo)

        // Continuous edit with real change creates exactly 1 entry
        undo.beginContinuousEdit(beforeSnapshot: snap0)
        XCTAssertTrue(undo.commitContinuousEdit(afterSnapshot: snap1))
        XCTAssertEqual(undo.historyCount, 1)

        // Undo must NOT allow re-entrant push while restoring
        let popped = undo.performUndo { restored in
            XCTAssertEqual(restored.widgets.first?.storedCenter, CGPoint(x: 100, y: 100))
            undo.recordBeforeChange(snap1) // must be ignored while isRestoring == true
        }
        XCTAssertNotNil(popped)
        XCTAssertEqual(undo.historyCount, 0)
    }

    func testUnifiedUndoRespectsCapacityBound() {
        let undo = LayoutUndoManager(maxHistoryCount: 2)
        for i in 0..<5 {
            let snap = LayoutEditorSnapshot(
                actionName: "step\(i)",
                widgets: [LayoutWidgetUndoRecord(sequence: 1, zIndex: 0, isHidden: false, storedCenter: CGPoint(x: CGFloat(i * 10), y: 0), encodedButtonState: Data([UInt8(i)]))],
                legacyLayers: []
            )
            undo.recordBeforeChange(snap)
        }
        XCTAssertEqual(undo.historyCount, 2)
        let latest = undo.performUndo { _ in }
        XCTAssertEqual(latest?.actionName, "step4")
    }

    // MARK: - Adaptive Top Toolbar Regression Tests

    private func makeToolbarTestController(
        storyboardName: String,
        size: CGSize,
        additionalSafeAreaInsets: UIEdgeInsets = .zero
    ) throws -> (UIWindow, LayoutOnScreenControlsViewController) {
        let sb = UIStoryboard(name: storyboardName, bundle: Bundle(for: LayoutOnScreenControlsViewController.self))
        let vc = try XCTUnwrap(
            sb.instantiateViewController(withIdentifier: "LayoutOnScreenControlsViewController")
                as? LayoutOnScreenControlsViewController
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.additionalSafeAreaInsets = additionalSafeAreaInsets
        vc.view.frame = window.bounds
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        vc.toolbarRootView.setNeedsLayout()
        vc.toolbarRootView.layoutIfNeeded()
        vc.toolbarScrollView.setNeedsLayout()
        vc.toolbarScrollView.layoutIfNeeded()
        return (window, vc)
    }

    private func captureToolbarSnapshotIfRequested(
        window: UIWindow,
        vc: LayoutOnScreenControlsViewController,
        fileName: String
    ) throws {
        guard let dirPath = ProcessInfo.processInfo.environment["VOIDLINK_CAPTURE_TOOLBAR_SHOTS_DIR"],
              !dirPath.isEmpty else {
            return
        }
        let outDir = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let cropHeight = min(window.bounds.height, 140)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: window.bounds.width, height: cropHeight))
        let img = renderer.image { ctx in
            UIColor(white: 0.14, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: window.bounds.width, height: cropHeight))
            vc.view.layer.render(in: ctx.cgContext)
        }
        try XCTUnwrap(img.pngData()).write(to: outDir.appendingPathComponent("\(fileName).png"))
    }

    func testAdaptiveToolbarLayoutComputation() {
        // Wide container (e.g. iPad mini landscape available width ~1060pt, 9 buttons): fits without scroll
        let wide = LayoutEditorToolbarLayout.compute(availableWidth: 1060, visibleButtonCount: 9)
        XCTAssertFalse(wide.isScrollable)
        XCTAssertEqual(wide.spacing, LayoutEditorToolbarLayout.maxSpacing)
        XCTAssertLessThanOrEqual(wide.contentWidth, 1060)
        XCTAssertGreaterThan(wide.leadingInset, 0)

        // Medium container (e.g. iPad mini portrait ~671pt, 9 buttons): fits without scroll
        let medium = LayoutEditorToolbarLayout.compute(availableWidth: 671, visibleButtonCount: 9)
        XCTAssertFalse(medium.isScrollable)
        XCTAssertGreaterThanOrEqual(medium.spacing, LayoutEditorToolbarLayout.minSpacing)
        XCTAssertLessThanOrEqual(medium.contentWidth, 671)

        // Narrow container (e.g. iPhone portrait ~317pt, 9 buttons): enables horizontal scroll without shrinking buttons
        let narrow = LayoutEditorToolbarLayout.compute(availableWidth: 317, visibleButtonCount: 9)
        XCTAssertTrue(narrow.isScrollable)
        XCTAssertEqual(narrow.spacing, LayoutEditorToolbarLayout.minSpacing)
        XCTAssertGreaterThan(narrow.contentWidth, 317)
    }

    func testAdaptiveToolbarFitsAllButtonsWithoutOverlapOnIPadMiniLandscapeAndPortrait() throws {
        for (size, snapshotName) in [
            (CGSize(width: 1133, height: 744), "after_ipad_mini_landscape"),
            (CGSize(width: 744, height: 1133), "after_ipad_mini_portrait"),
        ] {
            let (window, vc) = try makeToolbarTestController(storyboardName: "iPad", size: size)
            defer { window.isHidden = true }

            XCTAssertFalse(vc.toolbarScrollView.isScrollEnabled, "iPad mini \(size) should fit all buttons without scrolling")

            let exitFrame = vc.exitButton.convert(vc.exitButton.bounds, to: window)
            XCTAssertGreaterThanOrEqual(exitFrame.width, 44)
            XCTAssertGreaterThanOrEqual(exitFrame.height, 44)
            XCTAssertGreaterThanOrEqual(exitFrame.minX, 0)

            let visibleButtons = vc.toolbarStackView.arrangedSubviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
            XCTAssertEqual(visibleButtons.count, 9)
            XCTAssertTrue(visibleButtons[6] === vc.gridSettingsButton)
            XCTAssertTrue(visibleButtons[7] === vc.floatingJoystickButton)
            XCTAssertTrue(visibleButtons[8] === vc.gestureMappingButton)

            var previousMaxX = exitFrame.maxX
            for button in visibleButtons {
                let frame = button.convert(button.bounds, to: window)
                XCTAssertGreaterThanOrEqual(frame.width, 44)
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertGreaterThan(frame.minX, previousMaxX - 0.5, "Buttons must stay ordered without overlap")
                XCTAssertLessThanOrEqual(frame.maxX, size.width + 0.5, "Button must remain inside visible screen width")
                previousMaxX = frame.maxX
            }

            try captureToolbarSnapshotIfRequested(window: window, vc: vc, fileName: snapshotName)
        }
    }

    func testAdaptiveToolbarScrollsCleanlyOnNarrowIPhoneAndIPadSplitView() throws {
        let scenarios: [(String, CGSize, String?)] = [
            ("iPhone", CGSize(width: 390, height: 844), "after_iphone_narrow"),
            ("iPhone", CGSize(width: 375, height: 667), nil),
            ("iPad", CGSize(width: 375, height: 744), nil),
        ]

        for (storyboardName, size, snapshotPrefix) in scenarios {
            let (window, vc) = try makeToolbarTestController(storyboardName: storyboardName, size: size)
            defer { window.isHidden = true }

            XCTAssertTrue(vc.toolbarScrollView.isScrollEnabled, "\(storyboardName) \(size) must enable horizontal scrolling")
            XCTAssertGreaterThan(vc.toolbarScrollView.contentSize.width, vc.toolbarScrollView.bounds.width)
            XCTAssertTrue(vc.toolbarScrollView.touchesShouldCancel(in: vc.gestureMappingButton))

            let exitFrameBefore = vc.exitButton.convert(vc.exitButton.bounds, to: window)
            XCTAssertGreaterThanOrEqual(exitFrameBefore.minX, 0)
            XCTAssertGreaterThanOrEqual(exitFrameBefore.width, 44)

            let visibleButtons = vc.toolbarStackView.arrangedSubviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
            XCTAssertEqual(visibleButtons.count, 9)
            for button in visibleButtons {
                XCTAssertGreaterThanOrEqual(button.bounds.width, 44, "Narrow mode must not crush button tap targets")
                XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
            }

            if let snapshotPrefix {
                try captureToolbarSnapshotIfRequested(window: window, vc: vc, fileName: "\(snapshotPrefix)_initial")
            }

            // Scroll all the way to the trailing edge
            let maxOffsetX = max(0, vc.toolbarScrollView.contentSize.width - vc.toolbarScrollView.bounds.width)
            XCTAssertGreaterThan(maxOffsetX, 0)
            vc.toolbarScrollView.setContentOffset(CGPoint(x: maxOffsetX, y: 0), animated: false)
            vc.scrollViewDidScroll(vc.toolbarScrollView)
            vc.toolbarRootView.layoutIfNeeded()

            // Exit button must stay pinned at the exact same position
            let exitFrameAfter = vc.exitButton.convert(vc.exitButton.bounds, to: window)
            XCTAssertEqual(exitFrameBefore.minX, exitFrameAfter.minX, accuracy: 0.5)

            // Trailing buttons must now be completely visible inside the scroll viewport and hit-testable
            let scrollViewport = vc.toolbarScrollContainerView.convert(vc.toolbarScrollContainerView.bounds, to: window)
            for trailingButton in [vc.gridSettingsButton, vc.floatingJoystickButton, vc.gestureMappingButton] {
                let frame = trailingButton.convert(trailingButton.bounds, to: window)
                XCTAssertGreaterThanOrEqual(frame.minX, scrollViewport.minX - 0.5)
                XCTAssertLessThanOrEqual(frame.maxX, scrollViewport.maxX + 0.5)
                let centerInRoot = vc.toolbarRootView.convert(CGPoint(x: trailingButton.bounds.midX, y: trailingButton.bounds.midY), from: trailingButton)
                let hitView = vc.toolbarRootView.hitTest(centerInRoot, with: nil)
                XCTAssertTrue(hitView === trailingButton, "Scrolled trailing button must be directly tappable")
            }

            if let snapshotPrefix {
                try captureToolbarSnapshotIfRequested(window: window, vc: vc, fileName: "\(snapshotPrefix)_scrolled")
            }
        }
    }

    func testAdaptiveToolbarPreservesActionsPopoverAnchorsAndHighlightStates() throws {
        let (window, vc) = try makeToolbarTestController(storyboardName: "iPhone", size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        // Scroll to trailing edge and verify each of the 3 dynamic buttons opens its settings popover anchored to itself
        let maxOffsetX = max(0, vc.toolbarScrollView.contentSize.width - vc.toolbarScrollView.bounds.width)
        vc.toolbarScrollView.setContentOffset(CGPoint(x: maxOffsetX, y: 0), animated: false)

        let expectedPresentations: [(UIButton, UIViewController.Type)] = [
            (vc.gridSettingsButton, GridSettingsViewController.self),
            (vc.floatingJoystickButton, FloatingJoystickSettingsViewController.self),
            (vc.gestureMappingButton, GestureMappingSettingsViewController.self),
        ]

        for (button, expectedType) in expectedPresentations {
            button.sendActions(for: .touchUpInside)
            let waitUntil = Date().addingTimeInterval(1.0)
            while (vc.presentedViewController == nil || vc.transitionCoordinator != nil), Date() < waitUntil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            let presented = try XCTUnwrap(vc.presentedViewController, "Tapping \(button.accessibilityLabel ?? "") should present settings")
            XCTAssertTrue(type(of: presented) == expectedType)
            if presented.modalPresentationStyle == .popover {
                XCTAssertTrue(presented.popoverPresentationController?.sourceView === button)
            }
            let dismissExp = expectation(description: "dismiss \(expectedType)")
            vc.dismiss(animated: false) {
                dismissExp.fulfill()
            }
            wait(for: [dismissExp], timeout: 2.0)
            let settleUntil = Date().addingTimeInterval(0.5)
            while (vc.presentedViewController != nil || vc.transitionCoordinator != nil), Date() < settleUntil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        // Verify highlight tint colors survive viewWillAppear (which runs handleMissingToolBarIcon)
        let originalGridPrefs = GridSnapPreferences.shared.configuration
        let profilesManager = OSCProfilesManager.sharedManager(window.bounds)
        let originalProfile = profilesManager.getSelectedProfile()
        let originalFloatingEnabled = originalProfile.floatingJoystickEnabled
        defer {
            GridSnapPreferences.shared.configuration = originalGridPrefs
            originalProfile.floatingJoystickEnabled = originalFloatingEnabled
            profilesManager.replaceSelectedProfile(with: originalProfile, overwriteDefault: true)
        }

        var activeGrid = originalGridPrefs
        activeGrid.showGrid = true
        GridSnapPreferences.shared.configuration = activeGrid
        originalProfile.floatingJoystickEnabled = true
        profilesManager.replaceSelectedProfile(with: originalProfile, overwriteDefault: true)

        vc.beginAppearanceTransition(false, animated: false)
        vc.endAppearanceTransition()
        vc.beginAppearanceTransition(true, animated: false)
        vc.endAppearanceTransition()
        XCTAssertEqual(vc.gridSettingsButton.tintColor, .systemYellow)
        XCTAssertEqual(vc.floatingJoystickButton.tintColor, .systemYellow)
    }

    func testAdaptiveToolbarResizeAndReopenDoesNotDuplicateOrLoseButtons() throws {
        let storyboardName = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let (window, vc) = try makeToolbarTestController(
            storyboardName: storyboardName,
            size: CGSize(width: 1133, height: 744),
            additionalSafeAreaInsets: UIEdgeInsets(top: 0, left: 44, bottom: 0, right: 44)
        )
        defer { window.isHidden = true }

        let initialCount = vc.toolbarStackView.arrangedSubviews.count
        let exitFrameSafe = vc.exitButton.convert(vc.exitButton.bounds, to: window)
        XCTAssertGreaterThanOrEqual(exitFrameSafe.minX, 44, "Toolbar must respect horizontal safe area insets")

        // Narrow -> simulate rotation / Split View
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        vc.additionalSafeAreaInsets = .zero
        vc.view.frame = window.bounds
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        XCTAssertTrue(vc.toolbarScrollView.isScrollEnabled)
        let maxOffsetX = max(0, vc.toolbarScrollView.contentSize.width - vc.toolbarScrollView.bounds.width)
        XCTAssertGreaterThan(maxOffsetX, 0)
        vc.toolbarScrollView.setContentOffset(CGPoint(x: maxOffsetX, y: 0), animated: false)

        // Re-appear while narrow, then widen back to landscape
        vc.beginAppearanceTransition(false, animated: false)
        vc.endAppearanceTransition()
        vc.beginAppearanceTransition(true, animated: false)
        vc.endAppearanceTransition()
        window.frame = CGRect(x: 0, y: 0, width: 1133, height: 744)
        vc.view.frame = window.bounds
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        vc.beginAppearanceTransition(false, animated: false)
        vc.endAppearanceTransition()
        vc.beginAppearanceTransition(true, animated: false)
        vc.endAppearanceTransition()

        XCTAssertFalse(vc.toolbarScrollView.isScrollEnabled)
        XCTAssertEqual(vc.toolbarScrollView.contentOffset.x, 0, accuracy: 0.5)
        XCTAssertEqual(vc.toolbarStackView.arrangedSubviews.count, initialCount)
        XCTAssertEqual(vc.toolbarStackView.arrangedSubviews.filter { $0 === vc.gridSettingsButton }.count, 1)
        XCTAssertEqual(vc.toolbarStackView.arrangedSubviews.filter { $0 === vc.floatingJoystickButton }.count, 1)
        XCTAssertEqual(vc.toolbarStackView.arrangedSubviews.filter { $0 === vc.gestureMappingButton }.count, 1)

        // Exit & re-enter edit mode with a fresh controller instance
        let (window2, vc2) = try makeToolbarTestController(storyboardName: storyboardName, size: CGSize(width: 1133, height: 744))
        defer { window2.isHidden = true }
        XCTAssertEqual(vc2.toolbarStackView.arrangedSubviews.count, initialCount)
        XCTAssertFalse(vc2.toolbarScrollView.isScrollEnabled)
    }

    // MARK: - Quick Profile Switch Zero-Flicker Lifecycle Tests (iPhone & iPad Storyboards)

    private func instantiateLayoutControllerWithoutLoadingView(storyboardName: String) throws -> LayoutOnScreenControlsViewController {
        let sb = UIStoryboard(name: storyboardName, bundle: Bundle(for: LayoutOnScreenControlsViewController.self))
        return try XCTUnwrap(
            sb.instantiateViewController(withIdentifier: "LayoutOnScreenControlsViewController")
                as? LayoutOnScreenControlsViewController
        )
    }

    func testQuickProfileSwitchNeverFlashesGridOrDividerAcrossFullLifecycleOnIPhoneAndIPad() throws {
        let originalGridPrefs = GridSnapPreferences.shared.configuration
        let profilesManager = OSCProfilesManager.sharedManager(CGRect(x: 0, y: 0, width: 1024, height: 768))
        let originalProfile = profilesManager.getSelectedProfile()
        let originalFloatingEnabled = originalProfile.floatingJoystickEnabled
        defer {
            GridSnapPreferences.shared.configuration = originalGridPrefs
            originalProfile.floatingJoystickEnabled = originalFloatingEnabled
            profilesManager.replaceSelectedProfile(with: originalProfile, overwriteDefault: true)
            OnScreenWidgetView.editMode = false
        }

        // Enable both grid display AND floating joystick divider in persisted preferences
        var enabledGrid = originalGridPrefs
        enabledGrid.showGrid = true
        enabledGrid.snapToGridEnabled = true
        GridSnapPreferences.shared.configuration = enabledGrid

        originalProfile.floatingJoystickEnabled = true
        profilesManager.replaceSelectedProfile(with: originalProfile, overwriteDefault: true)

        let scenarios: [(String, CGSize, LayoutEditorPresentationMode, ProfileSelectorLoadingMode)] = [
            ("iPhone", CGSize(width: 844, height: 390), .quickProfileSwitch, .selectProfileFromStreamView),
            ("iPhone", CGSize(width: 844, height: 390), .pickProfile, .pickProfile),
            ("iPad", CGSize(width: 1133, height: 744), .quickProfileSwitch, .selectProfileFromStreamView),
            ("iPad", CGSize(width: 744, height: 1133), .mainFrameProfileSelector, .selectProfileFromMainFrame),
        ]

        for (storyboardName, initialSize, mode, loadingMode) in scenarios {
            let vc = try instantiateLayoutControllerWithoutLoadingView(storyboardName: storyboardName)
            XCTAssertFalse(vc.isViewLoaded, "Controller view must not be loaded before presentation mode is configured")

            // Observe isHidden transitions BEFORE viewDidLoad runs to catch even single-frame transient flickers
            var gridEverVisible = false
            var dividerEverVisible = false
            let gridObs = vc.gridOverlayView.observe(\.isHidden, options: [.initial, .new]) { view, _ in
                if !view.isHidden { gridEverVisible = true }
            }
            let dividerObs = vc.floatingJoystickDividerView.observe(\.isHidden, options: [.initial, .new]) { view, _ in
                if !view.isHidden { dividerEverVisible = true }
            }
            defer {
                gridObs.invalidate()
                dividerObs.invalidate()
            }

            vc.preferredCanvasBackgroundColor = .clear
            vc.configure(for: mode, loadingMode: loadingMode)
            XCTAssertFalse(vc.isViewLoaded, "configure(for:loadingMode:) must not prematurely trigger viewDidLoad")

            let window = UIWindow(frame: CGRect(origin: .zero, size: initialSize))
            window.rootViewController = vc
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            // 1. viewDidLoad + first layout
            vc.view.frame = window.bounds
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
            XCTAssertTrue(vc.gridOverlayView.isHidden)
            XCTAssertFalse(vc.gridOverlayView.hasRenderedGridPaths)
            XCTAssertTrue(vc.floatingJoystickDividerView.isHidden)
            XCTAssertTrue(vc.toolbarRootView.isHidden)
            XCTAssertTrue(vc.toolbarStackView.isHidden)
            XCTAssertTrue(vc.selectionOverlayView.isHidden)
            XCTAssertTrue(vc.quickActionBar.isHidden)

            // 2. viewWillAppear + viewDidAppear
            vc.beginAppearanceTransition(true, animated: false)
            vc.endAppearanceTransition()
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()

            // 3. Multiple rapid profile preview reloads
            for _ in 0..<3 {
                vc.reloadOnScreenWidgetViews()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                XCTAssertTrue(vc.gridOverlayView.isHidden)
                XCTAssertFalse(vc.gridOverlayView.hasRenderedGridPaths)
                XCTAssertTrue(vc.floatingJoystickDividerView.isHidden)
            }

            // 4. Device rotation & iPad Split View resize + Safe Area change
            let rotatedSize = CGSize(width: initialSize.height, height: initialSize.width)
            window.frame = CGRect(origin: .zero, size: rotatedSize)
            vc.additionalSafeAreaInsets = UIEdgeInsets(top: 20, left: 44, bottom: 20, right: 44)
            vc.view.frame = window.bounds
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()

            // 5. External grid preference notification while quick switching
            NotificationCenter.default.post(name: GridSnapPreferences.didChangeNotification, object: GridSnapPreferences.shared)
            XCTAssertTrue(vc.gridOverlayView.isHidden)
            XCTAssertFalse(vc.gridOverlayView.hasRenderedGridPaths)

            // 6. Verify preview widgets suppress streaming input (editMode stays true while visible) & block snap/edit drag
            XCTAssertTrue(OnScreenWidgetView.editMode, "Quick switch preview must keep editMode=true so preview widgets never send host input")
            let proposed = CGPoint(x: 123, y: 234)
            if let sampleWidget = OnScreenWidgetView(cmdString: "OSCA", buttonLabel: "A", shape: "round", profile: originalProfile) {
                let snapped = vc.snapProposedCenter(proposed, forWidget: sampleWidget)
                XCTAssertEqual(snapped, proposed, "Quick switch mode must never apply grid snapping")
            }

            // 7. Dismiss transition (viewWillDisappear + viewDidDisappear)
            vc.beginAppearanceTransition(false, animated: false)
            vc.endAppearanceTransition()
            XCTAssertTrue(vc.gridOverlayView.isHidden)
            XCTAssertTrue(vc.floatingJoystickDividerView.isHidden)
            XCTAssertFalse(OnScreenWidgetView.editMode, "Dismissing quick switch must restore editMode=false for streaming input")

            // Assert ZERO transient visible frames across the entire lifecycle
            XCTAssertFalse(gridEverVisible, "\(storyboardName) mode \(mode.rawValue) flashed gridOverlayView during lifecycle")
            XCTAssertFalse(dividerEverVisible, "\(storyboardName) mode \(mode.rawValue) flashed floatingJoystickDividerView during lifecycle")
        }

        // Persisted user grid preferences MUST remain untouched after quick switching!
        XCTAssertTrue(GridSnapPreferences.shared.showGrid)
        XCTAssertTrue(GridSnapPreferences.shared.snapToGridEnabled)

        // Re-entering normal editor mode MUST restore grid & divider visibility cleanly
        let editorVC = try instantiateLayoutControllerWithoutLoadingView(storyboardName: "iPad")
        editorVC.configure(for: .editor, loadingMode: .selectProfileFromLayoutTool)
        let editorWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 1133, height: 744))
        editorWindow.rootViewController = editorVC
        editorWindow.makeKeyAndVisible()
        defer { editorWindow.isHidden = true }

        editorVC.view.frame = editorWindow.bounds
        editorVC.view.setNeedsLayout()
        editorVC.view.layoutIfNeeded()
        editorVC.beginAppearanceTransition(true, animated: false)
        editorVC.endAppearanceTransition()

        XCTAssertFalse(editorVC.gridOverlayView.isHidden, "Normal editor must display grid when user preference showGrid is true")
        XCTAssertTrue(editorVC.gridOverlayView.hasRenderedGridPaths)
        XCTAssertFalse(editorVC.floatingJoystickDividerView.isHidden, "Normal editor must display floating joystick divider when enabled")
        XCTAssertFalse(editorVC.toolbarRootView.isHidden)
        XCTAssertFalse(editorVC.toolbarStackView.isHidden)
    }

    func testNormalEditorRespectsShowGridDisabledPreference() throws {
        let originalGridPrefs = GridSnapPreferences.shared.configuration
        defer { GridSnapPreferences.shared.configuration = originalGridPrefs }

        var disabledGrid = originalGridPrefs
        disabledGrid.showGrid = false
        GridSnapPreferences.shared.configuration = disabledGrid

        let editorVC = try instantiateLayoutControllerWithoutLoadingView(storyboardName: "iPhone")
        editorVC.configure(for: .editor, loadingMode: .selectProfileFromLayoutTool)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 844, height: 390))
        window.rootViewController = editorVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        editorVC.view.frame = window.bounds
        editorVC.view.setNeedsLayout()
        editorVC.view.layoutIfNeeded()
        editorVC.beginAppearanceTransition(true, animated: false)
        editorVC.endAppearanceTransition()

        XCTAssertTrue(editorVC.gridOverlayView.isHidden, "Normal editor must keep grid hidden when user preference showGrid is false")
        XCTAssertFalse(editorVC.gridOverlayView.hasRenderedGridPaths)
        XCTAssertFalse(editorVC.toolbarRootView.isHidden)
    }
}
