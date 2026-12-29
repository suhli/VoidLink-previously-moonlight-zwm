//
//  LayoutArrangement.swift
//  VoidLink
//
//  Pure Foundation geometric arrangement engine for the layout editor.
//  Supports Free, Universal Diamond, Adjustable-Angle Line, Staggered Grid,
//  Circle/Arc, Cross, Rectangle Perimeter, and Symmetrical Mirror modes
//  for arbitrary mixed widgets and counts, with deterministic reordering,
//  bounds clamping, degenerate-case guards, and overlap avoidance.
//
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Core Geometry Contract

/// Pure geometry snapshot of a single layout item in editor view coordinates.
/// `angle` is measured in clockwise degrees (matching UIKit `CGAffineTransform(rotationAngle:)`).
struct LayoutItemGeometry: Equatable, Sendable {
    var center: CGPoint
    var size: CGSize
    var angle: CGFloat
}

// MARK: - Modes & Configuration

enum LayoutArrangementMode: String, CaseIterable, Equatable, Sendable {
    case free
    case diamond
    case line
    case grid
    case arc
    case cross
    case rectangle
    case mirror
}

enum LayoutMirrorAxisSource: Equatable, Sendable {
    case screenCenter
    case regionCenter
    case custom(CGFloat)
}

enum LayoutMirrorOrientation: String, CaseIterable, Equatable, Sendable {
    case vertical
    case horizontal
}

/// Temporary, non-persisted arrangement editing state.
struct LayoutArrangementParameters: Equatable, Sendable {
    var mode: LayoutArrangementMode
    var region: CGRect
    var order: [Int]

    // Scale & independent widget size
    var groupScale: CGFloat
    var sizeScale: CGFloat

    // Separated group/formation rotation vs item self-rotation (clockwise degrees)
    var groupRotationDegrees: CGFloat
    var itemRotationDegrees: CGFloat
    var rotateItemsWithGroup: Bool

    // Spacing controls
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat
    var fitSpacingToRegion: Bool

    // Free mode controls (preserves individual offsets + independent H/V spacing scale)
    var freeSpacingScaleX: CGFloat
    var freeSpacingScaleY: CGFloat
    var freeOffsets: [CGPoint]

    // Line mode controls
    var lineAngleDegrees: CGFloat

    // Grid mode controls
    var gridColumns: Int // 0 = automatic ceil(sqrt(count))
    var gridRowStagger: CGFloat // -1.0...1.0 fraction of column pitch applied to odd rows
    var gridColumnStagger: CGFloat // -1.0...1.0 fraction of row pitch applied to odd columns

    // Arc / Circle mode controls
    var arcStartAngleDegrees: CGFloat // -90 = 12 o'clock (top)
    var arcSweepAngleDegrees: CGFloat // 360 = full circle, < 360 = open arc
    var arcClockwise: Bool

    // Cross mode controls
    var crossIncludeCenter: Bool? // nil = auto (true for odd count, false for even count)

    // Mirror mode controls
    var mirrorAxisSource: LayoutMirrorAxisSource
    var mirrorOrientation: LayoutMirrorOrientation
    var mirrorAxisSpacing: CGFloat
    var mirrorVerticalSpacing: CGFloat
    var mirrorSlopeAngleDegrees: CGFloat // Opposite diagonal line angle of paired centers (independent of widget self-rotation)
    var mirrorTiltAngleDegrees: CGFloat // Paired widget self-rotation tilt
    var mirrorOppositeTilt: Bool
    var mirrorPairOffsets: [CGPoint]
    var mirrorCenterOffset: CGFloat

    // Overlap avoidance
    var avoidOverlap: Bool

    init(
        mode: LayoutArrangementMode = .free,
        region: CGRect = .zero,
        order: [Int] = [],
        groupScale: CGFloat = 1.0,
        sizeScale: CGFloat = 1.0,
        groupRotationDegrees: CGFloat = 0,
        itemRotationDegrees: CGFloat = 0,
        rotateItemsWithGroup: Bool = false,
        horizontalSpacing: CGFloat = 12,
        verticalSpacing: CGFloat = 12,
        fitSpacingToRegion: Bool = true,
        freeSpacingScaleX: CGFloat = 1.0,
        freeSpacingScaleY: CGFloat = 1.0,
        freeOffsets: [CGPoint] = [],
        lineAngleDegrees: CGFloat = 0,
        gridColumns: Int = 0,
        gridRowStagger: CGFloat = 0,
        gridColumnStagger: CGFloat = 0,
        arcStartAngleDegrees: CGFloat = -90,
        arcSweepAngleDegrees: CGFloat = 360,
        arcClockwise: Bool = true,
        crossIncludeCenter: Bool? = nil,
        mirrorAxisSource: LayoutMirrorAxisSource = .screenCenter,
        mirrorOrientation: LayoutMirrorOrientation = .vertical,
        mirrorAxisSpacing: CGFloat = 0,
        mirrorVerticalSpacing: CGFloat = 12,
        mirrorSlopeAngleDegrees: CGFloat = 0,
        mirrorTiltAngleDegrees: CGFloat = 0,
        mirrorOppositeTilt: Bool = true,
        mirrorPairOffsets: [CGPoint] = [],
        mirrorCenterOffset: CGFloat = 0,
        avoidOverlap: Bool = false
    ) {
        self.mode = mode
        self.region = region
        self.order = order
        self.groupScale = groupScale
        self.sizeScale = sizeScale
        self.groupRotationDegrees = groupRotationDegrees
        self.itemRotationDegrees = itemRotationDegrees
        self.rotateItemsWithGroup = rotateItemsWithGroup
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.fitSpacingToRegion = fitSpacingToRegion
        self.freeSpacingScaleX = freeSpacingScaleX
        self.freeSpacingScaleY = freeSpacingScaleY
        self.freeOffsets = freeOffsets
        self.lineAngleDegrees = lineAngleDegrees
        self.gridColumns = gridColumns
        self.gridRowStagger = gridRowStagger
        self.gridColumnStagger = gridColumnStagger
        self.arcStartAngleDegrees = arcStartAngleDegrees
        self.arcSweepAngleDegrees = arcSweepAngleDegrees
        self.arcClockwise = arcClockwise
        self.crossIncludeCenter = crossIncludeCenter
        self.mirrorAxisSource = mirrorAxisSource
        self.mirrorOrientation = mirrorOrientation
        self.mirrorAxisSpacing = mirrorAxisSpacing
        self.mirrorVerticalSpacing = mirrorVerticalSpacing
        self.mirrorSlopeAngleDegrees = mirrorSlopeAngleDegrees
        self.mirrorTiltAngleDegrees = mirrorTiltAngleDegrees
        self.mirrorOppositeTilt = mirrorOppositeTilt
        self.mirrorPairOffsets = mirrorPairOffsets
        self.mirrorCenterOffset = mirrorCenterOffset
        self.avoidOverlap = avoidOverlap
    }
}

// MARK: - Layout Arrangement Engine

enum LayoutArrangement {
    static let minItemDimension: CGFloat = 12
    static let defaultItemDimension: CGFloat = 48
    static let minRegionDimension: CGFloat = 44
    static let minScale: CGFloat = 0.2
    static let maxScale: CGFloat = 4.0

    // MARK: - Batch Initial Placement API (Editor Contract)

    /// Computes initial batch-insertion geometry for `items` inside `bounds`.
    /// Supported `arrangement` identifiers: `"grid"`, `"diamond"`, `"shoulders"`,
    /// `"line"`, `"circle"`, `"arc"`, `"cross"`, `"rectangle"`/`"rect"`, `"mirror"`, `"free"`.
    /// Unrecognized identifiers safely fall back to `"grid"`.
    /// Returned array always matches the input order and length.
    static func initial(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect,
        arrangement: String
    ) -> [LayoutItemGeometry] {
        guard !items.isEmpty else { return [] }
        let safeItems = items.map(sanitizeItem)
        let safeBounds = sanitizeBounds(bounds, fallbackFor: safeItems)
        let key = arrangement.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch key {
        case "diamond":
            return initialDiamond(safeItems, in: safeBounds)
        case "shoulders":
            return initialShoulders(safeItems, in: safeBounds)
        case "line":
            return initialLine(safeItems, in: safeBounds)
        case "circle":
            return initialArc(safeItems, in: safeBounds, sweep: 360)
        case "arc":
            return initialArc(safeItems, in: safeBounds, sweep: 180)
        case "cross":
            return initialCross(safeItems, in: safeBounds)
        case "rect", "rectangle":
            return initialRectangle(safeItems, in: safeBounds)
        case "mirror":
            return initialMirror(safeItems, in: safeBounds)
        case "free":
            return fitItemsInsideBounds(safeItems, bounds: safeBounds, preserveSymmetryAroundX: nil)
        case "grid":
            return initialGrid(safeItems, in: safeBounds)
        default:
            return initialGrid(safeItems, in: safeBounds)
        }
    }

    // MARK: - Full Parametric Computation

    /// Computes arranged item geometries for `baseItems` inside `layoutBounds` using `parameters`.
    /// Always returns an array with the exact same count and original index order as `baseItems`.
    static func compute(
        _ baseItems: [LayoutItemGeometry],
        in layoutBounds: CGRect,
        parameters rawParams: LayoutArrangementParameters,
        initialRegion: CGRect? = nil
    ) -> [LayoutItemGeometry] {
        guard !baseItems.isEmpty else { return [] }

        let safeBase = baseItems.map(sanitizeItem)
        let safeBounds = sanitizeBounds(layoutBounds, fallbackFor: safeBase)
        let baseRegion = sanitizeRegion(
            initialRegion ?? boundingRect(of: safeBase, fallbackBounds: safeBounds),
            in: safeBounds
        )
        let region = sanitizeRegion(
            rawParams.region.width > 0 && rawParams.region.height > 0 ? rawParams.region : baseRegion,
            in: safeBounds
        )

        let sizeScale = clampFinite(rawParams.sizeScale, min: minScale, max: maxScale, fallback: 1.0)
        let groupScale = clampFinite(rawParams.groupScale, min: minScale, max: maxScale, fallback: 1.0)
        let effectiveSizeScale = clampFinite(groupScale * sizeScale, min: minScale, max: maxScale, fallback: 1.0)
        let groupRot = normalizeAngle(rawParams.groupRotationDegrees)
        let itemRot = normalizeAngle(rawParams.itemRotationDegrees)
        let validOrder = sanitizedOrder(rawParams.order, count: safeBase.count)
        let baseAngles = safeBase.map(\.angle)

        let scaledSizes: [CGSize] = safeBase.map { item in
            let w = clampDimension(item.size.width * effectiveSizeScale, maxLimit: max(minItemDimension, safeBounds.width))
            let h = clampDimension(item.size.height * effectiveSizeScale, maxLimit: max(minItemDimension, safeBounds.height))
            return CGSize(width: w, height: h)
        }

        // Single-item fast path
        if safeBase.count == 1 {
            let item = safeBase[0]
            let size = scaledSizes[0]
            var center: CGPoint
            let angle: CGFloat

            switch rawParams.mode {
            case .free:
                let extra = rawParams.freeOffsets.first ?? .zero
                let safeExtra = CGPoint(
                    x: extra.x.isFinite ? extra.x : 0,
                    y: extra.y.isFinite ? extra.y : 0
                )
                center = CGPoint(
                    x: region.midX + safeExtra.x,
                    y: region.midY + safeExtra.y
                )
                angle = normalizeAngle(
                    item.angle + (rawParams.rotateItemsWithGroup ? groupRot : 0) + itemRot
                )
            case .mirror:
                let axisCoord = resolveMirrorAxis(
                    source: rawParams.mirrorAxisSource,
                    orientation: rawParams.mirrorOrientation,
                    layoutBounds: safeBounds,
                    region: region
                )
                let centerOff = rawParams.mirrorCenterOffset.isFinite ? rawParams.mirrorCenterOffset : 0
                if rawParams.mirrorOrientation == .vertical {
                    center = CGPoint(x: axisCoord, y: region.midY + centerOff)
                } else {
                    center = CGPoint(x: region.midX + centerOff, y: axisCoord)
                }
                angle = normalizeAngle(item.angle + itemRot)
            default:
                center = CGPoint(x: region.midX, y: region.midY)
                angle = normalizeAngle(item.angle + (rawParams.rotateItemsWithGroup ? groupRot : 0) + itemRot)
            }

            center = clampCenter(center, size: size, angle: angle, inside: safeBounds)
            return [LayoutItemGeometry(center: center, size: size, angle: angle)]
        }

        var result: [LayoutItemGeometry]
        var mirrorSymmetryAxisX: CGFloat? = nil
        var mirrorSymmetryAxisY: CGFloat? = nil

        switch rawParams.mode {
        case .free:
            result = computeFree(
                baseItems: safeBase,
                scaledSizes: scaledSizes,
                baseRegion: baseRegion,
                region: region,
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                rotateItemsWithGroup: rawParams.rotateItemsWithGroup,
                spacingScaleX: clampFinite(rawParams.freeSpacingScaleX, min: minScale, max: maxScale, fallback: 1.0),
                spacingScaleY: clampFinite(rawParams.freeSpacingScaleY, min: minScale, max: maxScale, fallback: 1.0),
                freeOffsets: rawParams.freeOffsets
            )

        case .diamond:
            result = computeDiamond(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                rotateItemsWithGroup: rawParams.rotateItemsWithGroup,
                horizontalSpacing: rawParams.horizontalSpacing,
                verticalSpacing: rawParams.verticalSpacing,
                fitSpacingToRegion: rawParams.fitSpacingToRegion
            )

        case .line:
            result = computeLine(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                lineAngle: normalizeAngle(rawParams.lineAngleDegrees),
                groupScale: groupScale,
                itemRotation: itemRot,
                alignToLine: rawParams.rotateItemsWithGroup,
                spacing: rawParams.horizontalSpacing,
                fitSpacingToRegion: rawParams.fitSpacingToRegion,
                avoidOverlap: rawParams.avoidOverlap
            )

        case .grid:
            result = computeGrid(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                columns: rawParams.gridColumns,
                horizontalSpacing: rawParams.horizontalSpacing,
                verticalSpacing: rawParams.verticalSpacing,
                fitSpacingToRegion: rawParams.fitSpacingToRegion,
                rowStagger: clampFinite(rawParams.gridRowStagger, min: -1.0, max: 1.0, fallback: 0),
                columnStagger: clampFinite(rawParams.gridColumnStagger, min: -1.0, max: 1.0, fallback: 0),
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                rotateItemsWithGroup: rawParams.rotateItemsWithGroup,
                avoidOverlap: rawParams.avoidOverlap
            )

        case .arc:
            result = computeArc(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                startAngle: normalizeAngle(rawParams.arcStartAngleDegrees),
                sweepAngle: clampFinite(rawParams.arcSweepAngleDegrees, min: 15, max: 360, fallback: 360),
                clockwise: rawParams.arcClockwise,
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                tangentialRotation: rawParams.rotateItemsWithGroup
            )

        case .cross:
            result = computeCross(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                includeCenter: rawParams.crossIncludeCenter ?? (safeBase.count % 2 == 1),
                horizontalSpacing: rawParams.horizontalSpacing,
                verticalSpacing: rawParams.verticalSpacing,
                fitSpacingToRegion: rawParams.fitSpacingToRegion,
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                rotateItemsWithGroup: rawParams.rotateItemsWithGroup,
                avoidOverlap: rawParams.avoidOverlap
            )

        case .rectangle:
            result = computeRectangle(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                region: region,
                groupScale: groupScale,
                groupRotation: groupRot,
                itemRotation: itemRot,
                rotateItemsWithGroup: rawParams.rotateItemsWithGroup
            )

        case .mirror:
            let axisCoord = resolveMirrorAxis(
                source: rawParams.mirrorAxisSource,
                orientation: rawParams.mirrorOrientation,
                layoutBounds: safeBounds,
                region: region
            )
            if rawParams.mirrorOrientation == .vertical {
                mirrorSymmetryAxisX = axisCoord
            } else {
                mirrorSymmetryAxisY = axisCoord
            }
            result = computeMirror(
                baseAngles: baseAngles,
                scaledSizes: scaledSizes,
                order: validOrder,
                layoutBounds: safeBounds,
                region: region,
                axisCoord: axisCoord,
                orientation: rawParams.mirrorOrientation,
                groupScale: groupScale,
                axisSpacing: rawParams.mirrorAxisSpacing.isFinite ? rawParams.mirrorAxisSpacing : 0,
                verticalSpacing: rawParams.mirrorVerticalSpacing.isFinite ? rawParams.mirrorVerticalSpacing : 12,
                slopeAngle: clampFinite(rawParams.mirrorSlopeAngleDegrees, min: -85, max: 85, fallback: 0),
                tiltAngle: normalizeAngle(rawParams.mirrorTiltAngleDegrees),
                oppositeTilt: rawParams.mirrorOppositeTilt,
                itemRotation: itemRot,
                pairOffsets: rawParams.mirrorPairOffsets,
                centerOffset: rawParams.mirrorCenterOffset.isFinite ? rawParams.mirrorCenterOffset : 0,
                avoidOverlap: rawParams.avoidOverlap
            )
        }

        if rawParams.avoidOverlap && rawParams.mode != .mirror && rawParams.mode != .line {
            result = resolveOverlaps(result, in: safeBounds, minGap: 0, iterations: 18)
        }

        if rawParams.mode == .mirror {
            result = clampMirrorResult(
                result,
                order: validOrder,
                bounds: safeBounds,
                orientation: rawParams.mirrorOrientation,
                axisX: mirrorSymmetryAxisX,
                axisY: mirrorSymmetryAxisY
            )
        } else {
            result = fitItemsInsideBounds(result, bounds: safeBounds, preserveSymmetryAroundX: nil)
        }

        return result
    }

    // MARK: - Helper Utilities (Order, Mirror Drag, Axis, Bounds, Overlap)

    /// Ensures `order` is a valid permutation of `0..<count`.
    static func sanitizedOrder(_ order: [Int], count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var seen = Set<Int>()
        var result: [Int] = []
        result.reserveCapacity(count)
        for idx in order where idx >= 0 && idx < count && !seen.contains(idx) {
            seen.insert(idx)
            result.append(idx)
        }
        if result.count < count {
            for idx in 0..<count where !seen.contains(idx) {
                result.append(idx)
            }
        }
        return result
    }

    /// Rotates slot order forward (`step > 0`) or backward (`step < 0`).
    /// Enables rotating ABXY or any N-item ring/diamond order without hardcoding key names.
    static func rotatedOrder(_ order: [Int], count: Int, by step: Int) -> [Int] {
        let valid = sanitizedOrder(order, count: count)
        guard valid.count > 1 else { return valid }
        let n = valid.count
        let shift = ((step % n) + n) % n
        guard shift != 0 else { return valid }
        return Array(valid[(n - shift)..<n]) + Array(valid[0..<(n - shift)])
    }

    /// Reverses the slot order.
    static func reversedOrder(_ order: [Int], count: Int) -> [Int] {
        Array(sanitizedOrder(order, count: count).reversed())
    }

    /// Swaps two slot positions in `order`.
    static func swappedOrder(_ order: [Int], count: Int, slotA: Int, slotB: Int) -> [Int] {
        var valid = sanitizedOrder(order, count: count)
        guard slotA >= 0, slotA < valid.count, slotB >= 0, slotB < valid.count, slotA != slotB else {
            return valid
        }
        valid.swapAt(slotA, slotB)
        return valid
    }

    /// Swaps primary/secondary sides inside every mirror pair `(2k, 2k+1)`.
    static func swappedMirrorSides(_ order: [Int], count: Int) -> [Int] {
        var valid = sanitizedOrder(order, count: count)
        let pairCount = valid.count / 2
        for p in 0..<pairCount {
            valid.swapAt(2 * p, 2 * p + 1)
        }
        return valid
    }

    /// Computes a geometry-based initial mirror pairing order `[L0, R0, L1, R1, ..., oddCenter?]`
    /// without relying on any hardcoded widget names.
    static func suggestedMirrorOrder(
        for items: [LayoutItemGeometry],
        axisCoord: CGFloat,
        orientation: LayoutMirrorOrientation = .vertical
    ) -> [Int] {
        let n = items.count
        guard n > 1 else { return Array(0..<n) }

        let safeAxis = axisCoord.isFinite ? axisCoord : 0
        let allSamePos: Bool = {
            let first = items[0].center
            return items.allSatisfy { abs($0.center.x - first.x) < 1 && abs($0.center.y - first.y) < 1 }
        }()

        let pairCount = n / 2
        if allSamePos {
            // Split halves `[0..<pairCount]` paired with `[pairCount..<2*pairCount]`, odd last on axis
            var out: [Int] = []
            out.reserveCapacity(n)
            for p in 0..<pairCount {
                out.append(p)
                out.append(pairCount + p)
            }
            if n % 2 == 1 {
                out.append(n - 1)
            }
            return out
        }

        var remaining = Array(0..<n)
        var centerIdx: Int?
        if n % 2 == 1 {
            centerIdx = remaining.min { a, b in
                let da = orientation == .vertical
                    ? abs(items[a].center.x - safeAxis)
                    : abs(items[a].center.y - safeAxis)
                let db = orientation == .vertical
                    ? abs(items[b].center.x - safeAxis)
                    : abs(items[b].center.y - safeAxis)
                if abs(da - db) > 0.5 { return da < db }
                return a < b
            }
            if let c = centerIdx, let pos = remaining.firstIndex(of: c) {
                remaining.remove(at: pos)
            }
        }

        // Partition remaining evenly along the mirror axis normal, then pair top-to-bottom (or left-to-right)
        remaining.sort { a, b in
            let pa = orientation == .vertical ? items[a].center.x : items[a].center.y
            let pb = orientation == .vertical ? items[b].center.x : items[b].center.y
            if abs(pa - pb) > 0.5 { return pa < pb }
            let sa = orientation == .vertical ? items[a].center.y : items[a].center.x
            let sb = orientation == .vertical ? items[b].center.y : items[b].center.x
            if abs(sa - sb) > 0.5 { return sa < sb }
            return a < b
        }

        var primarySide = Array(remaining.prefix(pairCount))
        var secondarySide = Array(remaining.suffix(pairCount))

        let sortAlongAxis: (Int, Int) -> Bool = { a, b in
            let sa = orientation == .vertical ? items[a].center.y : items[a].center.x
            let sb = orientation == .vertical ? items[b].center.y : items[b].center.x
            if abs(sa - sb) > 0.5 { return sa < sb }
            return a < b
        }
        primarySide.sort(by: sortAlongAxis)
        secondarySide.sort(by: sortAlongAxis)

        var order: [Int] = []
        order.reserveCapacity(n)
        for p in 0..<pairCount {
            order.append(primarySide[p])
            order.append(secondarySide[p])
        }
        if let c = centerIdx {
            order.append(c)
        }
        return order
    }

    /// Applies an interactive single-side canvas drag in Mirror mode so the opposite paired item
    /// moves in linked mirror symmetry, and an odd center item slides cleanly along the mirror axis.
    static func applyMirrorDrag(
        itemOriginalIndex: Int,
        delta: CGPoint,
        to parameters: inout LayoutArrangementParameters,
        itemCount: Int
    ) {
        guard itemCount > 0, delta.x.isFinite, delta.y.isFinite else { return }
        let validOrder = sanitizedOrder(parameters.order, count: itemCount)
        guard let slot = validOrder.firstIndex(of: itemOriginalIndex) else { return }

        let pairCount = itemCount / 2
        if parameters.mirrorPairOffsets.count < pairCount {
            parameters.mirrorPairOffsets.append(
                contentsOf: Array(repeating: .zero, count: pairCount - parameters.mirrorPairOffsets.count)
            )
        }

        if slot < pairCount * 2 {
            let pairIdx = slot / 2
            let isPrimary = (slot % 2 == 0)
            var offset = parameters.mirrorPairOffsets[pairIdx]
            if parameters.mirrorOrientation == .vertical {
                // offset.x = distance delta away from mirror axis; offset.y = shared Y delta
                offset.x += isPrimary ? -delta.x : delta.x
                offset.y += delta.y
            } else {
                // offset.x = shared X delta; offset.y = distance delta away from mirror axis
                offset.x += delta.x
                offset.y += isPrimary ? -delta.y : delta.y
            }
            parameters.mirrorPairOffsets[pairIdx] = offset
        } else {
            // Odd center item stays locked on the mirror axis and slides along it
            if parameters.mirrorOrientation == .vertical {
                parameters.mirrorCenterOffset += delta.y
            } else {
                parameters.mirrorCenterOffset += delta.x
            }
        }
    }

    /// Applies an interactive single-item drag in Free mode, preserving that item's individual offset.
    static func applyFreeDrag(
        itemOriginalIndex: Int,
        delta: CGPoint,
        to parameters: inout LayoutArrangementParameters,
        itemCount: Int
    ) {
        guard itemOriginalIndex >= 0, itemOriginalIndex < itemCount, delta.x.isFinite, delta.y.isFinite else {
            return
        }
        if parameters.freeOffsets.count < itemCount {
            parameters.freeOffsets.append(
                contentsOf: Array(repeating: .zero, count: itemCount - parameters.freeOffsets.count)
            )
        }
        var current = parameters.freeOffsets[itemOriginalIndex]
        current.x += delta.x
        current.y += delta.y
        parameters.freeOffsets[itemOriginalIndex] = current
    }

    /// Resolves the mirror axis coordinate (X for `.vertical`, Y for `.horizontal`).
    static func resolveMirrorAxis(
        source: LayoutMirrorAxisSource,
        orientation: LayoutMirrorOrientation,
        layoutBounds: CGRect,
        region: CGRect
    ) -> CGFloat {
        let safeBounds = layoutBounds.standardized
        let safeRegion = region.standardized
        switch source {
        case .screenCenter:
            return orientation == .vertical ? safeBounds.midX : safeBounds.midY
        case .regionCenter:
            return orientation == .vertical ? safeRegion.midX : safeRegion.midY
        case .custom(let value):
            if orientation == .vertical {
                return clampFinite(value, min: safeBounds.minX, max: safeBounds.maxX, fallback: safeBounds.midX)
            } else {
                return clampFinite(value, min: safeBounds.minY, max: safeBounds.maxY, fallback: safeBounds.midY)
            }
        }
    }

    /// Returns the union axis-aligned bounding box of `items` accounting for item rotation.
    static func boundingRect(
        of items: [LayoutItemGeometry],
        fallbackBounds: CGRect = CGRect(x: 0, y: 0, width: 320, height: 240)
    ) -> CGRect {
        guard !items.isEmpty else { return fallbackBounds.standardized }
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for item in items {
            let safe = sanitizeItem(item)
            let ext = rotatedHalfExtents(size: safe.size, angleDegrees: safe.angle)
            minX = min(minX, safe.center.x - ext.width)
            minY = min(minY, safe.center.y - ext.height)
            maxX = max(maxX, safe.center.x + ext.width)
            maxY = max(maxY, safe.center.y + ext.height)
        }

        if !minX.isFinite || !minY.isFinite || !maxX.isFinite || !maxY.isFinite {
            return fallbackBounds.standardized
        }
        return CGRect(
            x: minX,
            y: minY,
            width: max(minRegionDimension, maxX - minX),
            height: max(minRegionDimension, maxY - minY)
        )
    }

    /// Returns the axis-aligned bounding box of a single rotated item.
    static func itemBoundingRect(_ item: LayoutItemGeometry) -> CGRect {
        let safe = sanitizeItem(item)
        let ext = rotatedHalfExtents(size: safe.size, angleDegrees: safe.angle)
        return CGRect(
            x: safe.center.x - ext.width,
            y: safe.center.y - ext.height,
            width: ext.width * 2,
            height: ext.height * 2
        )
    }

    /// Exact oriented bounding box (OBB) overlap test using the Separating Axis Theorem.
    static func itemsOverlap(
        _ a: LayoutItemGeometry,
        _ b: LayoutItemGeometry,
        tolerance: CGFloat = 0.5
    ) -> Bool {
        let sa = sanitizeItem(a)
        let sb = sanitizeItem(b)
        let dx = sb.center.x - sa.center.x
        let dy = sb.center.y - sa.center.y

        let radA = Double(sa.angle) * .pi / 180.0
        let radB = Double(sb.angle) * .pi / 180.0
        let axes: [(CGFloat, CGFloat)] = [
            (CGFloat(cos(radA)), CGFloat(sin(radA))),
            (CGFloat(-sin(radA)), CGFloat(cos(radA))),
            (CGFloat(cos(radB)), CGFloat(sin(radB))),
            (CGFloat(-sin(radB)), CGFloat(cos(radB))),
        ]

        let tol = max(0, tolerance.isFinite ? tolerance : 0)
        for (ax, ay) in axes {
            let dist = abs(dx * ax + dy * ay)
            let projA = projectedHalfExtent(size: sa.size, itemAngleDegrees: sa.angle, ux: ax, uy: ay)
            let projB = projectedHalfExtent(size: sb.size, itemAngleDegrees: sb.angle, ux: ax, uy: ay)
            if dist >= projA + projB - tol {
                return false
            }
        }
        return true
    }

    /// Deterministic iterative overlap-separation pass bounded within `bounds`.
    static func resolveOverlaps(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect,
        minGap: CGFloat = 4,
        iterations: Int = 16
    ) -> [LayoutItemGeometry] {
        guard items.count > 1 else { return items }
        let safeBounds = sanitizeBounds(bounds, fallbackFor: items)
        let gap = max(0, minGap.isFinite ? minGap : 0)
        var out = items.map(sanitizeItem)
        let count = out.count
        let maxIter = max(1, min(iterations, 48))

        for _ in 0..<maxIter {
            var movedAny = false
            for i in 0..<count {
                let extI = rotatedHalfExtents(size: out[i].size, angleDegrees: out[i].angle)
                for j in (i + 1)..<count {
                    let extJ = rotatedHalfExtents(size: out[j].size, angleDegrees: out[j].angle)
                    let dx = out[j].center.x - out[i].center.x
                    let dy = out[j].center.y - out[i].center.y
                    let reqX = extI.width + extJ.width + gap
                    let reqY = extI.height + extJ.height + gap
                    let overlapX = reqX - abs(dx)
                    let overlapY = reqY - abs(dy)

                    if overlapX > 0.01 && overlapY > 0.01 {
                        movedAny = true
                        if overlapX <= overlapY {
                            let sign: CGFloat = dx >= 0 ? 1 : -1
                            let push = (overlapX * 0.5) + 0.05
                            out[i].center.x -= sign * push
                            out[j].center.x += sign * push
                        } else {
                            let sign: CGFloat = dy >= 0 ? 1 : -1
                            let push = (overlapY * 0.5) + 0.05
                            out[i].center.y -= sign * push
                            out[j].center.y += sign * push
                        }
                    }
                }
            }

            for k in 0..<count {
                out[k].center = clampCenter(
                    out[k].center,
                    size: out[k].size,
                    angle: out[k].angle,
                    inside: safeBounds
                )
            }

            if !movedAny { break }
        }
        return out
    }

    /// Normalizes an angle in degrees into `(-180, 180]`, replacing non-finite or `-0` with `0`.
    static func normalizeAngle(_ degrees: CGFloat) -> CGFloat {
        guard degrees.isFinite else { return 0 }
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a > 180 { a -= 360 }
        if a <= -180 { a += 360 }
        if abs(a) < 1e-6 { return 0 }
        return a
    }

    /// Half-width and half-height of the axis-aligned bounding box of a rotated rectangle.
    static func rotatedHalfExtents(size: CGSize, angleDegrees: CGFloat) -> CGSize {
        let w = max(minItemDimension, size.width.isFinite ? size.width : defaultItemDimension)
        let h = max(minItemDimension, size.height.isFinite ? size.height : defaultItemDimension)
        let rad = Double(normalizeAngle(angleDegrees)) * .pi / 180.0
        let c = CGFloat(abs(cos(rad)))
        let s = CGFloat(abs(sin(rad)))
        return CGSize(
            width: 0.5 * (w * c + h * s),
            height: 0.5 * (w * s + h * c)
        )
    }

    // MARK: - Initial Batch Presets

    private static func initialGrid(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let gap: CGFloat = 12
        let params = LayoutArrangementParameters(
            mode: .grid,
            region: bounds,
            order: Array(0..<items.count),
            horizontalSpacing: gap,
            verticalSpacing: gap,
            fitSpacingToRegion: false,
            gridColumns: 0,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: bounds)
    }

    private static func initialDiamond(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let n = items.count
        if n == 1 {
            let s = items[0].size
            let c = clampCenter(CGPoint(x: bounds.midX, y: bounds.midY), size: s, angle: items[0].angle, inside: bounds)
            return [LayoutItemGeometry(center: c, size: s, angle: items[0].angle)]
        }

        let maxRotW = items.map { rotatedHalfExtents(size: $0.size, angleDegrees: $0.angle).width * 2 }.max() ?? defaultItemDimension
        let maxRotH = items.map { rotatedHalfExtents(size: $0.size, angleDegrees: $0.angle).height * 2 }.max() ?? defaultItemDimension
        let gap: CGFloat = 10

        // Size diamond radii from rotated outer extents so mixed-size rotated items stay
        // strictly non-overlapping and keep exact vertical/horizontal centerline alignment.
        let scaleN: CGFloat = n > 4 ? (CGFloat(n) / 4.0) : 1.0
        var rx = (maxRotW + gap) * scaleN
        var ry = (maxRotH + gap) * scaleN

        let maxRx = max(0, (bounds.width - maxRotW) * 0.5)
        let maxRy = max(0, (bounds.height - maxRotH) * 0.5)
        rx = min(rx, maxRx)
        ry = min(ry, maxRy)

        let compactRegion = CGRect(
            x: bounds.midX - (rx + maxRotW * 0.5),
            y: bounds.midY - (ry + maxRotH * 0.5),
            width: max(minRegionDimension, rx * 2 + maxRotW),
            height: max(minRegionDimension, ry * 2 + maxRotH)
        )

        let params = LayoutArrangementParameters(
            mode: .diamond,
            region: compactRegion,
            order: Array(0..<n),
            fitSpacingToRegion: true,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: compactRegion)
    }

    private static func initialShoulders(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let n = items.count
        if n == 1 {
            let s = items[0].size
            let c = clampCenter(CGPoint(x: bounds.midX, y: bounds.midY), size: s, angle: items[0].angle, inside: bounds)
            return [LayoutItemGeometry(center: c, size: s, angle: items[0].angle)]
        }

        // Split-half pairing: `[0..<pairCount]` on left top-to-bottom, `[pairCount..<2*pairCount]` on right top-to-bottom
        // For 4 shoulder widgets `[LT, LB, RT, RB]` this yields Pair 0 `(LT <-> RT)`, Pair 1 `(LB <-> RB)`.
        let pairCount = n / 2
        var order: [Int] = []
        order.reserveCapacity(n)
        for p in 0..<pairCount {
            order.append(p)
            order.append(pairCount + p)
        }
        if n % 2 == 1 {
            order.append(n - 1)
        }

        let maxW = items.map(\.size.width).max() ?? defaultItemDimension
        let maxH = items.map(\.size.height).max() ?? defaultItemDimension
        let vGap: CGFloat = 12
        // Default ergonomic shoulder slant: upper pair (LT/RT) sits higher & further outward,
        // lower pair (LB/RB) sits lower & slightly inward, strictly mirrored across bounds.midX.
        let defaultSlopeDegrees: CGFloat = pairCount >= 2 ? 22 : 0
        let slopeRad = Double(defaultSlopeDegrees) * .pi / 180.0
        let estimatedHalfSpan = CGFloat(max(0, pairCount - 1)) * (maxH + vGap) * 0.5
        let slopeHorizontalLead = estimatedHalfSpan * CGFloat(sin(slopeRad))

        // Comfortable symmetric side margin on wide layouts, smoothly collapsing on narrow bounds
        let preferredEdgeInset = min(max(bounds.width * 0.08, 12), 68)
        let outerLeftCenterX = bounds.minX + preferredEdgeInset + maxW * 0.5
        let desiredCenterDist = max(maxW * 0.5 + 8 + slopeHorizontalLead, bounds.midX - outerLeftCenterX - slopeHorizontalLead)
        let maxCenterDist = max(0, (bounds.width - maxW) * 0.5 - slopeHorizontalLead)
        let finalCenterDist = min(desiredCenterDist, maxCenterDist)

        let totalColumnHeight = CGFloat(max(1, pairCount)) * maxH + CGFloat(max(0, pairCount - 1)) * vGap
        let preferredTopY = bounds.minY + min(max(bounds.height * 0.16, 12), 64)
        let centerY: CGFloat
        if totalColumnHeight + 24 < bounds.height {
            centerY = min(
                bounds.maxY - totalColumnHeight * 0.5,
                max(bounds.minY + totalColumnHeight * 0.5, preferredTopY + totalColumnHeight * 0.5)
            )
        } else {
            centerY = bounds.midY
        }

        let shoulderRegion = CGRect(
            x: bounds.midX - (finalCenterDist + maxW * 0.5),
            y: centerY - totalColumnHeight * 0.5,
            width: max(minRegionDimension, finalCenterDist * 2 + maxW),
            height: max(minRegionDimension, totalColumnHeight)
        )

        let params = LayoutArrangementParameters(
            mode: .mirror,
            region: shoulderRegion,
            order: order,
            fitSpacingToRegion: true,
            mirrorAxisSource: .screenCenter,
            mirrorOrientation: .vertical,
            mirrorAxisSpacing: 0,
            mirrorVerticalSpacing: vGap,
            mirrorSlopeAngleDegrees: defaultSlopeDegrees,
            mirrorTiltAngleDegrees: 0,
            mirrorOppositeTilt: true,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: shoulderRegion)
    }

    private static func initialLine(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let params = LayoutArrangementParameters(
            mode: .line,
            region: bounds,
            order: Array(0..<items.count),
            horizontalSpacing: 12,
            fitSpacingToRegion: false,
            lineAngleDegrees: 0,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: bounds)
    }

    private static func initialArc(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect,
        sweep: CGFloat
    ) -> [LayoutItemGeometry] {
        let maxW = items.map(\.size.width).max() ?? defaultItemDimension
        let maxH = items.map(\.size.height).max() ?? defaultItemDimension
        let radius = min(
            max(maxW, maxH) * max(1.1, CGFloat(items.count) * 0.34),
            min(bounds.width - maxW, bounds.height - maxH) * 0.45
        )
        let safeR = max(0, radius)
        let region = CGRect(
            x: bounds.midX - safeR - maxW * 0.5,
            y: bounds.midY - safeR - maxH * 0.5,
            width: max(minRegionDimension, safeR * 2 + maxW),
            height: max(minRegionDimension, safeR * 2 + maxH)
        )
        let params = LayoutArrangementParameters(
            mode: .arc,
            region: region,
            order: Array(0..<items.count),
            arcStartAngleDegrees: sweep >= 360 ? -90 : -180,
            arcSweepAngleDegrees: sweep,
            arcClockwise: true,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: region)
    }

    private static func initialCross(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let params = LayoutArrangementParameters(
            mode: .cross,
            region: bounds,
            order: Array(0..<items.count),
            horizontalSpacing: 12,
            verticalSpacing: 12,
            fitSpacingToRegion: false,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: bounds)
    }

    private static func initialRectangle(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let maxW = items.map(\.size.width).max() ?? defaultItemDimension
        let maxH = items.map(\.size.height).max() ?? defaultItemDimension
        let side = min(
            max(maxW, maxH) * max(2.2, CGFloat(items.count) * 0.65),
            min(bounds.width, bounds.height) * 0.72
        )
        let region = CGRect(
            x: bounds.midX - side * 0.5,
            y: bounds.midY - side * 0.5,
            width: max(minRegionDimension, side),
            height: max(minRegionDimension, side)
        )
        let params = LayoutArrangementParameters(
            mode: .rectangle,
            region: region,
            order: Array(0..<items.count),
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: region)
    }

    private static func initialMirror(
        _ items: [LayoutItemGeometry],
        in bounds: CGRect
    ) -> [LayoutItemGeometry] {
        let order = suggestedMirrorOrder(for: items, axisCoord: bounds.midX, orientation: .vertical)
        let params = LayoutArrangementParameters(
            mode: .mirror,
            region: bounds,
            order: order,
            mirrorAxisSource: .screenCenter,
            mirrorOrientation: .vertical,
            mirrorAxisSpacing: 0,
            mirrorVerticalSpacing: 12,
            avoidOverlap: true
        )
        return compute(items, in: bounds, parameters: params, initialRegion: bounds)
    }

    // MARK: - Mode Implementations

    private static func computeFree(
        baseItems: [LayoutItemGeometry],
        scaledSizes: [CGSize],
        baseRegion: CGRect,
        region: CGRect,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        rotateItemsWithGroup: Bool,
        spacingScaleX: CGFloat,
        spacingScaleY: CGFloat,
        freeOffsets: [CGPoint]
    ) -> [LayoutItemGeometry] {
        let baseCenter = CGPoint(x: baseRegion.midX, y: baseRegion.midY)
        let targetCenter = CGPoint(x: region.midX, y: region.midY)

        // Compute region resize scale ratio safely (avoiding division by zero for zero-span clusters)
        let regionScaleX = baseRegion.width > 1 ? (region.width / baseRegion.width) : 1.0
        let regionScaleY = baseRegion.height > 1 ? (region.height / baseRegion.height) : 1.0

        let rad = Double(groupRotation) * .pi / 180.0
        let cosA = CGFloat(cos(rad))
        let sinA = CGFloat(sin(rad))

        var out: [LayoutItemGeometry] = []
        out.reserveCapacity(baseItems.count)

        for i in 0..<baseItems.count {
            let item = baseItems[i]
            let dx0 = item.center.x - baseCenter.x
            let dy0 = item.center.y - baseCenter.y

            let lx = dx0 * regionScaleX * spacingScaleX * groupScale
            let ly = dy0 * regionScaleY * spacingScaleY * groupScale

            // Clockwise rotation in screen coordinates (+x right, +y down)
            let rx = lx * cosA - ly * sinA
            let ry = lx * sinA + ly * cosA

            let indOffset: CGPoint = i < freeOffsets.count ? freeOffsets[i] : .zero
            let ox = indOffset.x.isFinite ? indOffset.x : 0
            let oy = indOffset.y.isFinite ? indOffset.y : 0

            let finalCenter = CGPoint(
                x: targetCenter.x + rx + ox,
                y: targetCenter.y + ry + oy
            )
            let finalAngle = normalizeAngle(
                item.angle + (rotateItemsWithGroup ? groupRotation : 0) + itemRotation
            )
            out.append(LayoutItemGeometry(center: finalCenter, size: scaledSizes[i], angle: finalAngle))
        }
        return out
    }

    private static func computeDiamond(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        rotateItemsWithGroup: Bool,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat,
        fitSpacingToRegion: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        let maxRotW: CGFloat = {
            var m: CGFloat = defaultItemDimension
            for slot in 0..<n {
                let origIdx = order[slot]
                let approxAngle = rotateItemsWithGroup
                    ? normalizeAngle(CGFloat(slot) * 360.0 / CGFloat(max(1, n)) + groupRotation + itemRotation)
                    : normalizeAngle(baseAngles[origIdx] + itemRotation)
                m = max(m, rotatedHalfExtents(size: scaledSizes[origIdx], angleDegrees: approxAngle).width * 2)
            }
            return m
        }()
        let maxRotH: CGFloat = {
            var m: CGFloat = defaultItemDimension
            for slot in 0..<n {
                let origIdx = order[slot]
                let approxAngle = rotateItemsWithGroup
                    ? normalizeAngle(CGFloat(slot) * 360.0 / CGFloat(max(1, n)) + groupRotation + itemRotation)
                    : normalizeAngle(baseAngles[origIdx] + itemRotation)
                m = max(m, rotatedHalfExtents(size: scaledSizes[origIdx], angleDegrees: approxAngle).height * 2)
            }
            return m
        }()

        let rx: CGFloat
        let ry: CGFloat
        if fitSpacingToRegion {
            let unscaledMaxW = maxRotW / groupScale
            let unscaledMaxH = maxRotH / groupScale
            rx = max(0, (region.width - unscaledMaxW) * 0.5) * groupScale
            ry = max(0, (region.height - unscaledMaxH) * 0.5) * groupScale
        } else {
            let hGap = horizontalSpacing.isFinite ? horizontalSpacing : 12
            let vGap = verticalSpacing.isFinite ? verticalSpacing : 12
            let scaleN = n > 4 ? CGFloat(n) / 4.0 : 1.0
            rx = max(0, (maxRotW + hGap * groupScale) * scaleN)
            ry = max(0, (maxRotH + vGap * groupScale) * scaleN)
        }

        // Vertices clockwise starting from 12 o'clock (Top)
        let vertices: [CGPoint] = [
            CGPoint(x: 0, y: -ry),
            CGPoint(x: rx, y: 0),
            CGPoint(x: 0, y: ry),
            CGPoint(x: -rx, y: 0),
        ]

        let rotRad = Double(groupRotation) * .pi / 180.0
        let cosR = CGFloat(cos(rotRad))
        let sinR = CGFloat(sin(rotRad))

        for slot in 0..<n {
            let origIdx = order[slot]
            let u = 4.0 * CGFloat(slot) / CGFloat(n)
            let seg = Int(floor(u)) % 4
            let frac = u - floor(u)
            let p0 = vertices[seg]
            let p1 = vertices[(seg + 1) % 4]
            let lx = p0.x + (p1.x - p0.x) * frac
            let ly = p0.y + (p1.y - p0.y) * frac

            let rxPos = lx * cosR - ly * sinR
            let ryPos = lx * sinR + ly * cosR

            let radialAngle: CGFloat
            if hypot(Double(rxPos), Double(ryPos)) > 1e-4 {
                radialAngle = CGFloat(atan2(Double(ryPos), Double(rxPos)) * 180.0 / .pi) + 90.0
            } else {
                radialAngle = groupRotation
            }
            let angle = rotateItemsWithGroup
                ? normalizeAngle(radialAngle + itemRotation)
                : normalizeAngle(baseAngles[origIdx] + itemRotation)
            let center = CGPoint(x: region.midX + rxPos, y: region.midY + ryPos)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: angle)
        }
        return out
    }

    private static func computeLine(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        lineAngle: CGFloat,
        groupScale: CGFloat,
        itemRotation: CGFloat,
        alignToLine: Bool,
        spacing: CGFloat,
        fitSpacingToRegion: Bool,
        avoidOverlap: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        let rad = Double(lineAngle) * .pi / 180.0
        let ux = CGFloat(cos(rad))
        let uy = CGFloat(sin(rad))

        var slotAngles: [CGFloat] = []
        slotAngles.reserveCapacity(n)
        var halfProjs: [CGFloat] = []
        halfProjs.reserveCapacity(n)
        for slot in 0..<n {
            let origIdx = order[slot]
            let angle = alignToLine
                ? normalizeAngle(lineAngle + itemRotation)
                : normalizeAngle(baseAngles[origIdx] + itemRotation)
            slotAngles.append(angle)
            let size = scaledSizes[origIdx]
            halfProjs.append(projectedHalfExtent(size: size, itemAngleDegrees: angle, ux: ux, uy: uy))
        }

        let gap: CGFloat
        if fitSpacingToRegion && n > 1 {
            let halfW = region.width * 0.5
            let halfH = region.height * 0.5
            let tx = abs(ux) > 1e-5 ? (halfW / abs(ux)) : CGFloat.greatestFiniteMagnitude
            let ty = abs(uy) > 1e-5 ? (halfH / abs(uy)) : CGFloat.greatestFiniteMagnitude
            let halfChord = min(tx, ty) * groupScale
            let totalChord = max(0, halfChord * 2)
            let sumExtents = halfProjs.reduce(0) { $0 + $1 * 2 }
            let rawGap = (totalChord - sumExtents) / CGFloat(n - 1)
            gap = avoidOverlap ? max(0, rawGap) : rawGap
        } else {
            let baseGap = spacing.isFinite ? spacing : 12
            gap = (avoidOverlap ? max(0, baseGap) : baseGap) * groupScale
        }

        var positions: [CGFloat] = Array(repeating: 0, count: n)
        for slot in 1..<n {
            positions[slot] = positions[slot - 1] + halfProjs[slot - 1] + gap + halfProjs[slot]
        }
        // Center the line extent symmetrically around region center
        let minEdge = positions[0] - halfProjs[0]
        let maxEdge = positions[n - 1] + halfProjs[n - 1]
        let midShift = (minEdge + maxEdge) * 0.5

        for slot in 0..<n {
            let origIdx = order[slot]
            let s = positions[slot] - midShift
            let center = CGPoint(x: region.midX + ux * s, y: region.midY + uy * s)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: slotAngles[slot])
        }
        return out
    }

    private static func computeGrid(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        columns requestedCols: Int,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat,
        fitSpacingToRegion: Bool,
        rowStagger: CGFloat,
        columnStagger: CGFloat,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        rotateItemsWithGroup: Bool,
        avoidOverlap: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        let cols: Int
        if requestedCols > 0 {
            cols = min(requestedCols, n)
        } else {
            cols = max(1, Int(ceil(sqrt(Double(n)))))
        }
        let rows = (n + cols - 1) / cols

        var slotAngles: [CGFloat] = []
        slotAngles.reserveCapacity(n)
        for slot in 0..<n {
            let origIdx = order[slot]
            slotAngles.append(normalizeAngle(
                baseAngles[origIdx] + (rotateItemsWithGroup ? groupRotation : 0) + itemRotation
            ))
        }

        // Compute per-column max width and per-row max height (handles mixed sizes & preserved angles without overlap)
        var colWidths = Array(repeating: CGFloat(0), count: cols)
        var rowHeights = Array(repeating: CGFloat(0), count: rows)
        for slot in 0..<n {
            let r = slot / cols
            let c = slot % cols
            let ext = rotatedHalfExtents(size: scaledSizes[order[slot]], angleDegrees: slotAngles[slot])
            colWidths[c] = max(colWidths[c], ext.width * 2)
            rowHeights[r] = max(rowHeights[r], ext.height * 2)
        }

        let sumColW = colWidths.reduce(0, +)
        let sumRowH = rowHeights.reduce(0, +)

        let hGap: CGFloat
        let vGap: CGFloat
        if fitSpacingToRegion {
            let rawHGap = cols > 1 ? ((region.width * groupScale - sumColW) / CGFloat(cols - 1)) : 0
            let rawVGap = rows > 1 ? ((region.height * groupScale - sumRowH) / CGFloat(rows - 1)) : 0
            hGap = avoidOverlap ? max(0, rawHGap) : rawHGap
            vGap = avoidOverlap ? max(0, rawVGap) : rawVGap
        } else {
            let baseH = horizontalSpacing.isFinite ? horizontalSpacing : 12
            let baseV = verticalSpacing.isFinite ? verticalSpacing : 12
            hGap = (avoidOverlap ? max(0, baseH) : baseH) * groupScale
            vGap = (avoidOverlap ? max(0, baseV) : baseV) * groupScale
        }

        var colCenters = Array(repeating: CGFloat(0), count: cols)
        var cursorX: CGFloat = 0
        for c in 0..<cols {
            colCenters[c] = cursorX + colWidths[c] * 0.5
            cursorX += colWidths[c] + hGap
        }
        let totalW = max(0, cursorX - hGap)
        for c in 0..<cols { colCenters[c] -= totalW * 0.5 }

        var rowCenters = Array(repeating: CGFloat(0), count: rows)
        var cursorY: CGFloat = 0
        for r in 0..<rows {
            rowCenters[r] = cursorY + rowHeights[r] * 0.5
            cursorY += rowHeights[r] + vGap
        }
        let totalH = max(0, cursorY - vGap)
        for r in 0..<rows { rowCenters[r] -= totalH * 0.5 }

        let avgPitchX: CGFloat = cols > 1
            ? (colCenters[cols - 1] - colCenters[0]) / CGFloat(cols - 1)
            : (colWidths[0] + max(0, hGap))
        let avgPitchY: CGFloat = rows > 1
            ? (rowCenters[rows - 1] - rowCenters[0]) / CGFloat(rows - 1)
            : (rowHeights[0] + max(0, vGap))

        var localPoints = Array(repeating: CGPoint.zero, count: n)
        for slot in 0..<n {
            let r = slot / cols
            let c = slot % cols
            var x = colCenters[c]
            var y = rowCenters[r]

            // Center-align incomplete last row symmetrically
            let rowStart = r * cols
            let countInRow = min(cols, n - rowStart)
            if countInRow < cols && countInRow > 0 {
                let usedSpanStart = colCenters[0] - colWidths[0] * 0.5
                let usedSpanEnd = colCenters[countInRow - 1] + colWidths[countInRow - 1] * 0.5
                let usedMid = (usedSpanStart + usedSpanEnd) * 0.5
                x -= usedMid
            }

            if r % 2 == 1 {
                x += rowStagger * avgPitchX
            }
            if c % 2 == 1 {
                y += columnStagger * avgPitchY
            }
            localPoints[slot] = CGPoint(x: x, y: y)
        }

        // Re-center after stagger so the grid remains centered on region.center
        let minLX = localPoints.map(\.x).min() ?? 0
        let maxLX = localPoints.map(\.x).max() ?? 0
        let minLY = localPoints.map(\.y).min() ?? 0
        let maxLY = localPoints.map(\.y).max() ?? 0
        let centerOffsetX = (minLX + maxLX) * 0.5
        let centerOffsetY = (minLY + maxLY) * 0.5

        let rotRad = Double(groupRotation) * .pi / 180.0
        let cosR = CGFloat(cos(rotRad))
        let sinR = CGFloat(sin(rotRad))

        for slot in 0..<n {
            let origIdx = order[slot]
            let lx = localPoints[slot].x - centerOffsetX
            let ly = localPoints[slot].y - centerOffsetY
            let rxPos = lx * cosR - ly * sinR
            let ryPos = lx * sinR + ly * cosR
            let center = CGPoint(x: region.midX + rxPos, y: region.midY + ryPos)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: slotAngles[slot])
        }
        return out
    }

    private static func computeArc(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        startAngle: CGFloat,
        sweepAngle: CGFloat,
        clockwise: Bool,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        tangentialRotation: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        let maxW = scaledSizes.map(\.width).max() ?? defaultItemDimension
        let maxH = scaledSizes.map(\.height).max() ?? defaultItemDimension
        let unscaledMaxW = maxW / groupScale
        let unscaledMaxH = maxH / groupScale

        let rx = max(0, (region.width - unscaledMaxW) * 0.5) * groupScale
        let ry = max(0, (region.height - unscaledMaxH) * 0.5) * groupScale

        let isFullCircle = abs(sweepAngle - 360) < 0.01
        let step = isFullCircle ? (360.0 / CGFloat(n)) : (sweepAngle / CGFloat(max(1, n - 1)))
        let dir: CGFloat = clockwise ? 1.0 : -1.0

        for slot in 0..<n {
            let origIdx = order[slot]
            let thetaDeg = startAngle + groupRotation + dir * step * CGFloat(slot)
            let thetaRad = Double(thetaDeg) * .pi / 180.0
            let lx = rx * CGFloat(cos(thetaRad))
            let ly = ry * CGFloat(sin(thetaRad))

            let tangentAngle = thetaDeg + (clockwise ? 90.0 : -90.0)
            let angle = tangentialRotation
                ? normalizeAngle(tangentAngle + itemRotation)
                : normalizeAngle(baseAngles[origIdx] + itemRotation)
            let center = CGPoint(x: region.midX + lx, y: region.midY + ly)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: angle)
        }
        return out
    }

    private static func computeCross(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        includeCenter: Bool,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat,
        fitSpacingToRegion: Bool,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        rotateItemsWithGroup: Bool,
        avoidOverlap: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        var slotAngles: [CGFloat] = []
        slotAngles.reserveCapacity(n)
        for slot in 0..<n {
            let origIdx = order[slot]
            slotAngles.append(normalizeAngle(
                baseAngles[origIdx] + (rotateItemsWithGroup ? groupRotation : 0) + itemRotation
            ))
        }

        let extOfSlot: (Int) -> CGSize = { slot in
            rotatedHalfExtents(size: scaledSizes[order[slot]], angleDegrees: slotAngles[slot])
        }

        // Arms: 0=Top(0,-1), 1=Right(1,0), 2=Bottom(0,1), 3=Left(-1,0)
        var armSlots: [[Int]] = [[], [], [], []]
        let startSlot = includeCenter ? 1 : 0
        for slot in startSlot..<n {
            let arm = (slot - startSlot) % 4
            armSlots[arm].append(slot)
        }

        let centerExt = includeCenter ? extOfSlot(0) : CGSize.zero
        let maxRingsX = max(armSlots[1].count, armSlots[3].count)
        let maxRingsY = max(armSlots[0].count, armSlots[2].count)

        var localPoints = Array(repeating: CGPoint.zero, count: n)
        if includeCenter {
            localPoints[0] = .zero
        }

        let halfRegionW = region.width * 0.5 * groupScale
        let halfRegionH = region.height * 0.5 * groupScale
        let explicitHGap = (avoidOverlap ? max(0, horizontalSpacing) : horizontalSpacing) * groupScale
        let explicitVGap = (avoidOverlap ? max(0, verticalSpacing) : verticalSpacing) * groupScale

        // Place each arm radially outward from center
        let directions: [CGPoint] = [
            CGPoint(x: 0, y: -1), // Top
            CGPoint(x: 1, y: 0),  // Right
            CGPoint(x: 0, y: 1),  // Bottom
            CGPoint(x: -1, y: 0), // Left
        ]

        for arm in 0..<4 {
            let slots = armSlots[arm]
            guard !slots.isEmpty else { continue }
            let isHorizontal = (arm == 1 || arm == 3)
            let dir = directions[arm]

            let armItemHalfs: [CGFloat] = slots.map { slot in
                let e = extOfSlot(slot)
                return isHorizontal ? e.width : e.height
            }
            let centerHalf = isHorizontal ? centerExt.width : centerExt.height

            let armGap: CGFloat
            if fitSpacingToRegion {
                let halfBudget = isHorizontal ? halfRegionW : halfRegionH
                let sumArmSizes = armItemHalfs.reduce(0) { $0 + $1 * 2 }
                let ringCount = max(1, isHorizontal ? maxRingsX : maxRingsY)
                let rawGap: CGFloat
                if includeCenter {
                    rawGap = (halfBudget - centerHalf - sumArmSizes) / CGFloat(ringCount)
                } else {
                    // Leave a clear inner cross core when there is no center item
                    let coreHalf = (armItemHalfs.first ?? defaultItemDimension * 0.5) * 0.5
                    rawGap = (halfBudget - coreHalf - sumArmSizes) / CGFloat(ringCount)
                }
                armGap = avoidOverlap ? max(4, rawGap) : rawGap
            } else {
                armGap = isHorizontal ? explicitHGap : explicitVGap
            }

            var cursor: CGFloat
            if includeCenter {
                cursor = centerHalf + armGap
            } else {
                // Ensure opposing arms clear each other around the center of the cross
                let crossArmThickness: CGFloat = {
                    let perpArmA = isHorizontal ? armSlots[0].first : armSlots[1].first
                    let perpArmB = isHorizontal ? armSlots[2].first : armSlots[3].first
                    let extA = perpArmA.map { isHorizontal ? extOfSlot($0).width : extOfSlot($0).height } ?? 0
                    let extB = perpArmB.map { isHorizontal ? extOfSlot($0).width : extOfSlot($0).height } ?? 0
                    return max(extA, extB)
                }()
                cursor = max(crossArmThickness, 0) + armGap
            }

            for (idx, slot) in slots.enumerated() {
                let half = armItemHalfs[idx]
                let dist = cursor + half
                localPoints[slot] = CGPoint(x: dir.x * dist, y: dir.y * dist)
                cursor += half * 2 + armGap
            }
        }

        let rotRad = Double(groupRotation) * .pi / 180.0
        let cosR = CGFloat(cos(rotRad))
        let sinR = CGFloat(sin(rotRad))

        for slot in 0..<n {
            let origIdx = order[slot]
            let lp = localPoints[slot]
            let rxPos = lp.x * cosR - lp.y * sinR
            let ryPos = lp.x * sinR + lp.y * cosR
            let center = CGPoint(x: region.midX + rxPos, y: region.midY + ryPos)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: slotAngles[slot])
        }
        return out
    }

    private static func computeRectangle(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        region: CGRect,
        groupScale: CGFloat,
        groupRotation: CGFloat,
        itemRotation: CGFloat,
        rotateItemsWithGroup: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)

        let maxW = scaledSizes.map(\.width).max() ?? defaultItemDimension
        let maxH = scaledSizes.map(\.height).max() ?? defaultItemDimension
        let unscaledMaxW = maxW / groupScale
        let unscaledMaxH = maxH / groupScale
        let halfW = max(0, (region.width - unscaledMaxW) * 0.5) * groupScale
        let halfH = max(0, (region.height - unscaledMaxH) * 0.5) * groupScale

        var localPoints: [CGPoint] = []
        var edgeAngles: [CGFloat] = []
        localPoints.reserveCapacity(n)
        edgeAngles.reserveCapacity(n)

        if n == 2 {
            if halfW >= halfH {
                localPoints = [CGPoint(x: -halfW, y: 0), CGPoint(x: halfW, y: 0)]
                edgeAngles = [-90, 90]
            } else {
                localPoints = [CGPoint(x: 0, y: -halfH), CGPoint(x: 0, y: halfH)]
                edgeAngles = [0, 180]
            }
        } else if n == 3 {
            localPoints = [
                CGPoint(x: 0, y: -halfH),
                CGPoint(x: halfW, y: halfH),
                CGPoint(x: -halfW, y: halfH),
            ]
            edgeAngles = [0, 135, -135]
        } else if n == 4 {
            localPoints = [
                CGPoint(x: -halfW, y: -halfH),
                CGPoint(x: halfW, y: -halfH),
                CGPoint(x: halfW, y: halfH),
                CGPoint(x: -halfW, y: halfH),
            ]
            edgeAngles = [-45, 45, 135, -135]
        } else {
            // Perimeter arc-length walk: start at Top-Left for even N, Top-Center for odd N (preserving symmetry)
            let w = halfW * 2
            let h = halfH * 2
            let perimeter = 2 * (w + h)
            let startOffset: CGFloat = (n % 2 == 1) ? halfW : 0
            for slot in 0..<n {
                if perimeter < 1e-4 {
                    localPoints.append(.zero)
                    edgeAngles.append(0)
                    continue
                }
                let rawS = startOffset + perimeter * CGFloat(slot) / CGFloat(n)
                let s = rawS.truncatingRemainder(dividingBy: perimeter)
                if s <= w {
                    localPoints.append(CGPoint(x: -halfW + s, y: -halfH))
                    edgeAngles.append(0)
                } else if s <= w + h {
                    localPoints.append(CGPoint(x: halfW, y: -halfH + (s - w)))
                    edgeAngles.append(90)
                } else if s <= 2 * w + h {
                    localPoints.append(CGPoint(x: halfW - (s - w - h), y: halfH))
                    edgeAngles.append(180)
                } else {
                    localPoints.append(CGPoint(x: -halfW, y: halfH - (s - 2 * w - h)))
                    edgeAngles.append(-90)
                }
            }
        }

        let rotRad = Double(groupRotation) * .pi / 180.0
        let cosR = CGFloat(cos(rotRad))
        let sinR = CGFloat(sin(rotRad))

        for slot in 0..<n {
            let origIdx = order[slot]
            let lp = localPoints[slot]
            let rxPos = lp.x * cosR - lp.y * sinR
            let ryPos = lp.x * sinR + lp.y * cosR
            let angle = rotateItemsWithGroup
                ? normalizeAngle(edgeAngles[slot] + groupRotation + itemRotation)
                : normalizeAngle(baseAngles[origIdx] + itemRotation)
            let center = CGPoint(x: region.midX + rxPos, y: region.midY + ryPos)
            out[origIdx] = LayoutItemGeometry(center: center, size: scaledSizes[origIdx], angle: angle)
        }
        return out
    }

    private static func computeMirror(
        baseAngles: [CGFloat],
        scaledSizes: [CGSize],
        order: [Int],
        layoutBounds: CGRect,
        region: CGRect,
        axisCoord: CGFloat,
        orientation: LayoutMirrorOrientation,
        groupScale: CGFloat,
        axisSpacing: CGFloat,
        verticalSpacing: CGFloat,
        slopeAngle: CGFloat,
        tiltAngle: CGFloat,
        oppositeTilt: Bool,
        itemRotation: CGFloat,
        pairOffsets: [CGPoint],
        centerOffset: CGFloat,
        avoidOverlap: Bool
    ) -> [LayoutItemGeometry] {
        let n = order.count
        var out = Array(repeating: LayoutItemGeometry(center: .zero, size: .zero, angle: 0), count: n)
        let pairCount = n / 2
        let hasOddCenter = (n % 2 == 1)

        // Preserve original widget self-rotation angles; apply mirror tilt & item rotation as additive deltas
        var primaryAngles: [CGFloat] = []
        var secondaryAngles: [CGFloat] = []
        primaryAngles.reserveCapacity(pairCount)
        secondaryAngles.reserveCapacity(pairCount)
        for p in 0..<pairCount {
            let pIdx = order[2 * p]
            let sIdx = order[2 * p + 1]
            primaryAngles.append(normalizeAngle(baseAngles[pIdx] + tiltAngle + itemRotation))
            secondaryAngles.append(normalizeAngle(
                baseAngles[sIdx] + (oppositeTilt ? -tiltAngle : tiltAngle) + itemRotation
            ))
        }
        let oddCenterAngle = hasOddCenter ? normalizeAngle(baseAngles[order[n - 1]] + itemRotation) : 0

        let slopeRad = Double(slopeAngle) * .pi / 180.0
        let sinSlope = CGFloat(sin(slopeRad))
        let cosSlope = CGFloat(cos(slopeRad))

        // Slanted line unit vectors on primary & secondary sides (opposite slopes, independent of widget self-rotation)
        let primaryLineDir: (CGFloat, CGFloat) = orientation == .vertical
            ? (sinSlope, cosSlope)
            : (cosSlope, sinSlope)
        let secondaryLineDir: (CGFloat, CGFloat) = orientation == .vertical
            ? (-sinSlope, cosSlope)
            : (cosSlope, -sinSlope)

        let rowGap = (avoidOverlap ? max(4, verticalSpacing) : verticalSpacing) * groupScale

        // Compute per-pair half-extent along the slanted line direction (handles mixed sizes & angles)
        var pairHalfAlongSlope: [CGFloat] = []
        pairHalfAlongSlope.reserveCapacity(pairCount)
        for p in 0..<pairCount {
            let pIdx = order[2 * p]
            let sIdx = order[2 * p + 1]
            let pProj = projectedHalfExtent(
                size: scaledSizes[pIdx],
                itemAngleDegrees: primaryAngles[p],
                ux: primaryLineDir.0,
                uy: primaryLineDir.1
            )
            let sProj = projectedHalfExtent(
                size: scaledSizes[sIdx],
                itemAngleDegrees: secondaryAngles[p],
                ux: secondaryLineDir.0,
                uy: secondaryLineDir.1
            )
            pairHalfAlongSlope.append(max(pProj, sProj))
        }

        // Distribute pairs symmetrically along the slanted line centered at 0
        var pairSlopeCoord = Array(repeating: CGFloat(0), count: pairCount)
        if pairCount > 1 {
            for p in 1..<pairCount {
                pairSlopeCoord[p] = pairSlopeCoord[p - 1] + pairHalfAlongSlope[p - 1] + rowGap + pairHalfAlongSlope[p]
            }
            let minEdge = pairSlopeCoord[0] - pairHalfAlongSlope[0]
            let maxEdge = pairSlopeCoord[pairCount - 1] + pairHalfAlongSlope[pairCount - 1]
            let midShift = (minEdge + maxEdge) * 0.5
            for p in 0..<pairCount {
                pairSlopeCoord[p] -= midShift
            }
        }

        let maxNormalExt: CGFloat = {
            var m: CGFloat = defaultItemDimension * 0.5
            for p in 0..<pairCount {
                let pExt = rotatedHalfExtents(size: scaledSizes[order[2 * p]], angleDegrees: primaryAngles[p])
                let sExt = rotatedHalfExtents(size: scaledSizes[order[2 * p + 1]], angleDegrees: secondaryAngles[p])
                m = max(m, orientation == .vertical ? max(pExt.width, sExt.width) : max(pExt.height, sExt.height))
            }
            return m
        }()

        let oddCenterNormalExt: CGFloat = {
            guard hasOddCenter else { return 0 }
            let cExt = rotatedHalfExtents(size: scaledSizes[order[n - 1]], angleDegrees: oddCenterAngle)
            return orientation == .vertical ? cExt.width : cExt.height
        }()

        // Base distance from mirror axis derived from region size and scaled proportionally with groupScale
        let regionHalfNormal = (orientation == .vertical ? region.width : region.height) * 0.5
        let unscaledMaxNormalExt = maxNormalExt / groupScale
        let baseCenterDist = (max(unscaledMaxNormalExt + 8, regionHalfNormal - unscaledMaxNormalExt) + axisSpacing) * groupScale

        for p in 0..<pairCount {
            let pIdx = order[2 * p]
            let sIdx = order[2 * p + 1]
            let pExt = rotatedHalfExtents(size: scaledSizes[pIdx], angleDegrees: primaryAngles[p])
            let sExt = rotatedHalfExtents(size: scaledSizes[sIdx], angleDegrees: secondaryAngles[p])

            let pairOff = p < pairOffsets.count ? pairOffsets[p] : .zero
            let safeOffX = pairOff.x.isFinite ? pairOff.x : 0
            let safeOffY = pairOff.y.isFinite ? pairOff.y : 0

            let minPairClearance: CGFloat = {
                let pairNorm = orientation == .vertical ? max(pExt.width, sExt.width) : max(pExt.height, sExt.height)
                if hasOddCenter && avoidOverlap {
                    return max(pairNorm + 4, oddCenterNormalExt + pairNorm + 6)
                }
                return pairNorm + 4
            }()

            // Positive slopeAngle shifts upper/leading pairs further outward (-s * sin > 0 when s < 0)
            // and lower/trailing pairs slightly inward (-s * sin < 0 when s > 0), mirrored across axis.
            let s = pairSlopeCoord[p]
            let radialSlopeShift = -s * sinSlope
            let alongSlopeShift = s * cosSlope

            if orientation == .vertical {
                let rawDist = baseCenterDist + radialSlopeShift + safeOffX
                let dist = avoidOverlap ? max(minPairClearance, rawDist) : max(0, rawDist)
                let sharedY = region.midY + alongSlopeShift + safeOffY
                out[pIdx] = LayoutItemGeometry(
                    center: CGPoint(x: axisCoord - dist, y: sharedY),
                    size: scaledSizes[pIdx],
                    angle: primaryAngles[p]
                )
                out[sIdx] = LayoutItemGeometry(
                    center: CGPoint(x: axisCoord + dist, y: sharedY),
                    size: scaledSizes[sIdx],
                    angle: secondaryAngles[p]
                )
            } else {
                let rawDist = baseCenterDist + radialSlopeShift + safeOffY
                let dist = avoidOverlap ? max(minPairClearance, rawDist) : max(0, rawDist)
                let sharedX = region.midX + alongSlopeShift + safeOffX
                out[pIdx] = LayoutItemGeometry(
                    center: CGPoint(x: sharedX, y: axisCoord - dist),
                    size: scaledSizes[pIdx],
                    angle: primaryAngles[p]
                )
                out[sIdx] = LayoutItemGeometry(
                    center: CGPoint(x: sharedX, y: axisCoord + dist),
                    size: scaledSizes[sIdx],
                    angle: secondaryAngles[p]
                )
            }
        }

        if hasOddCenter {
            let centerIdx = order[n - 1]
            let centerPos: CGPoint
            if orientation == .vertical {
                centerPos = CGPoint(x: axisCoord, y: region.midY + centerOffset)
            } else {
                centerPos = CGPoint(x: region.midX + centerOffset, y: axisCoord)
            }
            out[centerIdx] = LayoutItemGeometry(
                center: centerPos,
                size: scaledSizes[centerIdx],
                angle: oddCenterAngle
            )
        }

        return out
    }

    // MARK: - Bounds Fitting & Symmetry-Preserving Clamping

    private static func fitItemsInsideBounds(
        _ items: [LayoutItemGeometry],
        bounds: CGRect,
        preserveSymmetryAroundX: CGFloat?
    ) -> [LayoutItemGeometry] {
        guard !items.isEmpty else { return [] }
        var out = items

        // 1. Compute union rotated AABB
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for item in out {
            let ext = rotatedHalfExtents(size: item.size, angleDegrees: item.angle)
            minX = min(minX, item.center.x - ext.width)
            maxX = max(maxX, item.center.x + ext.width)
            minY = min(minY, item.center.y - ext.height)
            maxY = max(maxY, item.center.y + ext.height)
        }

        let unionW = maxX - minX
        let unionH = maxY - minY

        // 2. If group fits by pure translation, shift together without distorting spacing
        var shiftX: CGFloat = 0
        if preserveSymmetryAroundX == nil && unionW <= bounds.width {
            if minX < bounds.minX {
                shiftX = bounds.minX - minX
            } else if maxX > bounds.maxX {
                shiftX = bounds.maxX - maxX
            }
        }

        var shiftY: CGFloat = 0
        if unionH <= bounds.height {
            if minY < bounds.minY {
                shiftY = bounds.minY - minY
            } else if maxY > bounds.maxY {
                shiftY = bounds.maxY - maxY
            }
        }

        if abs(shiftX) > 1e-5 || abs(shiftY) > 1e-5 {
            for i in 0..<out.count {
                out[i].center.x += shiftX
                out[i].center.y += shiftY
            }
        }

        // 3. If group exceeds bounds width or height, compress centers proportionally before hard clamping
        if unionW > bounds.width {
            let centerXs = out.map(\.center.x)
            let cMin = centerXs.min() ?? bounds.midX
            let cMax = centerXs.max() ?? bounds.midX
            let cSpan = cMax - cMin
            if cSpan > 1e-3 {
                let maxHalfW = out.map { rotatedHalfExtents(size: $0.size, angleDegrees: $0.angle).width }.max() ?? 0
                let availSpan = max(0, bounds.width - maxHalfW * 2)
                let scale = min(1, availSpan / cSpan)
                let cMid = (cMin + cMax) * 0.5
                for i in 0..<out.count {
                    out[i].center.x = bounds.midX + (out[i].center.x - cMid) * scale
                }
            }
        }

        if unionH > bounds.height {
            let centerYs = out.map(\.center.y)
            let cMin = centerYs.min() ?? bounds.midY
            let cMax = centerYs.max() ?? bounds.midY
            let cSpan = cMax - cMin
            if cSpan > 1e-3 {
                let maxHalfH = out.map { rotatedHalfExtents(size: $0.size, angleDegrees: $0.angle).height }.max() ?? 0
                let availSpan = max(0, bounds.height - maxHalfH * 2)
                let scale = min(1, availSpan / cSpan)
                let cMid = (cMin + cMax) * 0.5
                for i in 0..<out.count {
                    out[i].center.y = bounds.midY + (out[i].center.y - cMid) * scale
                }
            }
        }

        // 4. Final hard per-item clamp so zero items ever escape bounds (even rotated oversized degenerate items)
        for i in 0..<out.count {
            let ext = rotatedHalfExtents(size: out[i].size, angleDegrees: out[i].angle)
            let rotW = ext.width * 2
            let rotH = ext.height * 2
            if rotW > bounds.width + 0.01 || rotH > bounds.height + 0.01 {
                let scaleX = rotW > 1e-4 ? (bounds.width / rotW) : 1
                let scaleY = rotH > 1e-4 ? (bounds.height / rotH) : 1
                let fit = min(1, min(scaleX, scaleY))
                if fit < 1 {
                    out[i].size = CGSize(
                        width: max(minItemDimension, out[i].size.width * fit),
                        height: max(minItemDimension, out[i].size.height * fit)
                    )
                }
            }
            out[i].center = clampCenter(out[i].center, size: out[i].size, angle: out[i].angle, inside: bounds)
        }
        return out
    }

    private static func clampMirrorResult(
        _ items: [LayoutItemGeometry],
        order: [Int],
        bounds: CGRect,
        orientation: LayoutMirrorOrientation,
        axisX: CGFloat?,
        axisY: CGFloat?
    ) -> [LayoutItemGeometry] {
        var out = items
        let n = order.count
        let pairCount = n / 2

        for p in 0..<pairCount {
            let pIdx = order[2 * p]
            let sIdx = order[2 * p + 1]
            let pExt = rotatedHalfExtents(size: out[pIdx].size, angleDegrees: out[pIdx].angle)
            let sExt = rotatedHalfExtents(size: out[sIdx].size, angleDegrees: out[sIdx].angle)

            if orientation == .vertical, let ax = axisX {
                let maxLeftDist = (ax - bounds.minX) - pExt.width
                let maxRightDist = (bounds.maxX - ax) - sExt.width
                let maxSymDist = min(maxLeftDist, maxRightDist)
                let currentDist = max(0, ax - out[pIdx].center.x)

                if maxSymDist >= 0 {
                    let symDist = min(currentDist, maxSymDist)
                    out[pIdx].center.x = ax - symDist
                    out[sIdx].center.x = ax + symDist
                }
                // Keep shared Y aligned when clamping vertically
                let minY = bounds.minY + max(pExt.height, sExt.height)
                let maxY = bounds.maxY - max(pExt.height, sExt.height)
                let sharedY: CGFloat = minY <= maxY
                    ? min(max(out[pIdx].center.y, minY), maxY)
                    : bounds.midY
                out[pIdx].center.y = sharedY
                out[sIdx].center.y = sharedY
            } else if orientation == .horizontal, let ay = axisY {
                let maxTopDist = (ay - bounds.minY) - pExt.height
                let maxBottomDist = (bounds.maxY - ay) - sExt.height
                let maxSymDist = min(maxTopDist, maxBottomDist)
                let currentDist = max(0, ay - out[pIdx].center.y)

                if maxSymDist >= 0 {
                    let symDist = min(currentDist, maxSymDist)
                    out[pIdx].center.y = ay - symDist
                    out[sIdx].center.y = ay + symDist
                }
                let minX = bounds.minX + max(pExt.width, sExt.width)
                let maxX = bounds.maxX - max(pExt.width, sExt.width)
                let sharedX: CGFloat = minX <= maxX
                    ? min(max(out[pIdx].center.x, minX), maxX)
                    : bounds.midX
                out[pIdx].center.x = sharedX
                out[sIdx].center.x = sharedX
            }

            // Guarantee strict bounds containment even for extreme off-center custom axes
            out[pIdx].center = clampCenter(out[pIdx].center, size: out[pIdx].size, angle: out[pIdx].angle, inside: bounds)
            out[sIdx].center = clampCenter(out[sIdx].center, size: out[sIdx].size, angle: out[sIdx].angle, inside: bounds)
        }

        if n % 2 == 1 {
            let cIdx = order[n - 1]
            out[cIdx].center = clampCenter(out[cIdx].center, size: out[cIdx].size, angle: out[cIdx].angle, inside: bounds)
        }

        return out
    }

    // MARK: - Low-Level Sanitization & Geometry Primitives

    private static func projectedHalfExtent(
        size: CGSize,
        itemAngleDegrees: CGFloat,
        ux: CGFloat,
        uy: CGFloat
    ) -> CGFloat {
        let rad = Double(normalizeAngle(itemAngleDegrees)) * .pi / 180.0
        let c = CGFloat(cos(rad))
        let s = CGFloat(sin(rad))
        // Local item axes: e1 = (c, s), e2 = (-s, c)
        let dot1 = abs(ux * c + uy * s)
        let dot2 = abs(ux * (-s) + uy * c)
        return 0.5 * size.width * dot1 + 0.5 * size.height * dot2
    }

    private static func clampCenter(
        _ center: CGPoint,
        size: CGSize,
        angle: CGFloat,
        inside bounds: CGRect
    ) -> CGPoint {
        let ext = rotatedHalfExtents(size: size, angleDegrees: angle)
        let minX = bounds.minX + ext.width
        let maxX = bounds.maxX - ext.width
        let minY = bounds.minY + ext.height
        let maxY = bounds.maxY - ext.height

        let cx = center.x.isFinite ? center.x : bounds.midX
        let cy = center.y.isFinite ? center.y : bounds.midY

        let finalX: CGFloat = minX <= maxX ? min(max(cx, minX), maxX) : bounds.midX
        let finalY: CGFloat = minY <= maxY ? min(max(cy, minY), maxY) : bounds.midY
        return CGPoint(x: finalX, y: finalY)
    }

    private static func sanitizeItem(_ item: LayoutItemGeometry) -> LayoutItemGeometry {
        let cx = item.center.x.isFinite ? item.center.x : 0
        let cy = item.center.y.isFinite ? item.center.y : 0
        let w = clampDimension(item.size.width, maxLimit: 4096)
        let h = clampDimension(item.size.height, maxLimit: 4096)
        let a = normalizeAngle(item.angle)
        return LayoutItemGeometry(center: CGPoint(x: cx, y: cy), size: CGSize(width: w, height: h), angle: a)
    }

    private static func sanitizeBounds(_ bounds: CGRect, fallbackFor items: [LayoutItemGeometry]) -> CGRect {
        let std = bounds.standardized
        if std.origin.x.isFinite, std.origin.y.isFinite,
           std.width.isFinite, std.height.isFinite,
           std.width > 1, std.height > 1 {
            return std
        }
        let maxW = items.map(\.size.width).max() ?? defaultItemDimension
        let maxH = items.map(\.size.height).max() ?? defaultItemDimension
        let fallback = CGRect(
            x: 0,
            y: 0,
            width: max(320, maxW * 4),
            height: max(240, maxH * 4)
        )
        return fallback
    }

    private static func sanitizeRegion(_ region: CGRect, in bounds: CGRect) -> CGRect {
        let std = region.standardized
        guard std.origin.x.isFinite, std.origin.y.isFinite,
              std.width.isFinite, std.height.isFinite,
              std.width > 0.5, std.height > 0.5 else {
            return bounds
        }
        let w = min(max(minRegionDimension, std.width), bounds.width)
        let h = min(max(minRegionDimension, std.height), bounds.height)
        let maxX = max(bounds.minX, bounds.maxX - w)
        let maxY = max(bounds.minY, bounds.maxY - h)
        let x = min(max(std.minX, bounds.minX), maxX)
        let y = min(max(std.minY, bounds.minY), maxY)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func clampDimension(_ value: CGFloat, maxLimit: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return min(defaultItemDimension, maxLimit) }
        return min(max(value, minItemDimension), max(minItemDimension, maxLimit))
    }

    private static func clampFinite(
        _ value: CGFloat,
        min minVal: CGFloat,
        max maxVal: CGFloat,
        fallback: CGFloat
    ) -> CGFloat {
        guard value.isFinite else { return fallback }
        return min(max(value, minVal), maxVal)
    }
}
