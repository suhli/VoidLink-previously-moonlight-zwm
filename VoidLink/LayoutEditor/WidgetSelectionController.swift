//
//  WidgetSelectionController.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

// MARK: - Pure Overlap Cycling Resolver (UIKit-Free Logic for Unit Tests)

struct OverlapCycleDecision: Equatable {
    let selectedIdentifier: String?
    let selectedIndex: Int?
    let didCycle: Bool
    let candidateCount: Int

    init(selectedIdentifier: String?, selectedIndex: Int?, didCycle: Bool, candidateCount: Int) {
        self.selectedIdentifier = selectedIdentifier
        self.selectedIndex = selectedIndex
        self.didCycle = didCycle
        self.candidateCount = candidateCount
    }
}

final class OverlapSelectionResolver {
    var doubleTapThreshold: TimeInterval
    var locationTolerance: CGFloat

    private var lastTapLocation: CGPoint?
    private var lastTapTimestamp: TimeInterval = 0
    private var lastCandidateIds: [String] = []
    private var currentCycleIndex: Int = 0

    init(doubleTapThreshold: TimeInterval = 0.42, locationTolerance: CGFloat = 24) {
        self.doubleTapThreshold = doubleTapThreshold
        self.locationTolerance = locationTolerance
    }

    func reset() {
        lastTapLocation = nil
        lastTapTimestamp = 0
        lastCandidateIds = []
        currentCycleIndex = 0
    }

    /// Resolves which hit-tested component (ordered front-to-back) should be selected.
    /// - Single tap selects the top-most component (`index 0`).
    /// - Rapid double-tap at the same location cycles to the next underlying component without altering Z-order.
    /// - Moving outside `locationTolerance` or exceeding `doubleTapThreshold` resets cycling back to top-most.
    func resolveSelection(
        hitIdentifiersFrontToBack candidates: [String],
        at location: CGPoint,
        timestamp: TimeInterval,
        currentlySelectedIdentifier: String?
    ) -> OverlapCycleDecision {
        guard !candidates.isEmpty else {
            reset()
            return OverlapCycleDecision(selectedIdentifier: nil, selectedIndex: nil, didCycle: false, candidateCount: 0)
        }

        let withinTime = (lastTapLocation != nil) && (timestamp - lastTapTimestamp) <= doubleTapThreshold
        let withinDistance: Bool = {
            guard let prev = lastTapLocation else { return false }
            return hypot(location.x - prev.x, location.y - prev.y) <= locationTolerance
        }()

        let isRapidRepeatAtSameSpot = withinTime && withinDistance && candidates.count > 1

        let chosenIndex: Int
        let cycled: Bool

        if isRapidRepeatAtSameSpot {
            if let currentId = currentlySelectedIdentifier,
               let idxInCandidates = candidates.firstIndex(of: currentId) {
                chosenIndex = (idxInCandidates + 1) % candidates.count
            } else if lastCandidateIds == candidates {
                chosenIndex = (currentCycleIndex + 1) % candidates.count
            } else {
                chosenIndex = 1 % candidates.count
            }
            cycled = true
        } else {
            chosenIndex = 0
            cycled = false
        }

        lastTapLocation = location
        lastTapTimestamp = timestamp
        lastCandidateIds = candidates
        currentCycleIndex = chosenIndex

        let decision = OverlapCycleDecision(
            selectedIdentifier: candidates[chosenIndex],
            selectedIndex: chosenIndex,
            didCycle: cycled,
            candidateCount: candidates.count
        )
        AppLogger.shared.debug(
            .layoutSelection,
            event: "layout.selection.resolved",
            "Resolved component selection at tap location",
            fields: [
                "selected_id": .string(candidates[chosenIndex]),
                "selected_index": .int(Int64(chosenIndex)),
                "candidate_count": .int(Int64(candidates.count)),
                "did_cycle": .bool(cycled),
            ]
        )
        return decision
    }
}

// MARK: - Selectable Target Abstraction & Selection Overlay

enum EditorSelectionTarget: Equatable, Hashable {
    case none
    case widget(OnScreenWidgetView)
    case legacyLayer(CALayer)

    var identifier: String? {
        switch self {
        case .none:
            return nil
        case .widget(let w):
            return "widget:\(w.sequence)"
        case .legacyLayer(let layer):
            return "legacy:\(layer.name ?? "")"
        }
    }

    var centerInHostView: CGPoint {
        switch self {
        case .none:
            return .zero
        case .widget(let w):
            return w.storedCenter
        case .legacyLayer(let layer):
            return layer.position
        }
    }

    var unrotatedSize: CGSize {
        switch self {
        case .none:
            return .zero
        case .widget(let w):
            return w.bounds.size
        case .legacyLayer(let layer):
            return layer.bounds.size
        }
    }

    var layoutGroupID: String? {
        get {
            let raw: String?
            switch self {
            case .none:
                raw = nil
            case .widget(let w):
                raw = w.layoutGroupID
            case .legacyLayer(let layer):
                raw = layer.layoutGroupID
            }
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        nonmutating set {
            let normalized: String? = {
                guard let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                    return nil
                }
                return trimmed
            }()
            switch self {
            case .none:
                break
            case .widget(let w):
                w.layoutGroupID = normalized
            case .legacyLayer(let layer):
                layer.layoutGroupID = normalized
            }
        }
    }

    var layoutRotationDegrees: CGFloat {
        get {
            switch self {
            case .none:
                return 0
            case .widget(let w):
                return w.layoutRotationDegrees
            case .legacyLayer(let layer):
                return layer.layoutRotationDegrees
            }
        }
        nonmutating set {
            switch self {
            case .none:
                break
            case .widget(let w):
                w.layoutRotationDegrees = newValue
            case .legacyLayer(let layer):
                layer.layoutRotationDegrees = newValue
            }
        }
    }

    var displayLabel: String {
        switch self {
        case .none:
            return ""
        case .widget(let w):
            let trimmed = w.widgetLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? w.cmdString : trimmed
        case .legacyLayer(let layer):
            switch layer.name ?? "" {
            case "aButton": return "A"
            case "bButton": return "B"
            case "xButton": return "X"
            case "yButton": return "Y"
            case "l1Button": return "L1"
            case "l2Button": return "L2"
            case "r1Button": return "R1"
            case "r2Button": return "R2"
            case "dPad": return "D-Pad"
            case "leftStickBackground": return "LS"
            case "rightStickBackground": return "RS"
            case "startButton": return "Start"
            case "selectButton": return "Select"
            default: return layer.name ?? ""
            }
        }
    }

    func isVisible(in hostView: UIView) -> Bool {
        switch self {
        case .none:
            return false
        case .widget(let w):
            return !w.isHidden && w.superview === hostView
        case .legacyLayer(let layer):
            return !layer.isHidden && layer.superlayer === hostView.layer
        }
    }

    func frame(in view: UIView) -> CGRect {
        switch self {
        case .none:
            return .zero
        case .widget(let w):
            return w.convert(w.bounds, to: view)
        case .legacyLayer(let layer):
            return layer.convert(layer.bounds, to: view.layer)
        }
    }

    func containsPoint(_ point: CGPoint, in view: UIView) -> Bool {
        switch self {
        case .none:
            return false
        case .widget(let w):
            return w.bounds.contains(w.convert(point, from: view))
        case .legacyLayer(let layer):
            return layer.bounds.contains(view.layer.convert(point, to: layer))
        }
    }

    func transformedBorderPath(in hostView: UIView, outset: CGFloat = 3) -> UIBezierPath? {
        let size = unrotatedSize
        guard size.width > 0, size.height > 0 else { return nil }
        let width = size.width + outset * 2
        let height = size.height + outset * 2
        let localRect = CGRect(x: -width * 0.5, y: -height * 0.5, width: width, height: height)
        let cornerRadius: CGFloat
        switch self {
        case .widget(let w):
            if w.shape == "round" {
                cornerRadius = min(width, height) * 0.5
            } else {
                cornerRadius = min(min(width, height) * 0.5, w.layer.cornerRadius + outset)
            }
        case .legacyLayer:
            cornerRadius = isCircular ? min(width, height) * 0.5 : 8
        case .none:
            return nil
        }
        let path = UIBezierPath(roundedRect: localRect, cornerRadius: cornerRadius)
        let visualCenter: CGPoint = {
            switch self {
            case .widget(let w):
                return w.superview === hostView ? w.center : w.storedCenter
            case .legacyLayer(let layer):
                return layer.position
            case .none:
                return .zero
            }
        }()
        let angleRadians = layoutRotationDegrees * .pi / 180.0
        var transform = CGAffineTransform(translationX: visualCenter.x, y: visualCenter.y)
        if abs(angleRadians) > 0.0001 {
            transform = transform.rotated(by: angleRadians)
        }
        path.apply(transform)
        return path
    }

    var isCircular: Bool {
        switch self {
        case .widget(let w):
            return w.shape == "round"
        case .legacyLayer(let layer):
            let name = layer.name ?? ""
            return name == "aButton" || name == "bButton" || name == "xButton" || name == "yButton"
                || name == "leftStickBackground" || name == "rightStickBackground"
        case .none:
            return false
        }
    }

    static func == (lhs: EditorSelectionTarget, rhs: EditorSelectionTarget) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.widget(let a), .widget(let b)):
            return a === b
        case (.legacyLayer(let a), .legacyLayer(let b)):
            return a === b
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .none:
            hasher.combine(0)
        case .widget(let w):
            hasher.combine(1)
            hasher.combine(ObjectIdentifier(w))
        case .legacyLayer(let layer):
            hasher.combine(2)
            hasher.combine(ObjectIdentifier(layer))
        }
    }
}

/// Non-interactive overlay rendering clear selection borders and dashed visibility outlines
/// for fully transparent components in edit mode, without altering any component's actual
/// streaming appearance or alpha.
final class EditorSelectionOverlayView: UIView {
    private let selectionBorderLayer = CAShapeLayer()
    private let groupBoundsLayer = CAShapeLayer()
    private let marqueeLayer = CAShapeLayer()
    private let cornerHandlesLayer = CAShapeLayer()
    private let transparentOutlinesLayer = CAShapeLayer()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false

        transparentOutlinesLayer.fillColor = UIColor.clear.cgColor
        transparentOutlinesLayer.strokeColor = UIColor.white.withAlphaComponent(0.45).cgColor
        transparentOutlinesLayer.lineWidth = 1.0
        transparentOutlinesLayer.lineDashPattern = [4, 3]
        layer.addSublayer(transparentOutlinesLayer)

        groupBoundsLayer.fillColor = UIColor.clear.cgColor
        groupBoundsLayer.strokeColor = UIColor.systemOrange.withAlphaComponent(0.85).cgColor
        groupBoundsLayer.lineWidth = 1.5
        groupBoundsLayer.lineDashPattern = [6, 4]
        layer.addSublayer(groupBoundsLayer)

        selectionBorderLayer.fillColor = UIColor.clear.cgColor
        selectionBorderLayer.strokeColor = UIColor.systemTeal.cgColor
        selectionBorderLayer.lineWidth = 2.5
        selectionBorderLayer.shadowColor = UIColor.black.cgColor
        selectionBorderLayer.shadowOffset = .zero
        selectionBorderLayer.shadowOpacity = 0.65
        selectionBorderLayer.shadowRadius = 3
        layer.addSublayer(selectionBorderLayer)

        marqueeLayer.fillColor = UIColor.systemTeal.withAlphaComponent(0.16).cgColor
        marqueeLayer.strokeColor = UIColor.systemTeal.cgColor
        marqueeLayer.lineWidth = 1.5
        marqueeLayer.lineDashPattern = [5, 3]
        layer.addSublayer(marqueeLayer)

        cornerHandlesLayer.fillColor = UIColor.white.cgColor
        cornerHandlesLayer.strokeColor = UIColor.systemTeal.cgColor
        cornerHandlesLayer.lineWidth = 1.5
        layer.addSublayer(cornerHandlesLayer)

        badgeContainer.isUserInteractionEnabled = false
        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        badgeContainer.layer.cornerRadius = 8
        badgeContainer.isHidden = true
        addSubview(badgeContainer)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center
        badgeContainer.addSubview(badgeLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        transparentOutlinesLayer.frame = bounds
        groupBoundsLayer.frame = bounds
        selectionBorderLayer.frame = bounds
        marqueeLayer.frame = bounds
        cornerHandlesLayer.frame = bounds
    }

    func update(
        selectedTarget: EditorSelectionTarget,
        selectedTargets: [EditorSelectionTarget] = [],
        activeGroupID: String? = nil,
        isMultiSelectMode: Bool = false,
        marqueeRect: CGRect? = nil,
        allWidgets: [OnScreenWidgetView],
        in hostView: UIView,
        overlapBadgeText: String? = nil
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. Subtle dashed outline for completely transparent widgets so they remain discoverable in edit mode
        let transparentPath = UIBezierPath()
        for widget in allWidgets where !widget.isHidden && widget.superview != nil {
            let isNearlyInvisible = abs(widget.originalBackgroundAlpha) < 0.02 && abs(widget.borderAlpha) < 0.02
            if isNearlyInvisible {
                if let rotatedPath = EditorSelectionTarget.widget(widget).transformedBorderPath(in: hostView, outset: 0) {
                    transparentPath.append(rotatedPath)
                } else {
                    let rect = widget.convert(widget.bounds, to: hostView)
                    let radius = widget.shape == "round" ? min(rect.width, rect.height) * 0.5 : widget.layer.cornerRadius
                    transparentPath.append(UIBezierPath(roundedRect: rect, cornerRadius: radius))
                }
            }
        }
        transparentOutlinesLayer.path = transparentPath.cgPath

        // 2. Marquee selection box
        if let marqueeRect, !marqueeRect.isNull, marqueeRect.width > 1 || marqueeRect.height > 1 {
            marqueeLayer.path = UIBezierPath(roundedRect: marqueeRect, cornerRadius: 4).cgPath
        } else {
            marqueeLayer.path = nil
        }

        // 3. Multi-selection or whole-group highlight
        let visibleMultiTargets = selectedTargets.filter { $0.isVisible(in: hostView) }
        if visibleMultiTargets.count >= 2 || (isMultiSelectMode && !visibleMultiTargets.isEmpty) {
            let isGroupHighlight = (activeGroupID != nil && !isMultiSelectMode)
            let accentColor = isGroupHighlight ? UIColor.systemOrange : UIColor.systemTeal
            selectionBorderLayer.strokeColor = accentColor.cgColor
            cornerHandlesLayer.strokeColor = accentColor.cgColor
            groupBoundsLayer.strokeColor = accentColor.withAlphaComponent(0.85).cgColor

            let membersPath = UIBezierPath()
            var unionRect = CGRect.null
            for member in visibleMultiTargets {
                let memberFrame = member.frame(in: hostView)
                if !memberFrame.isEmpty {
                    unionRect = unionRect.isNull ? memberFrame : unionRect.union(memberFrame)
                }
                if let memberPath = member.transformedBorderPath(in: hostView, outset: 3) {
                    membersPath.append(memberPath)
                } else if !memberFrame.isEmpty {
                    membersPath.append(UIBezierPath(roundedRect: memberFrame.insetBy(dx: -3, dy: -3), cornerRadius: 8))
                }
            }
            selectionBorderLayer.path = membersPath.cgPath

            if visibleMultiTargets.count >= 2, !unionRect.isNull, !unionRect.isEmpty {
                let groupBox = unionRect.insetBy(dx: -8, dy: -8)
                groupBoundsLayer.path = UIBezierPath(roundedRect: groupBox, cornerRadius: 10).cgPath
                cornerHandlesLayer.path = makeCornerHandlesPath(for: groupBox).cgPath
                updateBadge(text: overlapBadgeText, anchorRect: groupBox)
            } else if !unionRect.isNull, !unionRect.isEmpty {
                groupBoundsLayer.path = nil
                let padded = unionRect.insetBy(dx: -3, dy: -3)
                cornerHandlesLayer.path = makeCornerHandlesPath(for: padded).cgPath
                updateBadge(text: overlapBadgeText, anchorRect: padded)
            } else {
                groupBoundsLayer.path = nil
                cornerHandlesLayer.path = nil
                badgeContainer.isHidden = true
            }

            CATransaction.commit()
            return
        }

        // 4. Single active selection border & corner handles
        groupBoundsLayer.path = nil
        let targetRect = selectedTarget.frame(in: hostView)
        if selectedTarget == .none || targetRect.isEmpty {
            selectionBorderLayer.path = nil
            cornerHandlesLayer.path = nil
            badgeContainer.isHidden = true
        } else {
            let padded = targetRect.insetBy(dx: -3, dy: -3)
            let accentColor: UIColor
            switch selectedTarget {
            case .widget(let w):
                accentColor = w.isFolder ? .systemYellow : .systemTeal
            case .legacyLayer:
                accentColor = .systemTeal
            case .none:
                accentColor = .systemTeal
            }
            selectionBorderLayer.strokeColor = accentColor.cgColor
            cornerHandlesLayer.strokeColor = accentColor.cgColor

            if let rotatedPath = selectedTarget.transformedBorderPath(in: hostView, outset: 3) {
                selectionBorderLayer.path = rotatedPath.cgPath
            } else {
                let cornerRadius = selectedTarget.isCircular ? min(padded.width, padded.height) * 0.5 : 8
                selectionBorderLayer.path = UIBezierPath(roundedRect: padded, cornerRadius: cornerRadius).cgPath
            }

            cornerHandlesLayer.path = makeCornerHandlesPath(for: padded).cgPath
            updateBadge(text: overlapBadgeText, anchorRect: padded)
        }

        CATransaction.commit()
    }

    private func makeCornerHandlesPath(for rect: CGRect) -> UIBezierPath {
        let handles = UIBezierPath()
        let handleSize: CGFloat = 6
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        for pt in corners {
            handles.append(UIBezierPath(ovalIn: CGRect(
                x: pt.x - handleSize * 0.5,
                y: pt.y - handleSize * 0.5,
                width: handleSize,
                height: handleSize
            )))
        }
        return handles
    }

    private func updateBadge(text: String?, anchorRect: CGRect) {
        if let text, !text.isEmpty {
            badgeLabel.text = text
            badgeLabel.sizeToFit()
            let bw = badgeLabel.bounds.width + 12
            let bh = badgeLabel.bounds.height + 6
            let bx = min(max(anchorRect.midX - bw * 0.5, 6), max(6, bounds.width - bw - 6))
            let by = anchorRect.minY - bh - 6 >= 6 ? anchorRect.minY - bh - 6 : min(bounds.height - bh - 6, anchorRect.maxY + 6)
            badgeContainer.frame = CGRect(x: bx, y: by, width: bw, height: bh)
            badgeLabel.frame = badgeContainer.bounds
            badgeContainer.isHidden = false
        } else {
            badgeContainer.isHidden = true
        }
    }
}

// MARK: - Selection Coordinator

final class WidgetSelectionController {
    let resolver = OverlapSelectionResolver()
    private(set) var selectedTarget: EditorSelectionTarget = .none
    private(set) var selectedTargets: [EditorSelectionTarget] = []
    private(set) var activeGroupID: String?
    private(set) var focusedSingleMemberGroupID: String?
    var isMultiSelectMode: Bool = false
    private(set) var lastCycleDecision: OverlapCycleDecision?

    init() {}

    static func selectableLegacyLayers(
        from layoutOSC: LayoutOnScreenControls?,
        in hostView: UIView
    ) -> [CALayer] {
        guard let layoutOSC else { return [] }
        let legacyCandidates: [CALayer] = [
            layoutOSC._aButton,
            layoutOSC._bButton,
            layoutOSC._xButton,
            layoutOSC._yButton,
            layoutOSC._l1Button,
            layoutOSC._l2Button,
            layoutOSC._r1Button,
            layoutOSC._r2Button,
            layoutOSC._selectButton,
            layoutOSC._startButton,
            layoutOSC._dPadBackground,
            layoutOSC._leftStickBackground,
            layoutOSC._rightStickBackground,
        ].compactMap { $0 }

        let sublayers = hostView.layer.sublayers ?? []
        return legacyCandidates
            .filter { !$0.isHidden && $0.superlayer === hostView.layer }
            .sorted { lhs, rhs in
                let li = sublayers.firstIndex(of: lhs) ?? -1
                let ri = sublayers.firstIndex(of: rhs) ?? -1
                return li > ri
            }
    }

    /// Collects all eligible components under `point` (in `hostView` coordinates) ordered front-to-back
    /// by actual Z-order, including fully transparent custom widgets, folders, combo widgets, and Legacy OSC layers.
    func hitTestTargets(
        at point: CGPoint,
        in hostView: UIView,
        layoutOSC: LayoutOnScreenControls?
    ) -> [EditorSelectionTarget] {
        var results: [EditorSelectionTarget] = []

        // 1. Custom widgets ordered front-to-back by subview order
        for subview in hostView.subviews.reversed() {
            guard let widget = subview as? OnScreenWidgetView else { continue }
            guard !widget.isHidden else { continue }
            let localPoint = widget.convert(point, from: hostView)
            if widget.bounds.contains(localPoint) {
                results.append(.widget(widget))
            }
        }

        // 2. Legacy OSC layers (always sit behind UIView subviews on hostView.layer)
        let orderedLegacy = Self.selectableLegacyLayers(from: layoutOSC, in: hostView)
        for layer in orderedLegacy {
            let localPoint = hostView.layer.convert(point, to: layer)
            if layer.bounds.contains(localPoint) {
                results.append(.legacyLayer(layer))
            }
        }

        return results
    }

    func targetsIntersecting(
        _ rect: CGRect,
        in hostView: UIView,
        layoutOSC: LayoutOnScreenControls?
    ) -> [EditorSelectionTarget] {
        guard !rect.isNull, !rect.isEmpty else { return [] }
        var results: [EditorSelectionTarget] = []
        for subview in hostView.subviews {
            guard let widget = subview as? OnScreenWidgetView, !widget.isHidden else { continue }
            if widget.convert(widget.bounds, to: hostView).intersects(rect) {
                results.append(.widget(widget))
            }
        }
        for layer in Self.selectableLegacyLayers(from: layoutOSC, in: hostView) {
            if layer.convert(layer.bounds, to: hostView.layer).intersects(rect) {
                results.append(.legacyLayer(layer))
            }
        }
        return results
    }

    @discardableResult
    func handleTap(
        at point: CGPoint,
        timestamp: TimeInterval,
        in hostView: UIView,
        layoutOSC: LayoutOnScreenControls?
    ) -> (target: EditorSelectionTarget, decision: OverlapCycleDecision) {
        let targets = hitTestTargets(at: point, in: hostView, layoutOSC: layoutOSC)
        let ids = targets.compactMap { $0.identifier }
        let decision = resolver.resolveSelection(
            hitIdentifiersFrontToBack: ids,
            at: point,
            timestamp: timestamp,
            currentlySelectedIdentifier: selectedTarget.identifier
        )
        lastCycleDecision = decision

        if let idx = decision.selectedIndex, idx >= 0, idx < targets.count {
            selectedTarget = targets[idx]
            selectedTargets = [targets[idx]]
        } else {
            selectedTarget = .none
            selectedTargets = []
        }
        activeGroupID = nil
        focusedSingleMemberGroupID = nil
        return (selectedTarget, decision)
    }

    func select(_ target: EditorSelectionTarget, resetCycle: Bool = true, focusedFromGroupID: String? = nil) {
        selectedTarget = target
        selectedTargets = target == .none ? [] : [target]
        activeGroupID = nil
        focusedSingleMemberGroupID = target == .none ? nil : focusedFromGroupID
        lastCycleDecision = nil
        if resetCycle {
            resolver.reset()
        }
    }

    func selectGroup(id: String, members: [EditorSelectionTarget]) {
        let unique = deduplicated(members)
        guard unique.count >= 2 else {
            if let single = unique.first {
                select(single, resetCycle: true)
            } else {
                clearSelection()
            }
            return
        }
        isMultiSelectMode = false
        activeGroupID = id
        focusedSingleMemberGroupID = nil
        selectedTarget = .none
        selectedTargets = unique
        lastCycleDecision = nil
        resolver.reset()
    }

    func setMultiSelection(_ targets: [EditorSelectionTarget]) {
        let unique = deduplicated(targets)
        activeGroupID = nil
        focusedSingleMemberGroupID = nil
        selectedTargets = unique
        selectedTarget = unique.count == 1 ? unique[0] : .none
        lastCycleDecision = nil
        resolver.reset()
    }

    @discardableResult
    func toggleMultiSelection(_ target: EditorSelectionTarget) -> Bool {
        guard target != .none else { return false }
        var updated = selectedTargets
        let added: Bool
        if let idx = updated.firstIndex(of: target) {
            updated.remove(at: idx)
            added = false
        } else {
            updated.append(target)
            added = true
        }
        setMultiSelection(updated)
        return added
    }

    func clearSelection(exitMultiSelect: Bool = false) {
        selectedTarget = .none
        selectedTargets = []
        activeGroupID = nil
        focusedSingleMemberGroupID = nil
        if exitMultiSelect {
            isMultiSelectMode = false
        }
        lastCycleDecision = nil
        resolver.reset()
    }

    private func deduplicated(_ targets: [EditorSelectionTarget]) -> [EditorSelectionTarget] {
        var seen = Set<EditorSelectionTarget>()
        var result: [EditorSelectionTarget] = []
        for t in targets where t != .none {
            if seen.insert(t).inserted {
                result.append(t)
            }
        }
        return result
    }
}
