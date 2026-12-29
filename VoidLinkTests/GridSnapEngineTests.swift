//
//  GridSnapEngineTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for GridSnapCalculator & GridSnapConfiguration.
//

import CoreGraphics
import UIKit
import XCTest
@testable import VoidLink

final class GridSnapEngineTests: XCTestCase {
    private let canvas = CGRect(x: 40, y: 20, width: 800, height: 360)

    func testCanvasRelativeGridCenterSnapping() {
        var config = GridSnapConfiguration()
        config.snapToGridEnabled = true
        config.smartGuidelinesEnabled = false
        config.gridSpacing = 16
        config.snapCenterEnabled = true
        config.snapEdgesEnabled = false
        config.snapThreshold = 6

        var state = SnapHysteresisState()
        // Grid X lines start at canvas.minX = 40: 40, 56, 72, 88, 104...
        // Proposed center at (107, 54): nearest grid X is 104 (dist 3 <= 6), nearest grid Y is 20 + 32 = 52 (dist 2 <= 6)
        let result = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 107, y: 54),
            size: CGSize(width: 60, height: 60),
            canvasBounds: canvas,
            peers: [],
            config: config,
            state: &state
        )

        XCTAssertTrue(result.didSnapX)
        XCTAssertTrue(result.didSnapY)
        XCTAssertEqual(result.snappedCenter.x, 104, accuracy: 0.001)
        XCTAssertEqual(result.snappedCenter.y, 52, accuracy: 0.001)
        XCTAssertEqual(result.xSource, .gridCenter)
        XCTAssertEqual(result.ySource, .gridCenter)
        XCTAssertTrue(result.didEnterAnyNewSnap)
    }

    func testEdgeSnappingToCanvasGrid() {
        var config = GridSnapConfiguration()
        config.snapToGridEnabled = true
        config.smartGuidelinesEnabled = false
        config.gridSpacing = 24
        config.snapCenterEnabled = false
        config.snapEdgesEnabled = true
        config.snapThreshold = 6

        var state = SnapHysteresisState()
        // Canvas origin X = 40. Grid lines: 40, 64, 88, 112...
        // Widget width = 50 (half = 25). Proposed center X = 91 -> minEdge = 66 (2pt from 64)
        let result = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 91, y: 120),
            size: CGSize(width: 50, height: 50),
            canvasBounds: canvas,
            peers: [],
            config: config,
            state: &state
        )

        XCTAssertEqual(result.xSource, .gridEdge)
        XCTAssertEqual(result.snappedCenter.x - 25, 64, accuracy: 0.001)
        XCTAssertEqual(result.verticalGuideX ?? -1, 64, accuracy: 0.001)
    }

    func testSmartGuidelinePriorityOverGridWhenBothWithinThreshold() {
        var config = GridSnapConfiguration()
        config.snapToGridEnabled = true
        config.smartGuidelinesEnabled = true
        config.gridSpacing = 16
        config.snapThreshold = 6

        // Peer center at x = 105 (1pt away from grid line 104)
        let peer = SnapTargetRect(rect: CGRect(x: 75, y: 100, width: 60, height: 60), identifier: "peerA")
        var state = SnapHysteresisState()

        let result = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 105.5, y: 200),
            size: CGSize(width: 60, height: 60),
            canvasBounds: canvas,
            peers: [peer],
            config: config,
            state: &state
        )

        XCTAssertEqual(result.xSource, .smartCenter)
        XCTAssertEqual(result.snappedCenter.x, 105, accuracy: 0.001)
    }

    func testHysteresisPreventsEdgeOscillation() {
        var config = GridSnapConfiguration()
        config.snapToGridEnabled = true
        config.smartGuidelinesEnabled = false
        config.gridSpacing = 32
        config.snapCenterEnabled = true
        config.snapEdgesEnabled = false
        config.snapThreshold = 5

        var state = SnapHysteresisState()
        // Lock onto grid line 40 + 64 = 104
        let first = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 107, y: 100),
            size: CGSize(width: 40, height: 40),
            canvasBounds: canvas,
            peers: [],
            config: config,
            state: &state
        )
        XCTAssertEqual(first.snappedCenter.x, 104, accuracy: 0.001)
        XCTAssertTrue(first.didEnterNewSnapX)

        // Slight jitter outside snapThreshold (5pt) but inside releaseThreshold (~7.25pt) stays locked
        let jitter = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 110, y: 100),
            size: CGSize(width: 40, height: 40),
            canvasBounds: canvas,
            peers: [],
            config: config,
            state: &state
        )
        XCTAssertEqual(jitter.snappedCenter.x, 104, accuracy: 0.001)
        XCTAssertFalse(jitter.didEnterNewSnapX)

        // Moving well past releaseThreshold unlocks smoothly
        let released = GridSnapCalculator.snapPosition(
            proposedCenter: CGPoint(x: 116, y: 100),
            size: CGSize(width: 40, height: 40),
            canvasBounds: canvas,
            peers: [],
            config: config,
            state: &state
        )
        XCTAssertEqual(released.snappedCenter.x, 116, accuracy: 0.001)
        XCTAssertEqual(released.xSource, .none)
    }

    func testProportionalSizeSnapPreservesExactAspectRatio() {
        var config = GridSnapConfiguration()
        config.snapToGridEnabled = true
        config.snapSizeEnabled = true
        config.gridSpacing = 16
        config.snapThreshold = 6

        var state = SnapHysteresisState()
        let originalRatio: CGFloat = 1.5 // e.g. 90 x 60
        // Proposed 94 x 62.667 -> width snaps to 96, height MUST be 96 / 1.5 = 64 (ratio preserved!)
        let result = GridSnapCalculator.snapSize(
            proposedSize: CGSize(width: 94, height: 94 / originalRatio),
            aspectRatio: originalRatio,
            minSize: CGSize(width: 24, height: 16),
            maxSize: CGSize(width: 400, height: 400),
            preserveAspectRatio: true,
            config: config,
            state: &state
        )

        XCTAssertTrue(result.didSnapWidth)
        XCTAssertEqual(result.snappedSize.width, 96, accuracy: 0.001)
        XCTAssertEqual(result.snappedSize.width / result.snappedSize.height, originalRatio, accuracy: 0.0001)
    }

    func testCustomGridSpacingClamping() {
        let low = GridSnapConfiguration(gridSpacing: 0.5)
        XCTAssertEqual(low.gridSpacing, GridSnapConfiguration.minSpacing)

        let custom = GridSnapConfiguration(gridSpacing: 20)
        XCTAssertEqual(custom.gridSpacing, 20)

        let high = GridSnapConfiguration(gridSpacing: 999)
        XCTAssertEqual(high.gridSpacing, GridSnapConfiguration.maxSpacing)
    }
}

final class LayoutGroupingAndUndoTests: XCTestCase {
    func testLayoutUndoSnapshotDetectsGroupIDAndRotationChangesForWidgetsAndLegacyLayers() {
        let baseWidget = LayoutWidgetUndoRecord(
            sequence: 1,
            zIndex: 0,
            isHidden: false,
            storedCenter: CGPoint(x: 120, y: 180),
            encodedButtonState: Data([1]),
            layoutGroupID: "group-1",
            layoutRotationDegrees: 0
        )
        let baseLegacy = LayoutLegacyLayerUndoRecord(
            name: "aButton",
            position: CGPoint(x: 200, y: 240),
            isHidden: false,
            sizeFactor: 1.0,
            opacity: 0.8,
            vibrationStyle: 0,
            layoutGroupID: "group-1",
            layoutRotationDegrees: 0
        )
        let baseSnapshot = LayoutEditorSnapshot(
            actionName: "initial",
            widgets: [baseWidget],
            legacyLayers: [baseLegacy],
            selectedGroupID: "group-1"
        )

        // Selection metadata / actionName differences must not count as layout content changes.
        let sameContentDifferentSelection = LayoutEditorSnapshot(
            actionName: "otherAction",
            widgets: [baseWidget],
            legacyLayers: [baseLegacy],
            selectedGroupID: nil
        )
        XCTAssertTrue(baseSnapshot.hasSameLayoutContent(as: sameContentDifferentSelection))

        // Changing widget group ID or rotation must be detected.
        let regroupedWidget = LayoutWidgetUndoRecord(
            sequence: 1,
            zIndex: 0,
            isHidden: false,
            storedCenter: CGPoint(x: 120, y: 180),
            encodedButtonState: Data([1]),
            layoutGroupID: "group-2",
            layoutRotationDegrees: 0
        )
        let rotatedWidget = LayoutWidgetUndoRecord(
            sequence: 1,
            zIndex: 0,
            isHidden: false,
            storedCenter: CGPoint(x: 120, y: 180),
            encodedButtonState: Data([1]),
            layoutGroupID: "group-1",
            layoutRotationDegrees: 30
        )
        XCTAssertFalse(baseSnapshot.hasSameLayoutContent(as: LayoutEditorSnapshot(
            actionName: "regroup",
            widgets: [regroupedWidget],
            legacyLayers: [baseLegacy]
        )))
        XCTAssertFalse(baseSnapshot.hasSameLayoutContent(as: LayoutEditorSnapshot(
            actionName: "rotateWidget",
            widgets: [rotatedWidget],
            legacyLayers: [baseLegacy]
        )))

        // Changing legacy layer group ID or rotation must be detected.
        let rotatedLegacy = LayoutLegacyLayerUndoRecord(
            name: "aButton",
            position: CGPoint(x: 200, y: 240),
            isHidden: false,
            sizeFactor: 1.0,
            opacity: 0.8,
            vibrationStyle: 0,
            layoutGroupID: nil,
            layoutRotationDegrees: -45
        )
        XCTAssertFalse(baseSnapshot.hasSameLayoutContent(as: LayoutEditorSnapshot(
            actionName: "ungroupAndRotateLegacy",
            widgets: [baseWidget],
            legacyLayers: [rotatedLegacy]
        )))
    }

    func testLayoutUndoRecordIfChangedRecordsSingleEntryOnlyWhenChanged() {
        let undo = LayoutUndoManager(maxHistoryCount: 10)
        let before = LayoutEditorSnapshot(
            actionName: "arrange",
            widgets: [
                LayoutWidgetUndoRecord(
                    sequence: 1,
                    zIndex: 0,
                    isHidden: false,
                    storedCenter: CGPoint(x: 100, y: 100),
                    encodedButtonState: Data([1]),
                    layoutGroupID: "grp-a",
                    layoutRotationDegrees: 0
                ),
            ],
            legacyLayers: [],
            selectedGroupID: "grp-a"
        )
        let afterChanged = LayoutEditorSnapshot(
            actionName: "arrange",
            widgets: [
                LayoutWidgetUndoRecord(
                    sequence: 1,
                    zIndex: 0,
                    isHidden: false,
                    storedCenter: CGPoint(x: 150, y: 120),
                    encodedButtonState: Data([2]),
                    layoutGroupID: "grp-a",
                    layoutRotationDegrees: 15
                ),
            ],
            legacyLayers: [],
            selectedGroupID: "grp-a"
        )

        // No-op confirmation must not create an undo record.
        XCTAssertFalse(undo.recordIfChanged(before: before, after: before))
        XCTAssertFalse(undo.canUndo)

        // Real arrangement change records exactly one undo entry preserving group metadata.
        XCTAssertTrue(undo.recordIfChanged(before: before, after: afterChanged))
        XCTAssertEqual(undo.historyCount, 1)

        // Duplicate identical before-snapshot on top is ignored.
        XCTAssertFalse(undo.recordIfChanged(before: before, after: afterChanged))
        XCTAssertEqual(undo.historyCount, 1)

        let restored = undo.performUndo { snap in
            XCTAssertEqual(snap.selectedGroupID, "grp-a")
            XCTAssertEqual(snap.widgets.first?.layoutGroupID, "grp-a")
            XCTAssertEqual(snap.widgets.first?.layoutRotationDegrees, 0)
            // Re-entrant transaction commit while restoring must be ignored.
            XCTAssertFalse(undo.recordIfChanged(before: afterChanged, after: before))
        }
        XCTAssertNotNil(restored)
        XCTAssertFalse(undo.canUndo)
    }

    #if !os(tvOS)
    func testABXYSwapMatchesExactFourFacesAndSwapsSymmetrically() {
        func makeLegacyLayer(name: String) -> CALayer {
            let layer = CALayer()
            layer.name = name
            return layer
        }

        let a = EditorSelectionTarget.legacyLayer(makeLegacyLayer(name: "aButton"))
        let b = EditorSelectionTarget.legacyLayer(makeLegacyLayer(name: "bButton"))
        let x = EditorSelectionTarget.legacyLayer(makeLegacyLayer(name: "xButton"))
        let y = EditorSelectionTarget.legacyLayer(makeLegacyLayer(name: "yButton"))
        let l1 = EditorSelectionTarget.legacyLayer(makeLegacyLayer(name: "l1Button"))

        XCTAssertNotNil(LayoutABXYSwapHelper.matchedTargets(in: [y, b, a, x]))
        XCTAssertNil(LayoutABXYSwapHelper.matchedTargets(in: [a, b, x]))
        XCTAssertNil(LayoutABXYSwapHelper.matchedTargets(in: [a, b, x, l1]))
        XCTAssertNil(LayoutABXYSwapHelper.matchedTargets(in: [a, b, x, y, l1]))

        let xboxPositions: [LayoutABXYFace: (center: CGPoint, angle: CGFloat)] = [
            .y: (CGPoint(x: 200, y: 100), 10),
            .b: (CGPoint(x: 260, y: 160), 20),
            .a: (CGPoint(x: 200, y: 220), 30),
            .x: (CGPoint(x: 140, y: 160), 40),
        ]
        let nsPositions = LayoutABXYSwapHelper.swappedPositionsAndAngles(from: xboxPositions)
        XCTAssertEqual(nsPositions[.a]?.center, xboxPositions[.b]?.center)
        XCTAssertEqual(nsPositions[.b]?.center, xboxPositions[.a]?.center)
        XCTAssertEqual(nsPositions[.x]?.center, xboxPositions[.y]?.center)
        XCTAssertEqual(nsPositions[.y]?.center, xboxPositions[.x]?.center)
        XCTAssertEqual(nsPositions[.a]?.angle, 20)
        XCTAssertEqual(nsPositions[.b]?.angle, 30)
        XCTAssertEqual(nsPositions[.x]?.angle, 10)
        XCTAssertEqual(nsPositions[.y]?.angle, 40)

        // Swapping twice is an exact involution restoring original coordinates and angles.
        let roundTrip = LayoutABXYSwapHelper.swappedPositionsAndAngles(from: nsPositions)
        for face in LayoutABXYFace.allCases {
            XCTAssertEqual(roundTrip[face]?.center, xboxPositions[face]?.center)
            XCTAssertEqual(roundTrip[face]?.angle, xboxPositions[face]?.angle)
        }
    }

    func testSelectionControllerGroupAndMultiSelectionState() {
        let controller = WidgetSelectionController()
        let layerA = CALayer()
        layerA.name = "aButton"
        let layerB = CALayer()
        layerB.name = "bButton"
        let layerX = CALayer()
        layerX.name = "xButton"

        let targetA = EditorSelectionTarget.legacyLayer(layerA)
        let targetB = EditorSelectionTarget.legacyLayer(layerB)
        let targetX = EditorSelectionTarget.legacyLayer(layerX)

        // Selecting a group with >= 2 unique members tracks activeGroupID and all members.
        controller.selectGroup(id: "grp-1", members: [targetA, targetB, targetA])
        XCTAssertEqual(controller.activeGroupID, "grp-1")
        XCTAssertEqual(controller.selectedTargets, [targetA, targetB])
        XCTAssertEqual(controller.selectedTarget, .none)

        // Single-member drill-down retains focusedSingleMemberGroupID and clears activeGroupID.
        controller.select(targetA, resetCycle: true, focusedFromGroupID: "grp-1")
        XCTAssertNil(controller.activeGroupID)
        XCTAssertEqual(controller.focusedSingleMemberGroupID, "grp-1")
        XCTAssertEqual(controller.selectedTarget, targetA)

        // Multi-selection toggle adds and removes cleanly.
        controller.isMultiSelectMode = true
        controller.setMultiSelection([targetA])
        XCTAssertTrue(controller.toggleMultiSelection(targetX))
        XCTAssertEqual(controller.selectedTargets, [targetA, targetX])
        XCTAssertFalse(controller.toggleMultiSelection(targetA))
        XCTAssertEqual(controller.selectedTargets, [targetX])

        // Clearing selection with exitMultiSelect resets all temporary selection state.
        controller.clearSelection(exitMultiSelect: true)
        XCTAssertFalse(controller.isMultiSelectMode)
        XCTAssertNil(controller.activeGroupID)
        XCTAssertNil(controller.focusedSingleMemberGroupID)
        XCTAssertTrue(controller.selectedTargets.isEmpty)
        XCTAssertEqual(controller.selectedTarget, .none)
    }
    #endif
}
