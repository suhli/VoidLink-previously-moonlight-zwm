//
//  GridSnapEngineTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for GridSnapCalculator & GridSnapConfiguration.
//

import CoreGraphics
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
