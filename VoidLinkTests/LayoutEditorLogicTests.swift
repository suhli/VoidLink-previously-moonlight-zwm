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
}
