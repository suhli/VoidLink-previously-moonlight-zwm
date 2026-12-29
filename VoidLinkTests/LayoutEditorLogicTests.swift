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

    // MARK: - Layout Arrangement Geometry & Panel Placement Tests

    private func assertItemsInsideBounds(
        _ items: [LayoutItemGeometry],
        bounds: CGRect,
        tolerance: CGFloat = 0.5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (idx, item) in items.enumerated() {
            XCTAssertTrue(item.center.x.isFinite && item.center.y.isFinite, "Item \(idx) center must be finite", file: file, line: line)
            XCTAssertTrue(item.size.width.isFinite && item.size.height.isFinite && item.size.width > 0 && item.size.height > 0, "Item \(idx) size must be positive finite", file: file, line: line)
            XCTAssertTrue(item.angle.isFinite, "Item \(idx) angle must be finite", file: file, line: line)
            let rect = LayoutArrangement.itemBoundingRect(item)
            XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX - tolerance, "Item \(idx) minX escaped bounds", file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX + tolerance, "Item \(idx) maxX escaped bounds", file: file, line: line)
            XCTAssertGreaterThanOrEqual(rect.minY, bounds.minY - tolerance, "Item \(idx) minY escaped bounds", file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxY, bounds.maxY + tolerance, "Item \(idx) maxY escaped bounds", file: file, line: line)
        }
    }

    private func assertNoOBBOverlap(
        _ items: [LayoutItemGeometry],
        tolerance: CGFloat = 0.5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                XCTAssertFalse(
                    LayoutArrangement.itemsOverlap(items[i], items[j], tolerance: tolerance),
                    "Items \(i) and \(j) should not overlap",
                    file: file,
                    line: line
                )
            }
        }
    }

    func testLayoutArrangementInitialPresetsDiamondShouldersAndGrid() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)

        // 1. Diamond: slot 0 = Top, 1 = Right, 2 = Bottom, 3 = Left (clockwise from top)
        let fourButtons = (0..<4).map { _ in
            LayoutItemGeometry(center: .zero, size: CGSize(width: 56, height: 56), angle: 0)
        }
        let diamond = LayoutArrangement.initial(fourButtons, in: bounds, arrangement: "diamond")
        XCTAssertEqual(diamond.count, 4)
        assertItemsInsideBounds(diamond, bounds: bounds)
        assertNoOBBOverlap(diamond)
        XCTAssertEqual(diamond[0].center.x, bounds.midX, accuracy: 0.5)
        XCTAssertLessThan(diamond[0].center.y, bounds.midY)
        XCTAssertGreaterThan(diamond[1].center.x, bounds.midX)
        XCTAssertEqual(diamond[1].center.y, bounds.midY, accuracy: 0.5)
        XCTAssertEqual(diamond[2].center.x, bounds.midX, accuracy: 0.5)
        XCTAssertGreaterThan(diamond[2].center.y, bounds.midY)
        XCTAssertLessThan(diamond[3].center.x, bounds.midX)
        XCTAssertEqual(diamond[3].center.y, bounds.midY, accuracy: 0.5)

        // 1b. Mixed-size rotated diamond preserves exact vertical/horizontal centerline alignment without overlap
        let rotatedMixedDiamondInput = [
            LayoutItemGeometry(center: .zero, size: CGSize(width: 26, height: 32), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 33, height: 40), angle: 15),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 40, height: 48), angle: 30),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 47, height: 32), angle: 45),
        ]
        let rotatedDiamond = LayoutArrangement.initial(rotatedMixedDiamondInput, in: CGRect(x: 80, y: 40, width: 870, height: 480), arrangement: "diamond")
        XCTAssertEqual(rotatedDiamond.count, 4)
        assertItemsInsideBounds(rotatedDiamond, bounds: CGRect(x: 80, y: 40, width: 870, height: 480))
        assertNoOBBOverlap(rotatedDiamond)
        XCTAssertEqual(rotatedDiamond[0].center.x, rotatedDiamond[2].center.x, accuracy: 0.01)
        XCTAssertEqual(rotatedDiamond[1].center.y, rotatedDiamond[3].center.y, accuracy: 0.01)
        XCTAssertLessThan(rotatedDiamond[0].center.y, rotatedDiamond[1].center.y)
        XCTAssertGreaterThan(rotatedDiamond[2].center.y, rotatedDiamond[3].center.y)
        XCTAssertGreaterThan(rotatedDiamond[1].center.x, rotatedDiamond[3].center.x)

        // 2. Shoulders: [LT, LB, RT, RB] mirrored across bounds vertical midline
        //    LT/RT on top & further outward, LB/RB below & slightly inward
        let shouldersInput = (0..<4).map { _ in
            LayoutItemGeometry(center: .zero, size: CGSize(width: 68, height: 42), angle: 0)
        }
        let shoulders = LayoutArrangement.initial(shouldersInput, in: bounds, arrangement: "shoulders")
        XCTAssertEqual(shoulders.count, 4)
        assertItemsInsideBounds(shoulders, bounds: bounds)
        assertNoOBBOverlap(shoulders)
        XCTAssertEqual(shoulders[0].center.x + shoulders[2].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(shoulders[1].center.x + shoulders[3].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(shoulders[0].center.y, shoulders[2].center.y, accuracy: 0.5)
        XCTAssertEqual(shoulders[1].center.y, shoulders[3].center.y, accuracy: 0.5)
        XCTAssertLessThan(shoulders[0].center.x, shoulders[2].center.x)
        XCTAssertLessThan(shoulders[0].center.y, shoulders[1].center.y)
        XCTAssertLessThan(shoulders[0].center.x, shoulders[1].center.x - 4, "LT must be further outward than LB")
        XCTAssertGreaterThan(shoulders[2].center.x, shoulders[3].center.x + 4, "RT must be further outward than RB")
        XCTAssertLessThan(shoulders[1].center.x, bounds.midX)
        XCTAssertGreaterThan(shoulders[3].center.x, bounds.midX)

        // 3. Mixed-size grid and unknown arrangement fallback
        let mixed = [
            LayoutItemGeometry(center: .zero, size: CGSize(width: 90, height: 44), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 48, height: 48), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 60, height: 80), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 52, height: 52), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 72, height: 40), angle: 0),
        ]
        let grid = LayoutArrangement.initial(mixed, in: bounds, arrangement: "grid")
        let fallback = LayoutArrangement.initial(mixed, in: bounds, arrangement: "unrecognized")
        XCTAssertEqual(grid, fallback)
        assertItemsInsideBounds(grid, bounds: bounds)
        assertNoOBBOverlap(grid)
    }

    func testLayoutArrangementFreeModeSeparatesGroupTransformSizeAndSelfRotation() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let base = [
            LayoutItemGeometry(center: CGPoint(x: 300, y: 160), size: CGSize(width: 50, height: 50), angle: 10),
            LayoutItemGeometry(center: CGPoint(x: 420, y: 220), size: CGSize(width: 70, height: 40), angle: -20),
        ]
        let initialRegion = LayoutArrangement.boundingRect(of: base)
        var params = LayoutArrangementParameters(mode: .free, region: initialRegion, order: [0, 1])

        // Identity preserves positions, sizes, and angles
        let identity = LayoutArrangement.compute(base, in: bounds, parameters: params, initialRegion: initialRegion)
        XCTAssertEqual(identity[0].center.x, 300, accuracy: 0.5)
        XCTAssertEqual(identity[0].center.y, 160, accuracy: 0.5)
        XCTAssertEqual(identity[0].angle, 10, accuracy: 0.1)
        XCTAssertEqual(identity[1].size.width, 70, accuracy: 0.1)

        // Separate group rotation from self-rotation, scale size independently, apply individual drag offset
        params.groupRotationDegrees = 90
        params.rotateItemsWithGroup = false
        params.sizeScale = 1.5
        params.itemRotationDegrees = 15
        params.freeSpacingScaleX = 1.25
        params.freeSpacingScaleY = 0.8
        let withoutDrag = LayoutArrangement.compute(base, in: bounds, parameters: params, initialRegion: initialRegion)

        LayoutArrangement.applyFreeDrag(itemOriginalIndex: 0, delta: CGPoint(x: 14, y: -9), to: &params, itemCount: 2)
        let withDrag = LayoutArrangement.compute(base, in: bounds, parameters: params, initialRegion: initialRegion)

        XCTAssertEqual(withDrag[0].angle, 25, accuracy: 0.1, "Group rotation must not affect self-rotation when separated")
        XCTAssertEqual(withDrag[1].angle, -5, accuracy: 0.1)
        XCTAssertEqual(withDrag[0].size.width, 75, accuracy: 0.1)
        XCTAssertEqual(withDrag[1].size.width, 105, accuracy: 0.1)
        XCTAssertEqual(withDrag[1].size.height, 60, accuracy: 0.1)
        XCTAssertEqual(withDrag[0].center.x - withoutDrag[0].center.x, 14, accuracy: 0.5)
        XCTAssertEqual(withDrag[0].center.y - withoutDrag[0].center.y, -9, accuracy: 0.5)
        XCTAssertEqual(withDrag[1].center.x - withoutDrag[1].center.x, 0, accuracy: 0.5)

        // Enabling rotateItemsWithGroup adds group rotation on top of self-rotation
        params.rotateItemsWithGroup = true
        let rotatedTogether = LayoutArrangement.compute(base, in: bounds, parameters: params, initialRegion: initialRegion)
        XCTAssertEqual(rotatedTogether[0].angle, 115, accuracy: 0.1)
    }

    func testLayoutArrangementLineGridArcCrossRectangleAndUniversalDiamond() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let region = CGRect(x: 222, y: 45, width: 300, height: 300)

        // 1. Diagonal line at 35° with mixed sizes and aligned item angles
        let mixed3 = [
            LayoutItemGeometry(center: .zero, size: CGSize(width: 80, height: 40), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 44, height: 44), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 60, height: 70), angle: 0),
        ]
        let diagLine = LayoutArrangement.compute(
            mixed3,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .line,
                region: CGRect(x: 150, y: 50, width: 500, height: 280),
                order: [0, 1, 2],
                rotateItemsWithGroup: true,
                horizontalSpacing: 16,
                fitSpacingToRegion: false,
                lineAngleDegrees: 35,
                avoidOverlap: true
            )
        )
        assertItemsInsideBounds(diagLine, bounds: bounds)
        assertNoOBBOverlap(diagLine)
        let slopeAngle = CGFloat(atan2(Double(diagLine[1].center.y - diagLine[0].center.y), Double(diagLine[1].center.x - diagLine[0].center.x)) * 180.0 / .pi)
        XCTAssertEqual(slopeAngle, 35, accuracy: 1.0)
        XCTAssertEqual(diagLine[0].angle, 35, accuracy: 0.1)

        // 2. Staggered grid (3 columns, 0.5 row offset)
        let items6 = (0..<6).map { _ in LayoutItemGeometry(center: .zero, size: CGSize(width: 44, height: 44), angle: 0) }
        let gridOut = LayoutArrangement.compute(
            items6,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .grid,
                region: CGRect(x: 200, y: 70, width: 400, height: 240),
                order: Array(0..<6),
                horizontalSpacing: 16,
                verticalSpacing: 16,
                fitSpacingToRegion: false,
                gridColumns: 3,
                gridRowStagger: 0.5,
                avoidOverlap: true
            )
        )
        assertItemsInsideBounds(gridOut, bounds: bounds)
        assertNoOBBOverlap(gridOut)
        let pitchX = gridOut[1].center.x - gridOut[0].center.x
        XCTAssertEqual(gridOut[3].center.x - gridOut[0].center.x, pitchX * 0.5, accuracy: 1.0)

        // 3. Full circle & 180° arc
        let items5 = Array(items6.prefix(5))
        let circleOut = LayoutArrangement.compute(
            items5,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .arc,
                region: region,
                order: Array(0..<5),
                rotateItemsWithGroup: true,
                arcStartAngleDegrees: -90,
                arcSweepAngleDegrees: 360,
                arcClockwise: true
            )
        )
        let r0 = hypot(Double(circleOut[0].center.x - region.midX), Double(circleOut[0].center.y - region.midY))
        for i in 1..<5 {
            let ri = hypot(Double(circleOut[i].center.x - region.midX), Double(circleOut[i].center.y - region.midY))
            XCTAssertEqual(CGFloat(ri), CGFloat(r0), accuracy: 1.0)
        }
        XCTAssertEqual(circleOut[0].angle, 0, accuracy: 0.5)

        let arcOut = LayoutArrangement.compute(
            items5,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .arc,
                region: region,
                order: Array(0..<5),
                arcStartAngleDegrees: -180,
                arcSweepAngleDegrees: 180,
                arcClockwise: true
            )
        )
        XCTAssertEqual(arcOut[0].center.y, region.midY, accuracy: 1.0)
        XCTAssertEqual(arcOut[4].center.y, region.midY, accuracy: 1.0)
        XCTAssertEqual(arcOut[2].center.x, region.midX, accuracy: 1.0)

        // 4. Cross (5 items = auto center + 4 arms)
        let crossOut = LayoutArrangement.compute(
            items5,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .cross,
                region: region,
                order: Array(0..<5),
                horizontalSpacing: 12,
                verticalSpacing: 12,
                fitSpacingToRegion: false,
                avoidOverlap: true
            )
        )
        assertItemsInsideBounds(crossOut, bounds: bounds)
        assertNoOBBOverlap(crossOut)
        XCTAssertEqual(crossOut[0].center.x, region.midX, accuracy: 0.5)
        XCTAssertEqual(crossOut[0].center.y, region.midY, accuracy: 0.5)
        XCTAssertLessThan(crossOut[1].center.y, crossOut[0].center.y)
        XCTAssertGreaterThan(crossOut[2].center.x, crossOut[0].center.x)
        XCTAssertGreaterThan(crossOut[3].center.y, crossOut[0].center.y)
        XCTAssertLessThan(crossOut[4].center.x, crossOut[0].center.x)

        // 5. Rectangle perimeter (4 corners) and universal diamond (6 items)
        let rectOut = LayoutArrangement.compute(
            Array(items5.prefix(4)),
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .rectangle, region: region, order: [0, 1, 2, 3])
        )
        XCTAssertLessThan(rectOut[0].center.x, region.midX)
        XCTAssertLessThan(rectOut[0].center.y, region.midY)
        XCTAssertGreaterThan(rectOut[1].center.x, region.midX)
        XCTAssertLessThan(rectOut[1].center.y, region.midY)
        XCTAssertGreaterThan(rectOut[2].center.x, region.midX)
        XCTAssertGreaterThan(rectOut[2].center.y, region.midY)
        XCTAssertLessThan(rectOut[3].center.x, region.midX)
        XCTAssertGreaterThan(rectOut[3].center.y, region.midY)

        let diamond6 = LayoutArrangement.compute(
            items6,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .diamond, region: region, order: Array(0..<6))
        )
        assertItemsInsideBounds(diamond6, bounds: bounds)
        XCTAssertEqual(diamond6[0].center.x, region.midX, accuracy: 0.5)
        XCTAssertEqual(diamond6[3].center.x, region.midX, accuracy: 0.5)
    }

    func testLayoutArrangementMirrorAxesOddMixedSizesOppositeTiltAndLinkedDrag() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let mixed5 = [
            LayoutItemGeometry(center: CGPoint(x: 120, y: 120), size: CGSize(width: 80, height: 44), angle: 0),
            LayoutItemGeometry(center: CGPoint(x: 720, y: 120), size: CGSize(width: 52, height: 52), angle: 0),
            LayoutItemGeometry(center: CGPoint(x: 140, y: 240), size: CGSize(width: 56, height: 56), angle: 0),
            LayoutItemGeometry(center: CGPoint(x: 700, y: 240), size: CGSize(width: 72, height: 40), angle: 0),
            LayoutItemGeometry(center: CGPoint(x: 420, y: 195), size: CGSize(width: 48, height: 48), angle: 0),
        ]

        let order = LayoutArrangement.suggestedMirrorOrder(for: mixed5, axisCoord: bounds.midX)
        XCTAssertEqual(order, [0, 1, 2, 3, 4])

        var params = LayoutArrangementParameters(
            mode: .mirror,
            region: CGRect(x: 120, y: 60, width: 604, height: 270),
            order: order,
            mirrorAxisSource: .screenCenter,
            mirrorOrientation: .vertical,
            mirrorAxisSpacing: 20,
            mirrorVerticalSpacing: 16,
            mirrorTiltAngleDegrees: 18,
            mirrorOppositeTilt: true,
            avoidOverlap: true
        )

        let baseline = LayoutArrangement.compute(mixed5, in: bounds, parameters: params)
        assertItemsInsideBounds(baseline, bounds: bounds)
        assertNoOBBOverlap(baseline)
        XCTAssertEqual(baseline[0].center.x + baseline[1].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(baseline[2].center.x + baseline[3].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(baseline[4].center.x, bounds.midX, accuracy: 0.5)
        XCTAssertEqual(baseline[0].angle, 18, accuracy: 0.1)
        XCTAssertEqual(baseline[1].angle, -18, accuracy: 0.1)
        XCTAssertEqual(baseline[4].angle, 0, accuracy: 0.1)

        // Single-side left drag moves right pair symmetrically in opposite X and same Y
        LayoutArrangement.applyMirrorDrag(itemOriginalIndex: 0, delta: CGPoint(x: -24, y: 15), to: &params, itemCount: 5)
        let afterLeftDrag = LayoutArrangement.compute(mixed5, in: bounds, parameters: params)
        XCTAssertEqual(afterLeftDrag[0].center.x - baseline[0].center.x, -24, accuracy: 0.5)
        XCTAssertEqual(afterLeftDrag[1].center.x - baseline[1].center.x, 24, accuracy: 0.5)
        XCTAssertEqual(afterLeftDrag[0].center.y - baseline[0].center.y, 15, accuracy: 0.5)
        XCTAssertEqual(afterLeftDrag[1].center.y - baseline[1].center.y, 15, accuracy: 0.5)

        // Odd center item drag remains locked on the mirror axis and moves along Y
        LayoutArrangement.applyMirrorDrag(itemOriginalIndex: 4, delta: CGPoint(x: 80, y: -18), to: &params, itemCount: 5)
        let afterCenterDrag = LayoutArrangement.compute(mixed5, in: bounds, parameters: params)
        XCTAssertEqual(afterCenterDrag[4].center.x, bounds.midX, accuracy: 0.5)
        XCTAssertEqual(afterCenterDrag[4].center.y - afterLeftDrag[4].center.y, -18, accuracy: 0.5)

        // Custom axis & region-center axis
        params.mirrorAxisSource = .custom(320)
        params.mirrorPairOffsets = []
        params.mirrorAxisSpacing = -100
        let customAxisOut = LayoutArrangement.compute(mixed5, in: bounds, parameters: params)
        assertItemsInsideBounds(customAxisOut, bounds: bounds)
        XCTAssertEqual(customAxisOut[4].center.x, 320, accuracy: 0.5)
        XCTAssertEqual(customAxisOut[0].center.x + customAxisOut[1].center.x, 640, accuracy: 0.5)
    }

    func testLayoutArrangementOrderAdjustmentPreservesOriginalIndices() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let region = CGRect(x: 300, y: 95, width: 200, height: 200)
        let items = [
            LayoutItemGeometry(center: .zero, size: CGSize(width: 50, height: 50), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 52, height: 52), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 54, height: 54), angle: 0),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 56, height: 56), angle: 0),
        ]

        let defaultOut = LayoutArrangement.compute(
            items,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .diamond, region: region, order: [0, 1, 2, 3])
        )
        let rotated = LayoutArrangement.rotatedOrder([0, 1, 2, 3], count: 4, by: 1) // [3, 0, 1, 2]
        let rotatedOut = LayoutArrangement.compute(
            items,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .diamond, region: region, order: rotated)
        )

        // Output stays aligned to original indices while placing original index 3 at Top (slot 0)
        XCTAssertEqual(rotatedOut[3].center.x, defaultOut[0].center.x, accuracy: 0.5)
        XCTAssertEqual(rotatedOut[3].center.y, defaultOut[0].center.y, accuracy: 0.5)
        XCTAssertEqual(rotatedOut[3].size.width, 56, accuracy: 0.1)
        XCTAssertEqual(rotatedOut[0].center.x, defaultOut[1].center.x, accuracy: 0.5)
        XCTAssertEqual(rotatedOut[0].size.width, 50, accuracy: 0.1)
    }

    func testLayoutArrangementHandlesDegenerateBoundsNaNAndOverlapResolution() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        XCTAssertTrue(LayoutArrangement.initial([], in: bounds, arrangement: "grid").isEmpty)
        XCTAssertTrue(LayoutArrangement.compute([], in: bounds, parameters: LayoutArrangementParameters()).isEmpty)

        let badItems = [
            LayoutItemGeometry(center: CGPoint(x: CGFloat.nan, y: CGFloat.infinity), size: CGSize(width: -10, height: 0), angle: .nan),
            LayoutItemGeometry(center: CGPoint(x: 99999, y: -99999), size: CGSize(width: 500, height: 500), angle: 725),
        ]
        let tinyBounds = CGRect(x: 10, y: 10, width: 100, height: 80)
        let safeOut = LayoutArrangement.compute(
            badItems,
            in: tinyBounds,
            parameters: LayoutArrangementParameters(
                mode: .grid,
                region: .zero,
                order: [99, -1, 0, 0],
                groupScale: .nan,
                sizeScale: .infinity,
                avoidOverlap: true
            )
        )
        XCTAssertEqual(safeOut.count, 2)
        assertItemsInsideBounds(safeOut, bounds: tinyBounds)

        // Stacked overlapping items should be separated cleanly by resolveOverlaps
        let stacked = (0..<3).map { _ in
            LayoutItemGeometry(center: CGPoint(x: 200, y: 200), size: CGSize(width: 50, height: 50), angle: 0)
        }
        let separated = LayoutArrangement.resolveOverlaps(stacked, in: bounds, minGap: 4, iterations: 24)
        assertItemsInsideBounds(separated, bounds: bounds)
        assertNoOBBOverlap(separated)
    }

    func testArrangementPanelPlacementAvoidsRegionOnSmallLandscapeScreens() {
        // iPhone 15 landscape with horizontal notch safe areas
        let container = CGRect(x: 0, y: 0, width: 844, height: 390)
        let safeInsets = UIEdgeInsets(top: 0, left: 44, bottom: 21, right: 44)
        let panelSize = LayoutArrangementPanel.computePreferredPanelSize(
            containerBounds: container,
            safeAreaInsets: safeInsets,
            isCollapsed: false
        )
        XCTAssertLessThanOrEqual(panelSize.width, container.width - safeInsets.left - safeInsets.right)
        XCTAssertLessThanOrEqual(panelSize.height, container.height - safeInsets.top - safeInsets.bottom)

        // Region on right half -> panel should dodge to left side without overlapping region
        let rightRegion = CGRect(x: 520, y: 80, width: 220, height: 220)
        let panelLeft = LayoutArrangementPanel.computePanelFrame(
            avoiding: rightRegion,
            panelSize: panelSize,
            containerBounds: container,
            safeAreaInsets: safeInsets
        )
        XCTAssertFalse(panelLeft.intersects(rightRegion))
        XCTAssertGreaterThanOrEqual(panelLeft.minX, safeInsets.left)
        XCTAssertLessThanOrEqual(panelLeft.maxY, container.height - safeInsets.bottom)

        // Region on left half -> panel should dodge to right side without overlapping region
        let leftRegion = CGRect(x: 60, y: 80, width: 220, height: 220)
        let panelRight = LayoutArrangementPanel.computePanelFrame(
            avoiding: leftRegion,
            panelSize: panelSize,
            containerBounds: container,
            safeAreaInsets: safeInsets
        )
        XCTAssertFalse(panelRight.intersects(leftRegion))
        XCTAssertLessThanOrEqual(panelRight.maxX, container.width - safeInsets.right)

        // Collapsed panel stays compact on small iPhone SE landscape (667x375)
        let seSize = LayoutArrangementPanel.computePreferredPanelSize(
            containerBounds: CGRect(x: 0, y: 0, width: 667, height: 375),
            safeAreaInsets: .zero,
            isCollapsed: true
        )
        XCTAssertEqual(seSize.height, LayoutArrangementPanel.collapsedPanelHeight)
    }

    func testLayoutArrangementGroupScaleSyncsSizeAndSpacingWhileKeepingIndependentControls() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let base = [
            LayoutItemGeometry(center: CGPoint(x: 340, y: 195), size: CGSize(width: 50, height: 40), angle: 0),
            LayoutItemGeometry(center: CGPoint(x: 504, y: 195), size: CGSize(width: 50, height: 40), angle: 0),
        ]
        let initReg = LayoutArrangement.boundingRect(of: base)

        // 1. Free mode: groupScale 1.5 scales BOTH widget size and spacing by 1.5x
        let freeBase = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .free, region: initReg, order: [0, 1]),
            initialRegion: initReg
        )
        let freeScaled = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .free, region: initReg, order: [0, 1], groupScale: 1.5),
            initialRegion: initReg
        )
        let baseSpan = freeBase[1].center.x - freeBase[0].center.x
        let scaledSpan = freeScaled[1].center.x - freeScaled[0].center.x
        XCTAssertEqual(scaledSpan, baseSpan * 1.5, accuracy: 0.5)
        XCTAssertEqual(freeScaled[0].size.width, 75, accuracy: 0.1)
        XCTAssertEqual(freeScaled[0].size.height, 60, accuracy: 0.1)

        // 2. Independent sizeScale changes size ONLY without changing center spacing
        let freeSizeOnly = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .free, region: initReg, order: [0, 1], sizeScale: 1.4),
            initialRegion: initReg
        )
        XCTAssertEqual(freeSizeOnly[1].center.x - freeSizeOnly[0].center.x, baseSpan, accuracy: 0.5)
        XCTAssertEqual(freeSizeOnly[0].size.width, 70, accuracy: 0.1)

        // 3. Independent spacing scale changes spacing ONLY without changing size
        let freeSpacingOnly = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .free, region: initReg, order: [0, 1], freeSpacingScaleX: 1.4),
            initialRegion: initReg
        )
        XCTAssertEqual(freeSpacingOnly[1].center.x - freeSpacingOnly[0].center.x, baseSpan * 1.4, accuracy: 0.5)
        XCTAssertEqual(freeSpacingOnly[0].size.width, 50, accuracy: 0.1)

        // 4. Structured grid mode: groupScale 1.5 scales both widget size and pitch
        let grid1 = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .grid, region: initReg, order: [0, 1], groupScale: 1.0, horizontalSpacing: 20, fitSpacingToRegion: false)
        )
        let grid15 = LayoutArrangement.compute(
            base,
            in: bounds,
            parameters: LayoutArrangementParameters(mode: .grid, region: initReg, order: [0, 1], groupScale: 1.5, horizontalSpacing: 20, fitSpacingToRegion: false)
        )
        XCTAssertEqual(grid15[0].size.width, grid1[0].size.width * 1.5, accuracy: 0.1)
        XCTAssertEqual(grid15[1].center.x - grid15[0].center.x, (grid1[1].center.x - grid1[0].center.x) * 1.5, accuracy: 0.5)
    }

    func testLayoutArrangementMirrorOppositeSlopeIndependentOfWidgetSelfRotation() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let items = [
            LayoutItemGeometry(center: .zero, size: CGSize(width: 64, height: 40), angle: 12),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 64, height: 40), angle: -12),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 64, height: 40), angle: 5),
            LayoutItemGeometry(center: .zero, size: CGSize(width: 64, height: 40), angle: -5),
        ]
        let reg = CGRect(x: 140, y: 80, width: 564, height: 220)
        let out = LayoutArrangement.compute(
            items,
            in: bounds,
            parameters: LayoutArrangementParameters(
                mode: .mirror,
                region: reg,
                order: [0, 1, 2, 3],
                mirrorAxisSource: .screenCenter,
                mirrorOrientation: .vertical,
                mirrorVerticalSpacing: 16,
                mirrorSlopeAngleDegrees: 25,
                mirrorTiltAngleDegrees: 0,
                mirrorOppositeTilt: true,
                avoidOverlap: true
            )
        )
        assertItemsInsideBounds(out, bounds: bounds)
        assertNoOBBOverlap(out)
        // Upper pair (0,1) further outward than lower pair (2,3), strictly symmetric around midline
        XCTAssertEqual(out[0].center.x + out[1].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(out[2].center.x + out[3].center.x, bounds.midX * 2, accuracy: 0.5)
        XCTAssertEqual(out[0].center.y, out[1].center.y, accuracy: 0.5)
        XCTAssertEqual(out[2].center.y, out[3].center.y, accuracy: 0.5)
        XCTAssertLessThan(out[0].center.x, out[2].center.x - 10)
        XCTAssertGreaterThan(out[1].center.x, out[3].center.x + 10)

        // Left & right lines have exact opposite slope angles (+25° vs -25°)
        let leftDx = out[2].center.x - out[0].center.x
        let leftDy = out[2].center.y - out[0].center.y
        let rightDx = out[3].center.x - out[1].center.x
        let rightDy = out[3].center.y - out[1].center.y
        XCTAssertEqual(leftDx, -rightDx, accuracy: 0.5)
        XCTAssertEqual(leftDy, rightDy, accuracy: 0.5)
        let measuredSlope = CGFloat(atan2(Double(leftDx), Double(leftDy)) * 180.0 / .pi)
        XCTAssertEqual(measuredSlope, 25, accuracy: 1.0)

        // Widget self-rotation angles must remain untouched by mirrorSlopeAngleDegrees
        XCTAssertEqual(out[0].angle, 12, accuracy: 0.1)
        XCTAssertEqual(out[1].angle, -12, accuracy: 0.1)
        XCTAssertEqual(out[2].angle, 5, accuracy: 0.1)
        XCTAssertEqual(out[3].angle, -5, accuracy: 0.1)
    }

    func testLayoutArrangementNonFreeModesPreserveExistingSelfRotationAngles() {
        let bounds = CGRect(x: 0, y: 0, width: 844, height: 390)
        let region = CGRect(x: 180, y: 45, width: 480, height: 300)
        let items = [
            LayoutItemGeometry(center: CGPoint(x: 200, y: 120), size: CGSize(width: 50, height: 50), angle: 15),
            LayoutItemGeometry(center: CGPoint(x: 320, y: 120), size: CGSize(width: 50, height: 50), angle: -30),
            LayoutItemGeometry(center: CGPoint(x: 440, y: 120), size: CGSize(width: 50, height: 50), angle: 45),
            LayoutItemGeometry(center: CGPoint(x: 560, y: 120), size: CGSize(width: 50, height: 50), angle: -60),
        ]

        let nonFreeModes: [LayoutArrangementMode] = [.diamond, .line, .grid, .arc, .cross, .rectangle, .mirror]
        for mode in nonFreeModes {
            let out = LayoutArrangement.compute(
                items,
                in: bounds,
                parameters: LayoutArrangementParameters(
                    mode: mode,
                    region: region,
                    order: [0, 1, 2, 3],
                    itemRotationDegrees: 0,
                    rotateItemsWithGroup: false
                )
            )
            XCTAssertEqual(out[0].angle, 15, accuracy: 0.1, "Mode \(mode.rawValue) must preserve item 0 angle")
            XCTAssertEqual(out[1].angle, -30, accuracy: 0.1, "Mode \(mode.rawValue) must preserve item 1 angle")
            XCTAssertEqual(out[2].angle, 45, accuracy: 0.1, "Mode \(mode.rawValue) must preserve item 2 angle")
            XCTAssertEqual(out[3].angle, -60, accuracy: 0.1, "Mode \(mode.rawValue) must preserve item 3 angle")
        }
    }
}
