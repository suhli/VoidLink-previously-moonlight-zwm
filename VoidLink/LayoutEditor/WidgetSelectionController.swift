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

enum EditorSelectionTarget: Equatable {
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
}

/// Non-interactive overlay rendering clear selection borders and dashed visibility outlines
/// for fully transparent components in edit mode, without altering any component's actual
/// streaming appearance or alpha.
final class EditorSelectionOverlayView: UIView {
    private let selectionBorderLayer = CAShapeLayer()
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

        selectionBorderLayer.fillColor = UIColor.clear.cgColor
        selectionBorderLayer.strokeColor = UIColor.systemTeal.cgColor
        selectionBorderLayer.lineWidth = 2.5
        selectionBorderLayer.shadowColor = UIColor.black.cgColor
        selectionBorderLayer.shadowOffset = .zero
        selectionBorderLayer.shadowOpacity = 0.65
        selectionBorderLayer.shadowRadius = 3
        layer.addSublayer(selectionBorderLayer)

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
        selectionBorderLayer.frame = bounds
        cornerHandlesLayer.frame = bounds
    }

    func update(
        selectedTarget: EditorSelectionTarget,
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
                let rect = widget.convert(widget.bounds, to: hostView)
                let radius = widget.shape == "round" ? min(rect.width, rect.height) * 0.5 : widget.layer.cornerRadius
                transparentPath.append(UIBezierPath(roundedRect: rect, cornerRadius: radius))
            }
        }
        transparentOutlinesLayer.path = transparentPath.cgPath

        // 2. Active selection border & corner handles
        let targetRect = selectedTarget.frame(in: hostView)
        if selectedTarget == .none || targetRect.isEmpty {
            selectionBorderLayer.path = nil
            cornerHandlesLayer.path = nil
            badgeContainer.isHidden = true
        } else {
            let padded = targetRect.insetBy(dx: -3, dy: -3)
            let cornerRadius: CGFloat
            switch selectedTarget {
            case .widget(let w):
                cornerRadius = w.shape == "round" ? min(padded.width, padded.height) * 0.5 : min(padded.width, padded.height) * 0.5 > w.layer.cornerRadius + 3 ? w.layer.cornerRadius + 3 : 8
                selectionBorderLayer.strokeColor = w.isFolder ? UIColor.systemYellow.cgColor : UIColor.systemTeal.cgColor
            case .legacyLayer:
                cornerRadius = selectedTarget.isCircular ? min(padded.width, padded.height) * 0.5 : 8
                selectionBorderLayer.strokeColor = UIColor.systemTeal.cgColor
            case .none:
                cornerRadius = 0
            }

            selectionBorderLayer.path = UIBezierPath(roundedRect: padded, cornerRadius: cornerRadius).cgPath

            let handles = UIBezierPath()
            let handleSize: CGFloat = 6
            let corners = [
                CGPoint(x: padded.minX, y: padded.minY),
                CGPoint(x: padded.maxX, y: padded.minY),
                CGPoint(x: padded.minX, y: padded.maxY),
                CGPoint(x: padded.maxX, y: padded.maxY),
            ]
            for pt in corners {
                handles.append(UIBezierPath(ovalIn: CGRect(
                    x: pt.x - handleSize * 0.5,
                    y: pt.y - handleSize * 0.5,
                    width: handleSize,
                    height: handleSize
                )))
            }
            cornerHandlesLayer.path = handles.cgPath

            if let text = overlapBadgeText, !text.isEmpty {
                badgeLabel.text = text
                badgeLabel.sizeToFit()
                let bw = badgeLabel.bounds.width + 12
                let bh = badgeLabel.bounds.height + 6
                let bx = min(max(padded.midX - bw * 0.5, 6), max(6, bounds.width - bw - 6))
                let by = padded.minY - bh - 6 >= 6 ? padded.minY - bh - 6 : min(bounds.height - bh - 6, padded.maxY + 6)
                badgeContainer.frame = CGRect(x: bx, y: by, width: bw, height: bh)
                badgeLabel.frame = badgeContainer.bounds
                badgeContainer.isHidden = false
            } else {
                badgeContainer.isHidden = true
            }
        }

        CATransaction.commit()
    }
}

// MARK: - Selection Coordinator

final class WidgetSelectionController {
    let resolver = OverlapSelectionResolver()
    private(set) var selectedTarget: EditorSelectionTarget = .none
    private(set) var lastCycleDecision: OverlapCycleDecision?

    init() {}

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
        if let layoutOSC {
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

            // Order front-to-back according to hostView.layer.sublayers index
            let sublayers = hostView.layer.sublayers ?? []
            let orderedLegacy = legacyCandidates
                .filter { !$0.isHidden && $0.superlayer === hostView.layer }
                .sorted { lhs, rhs in
                    let li = sublayers.firstIndex(of: lhs) ?? -1
                    let ri = sublayers.firstIndex(of: rhs) ?? -1
                    return li > ri
                }

            for layer in orderedLegacy {
                let rect = layer.convert(layer.bounds, to: hostView.layer)
                if rect.contains(point) {
                    results.append(.legacyLayer(layer))
                }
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
        } else {
            selectedTarget = .none
        }
        return (selectedTarget, decision)
    }

    func select(_ target: EditorSelectionTarget, resetCycle: Bool = true) {
        selectedTarget = target
        lastCycleDecision = nil
        if resetCycle {
            resolver.reset()
        }
    }

    func clearSelection() {
        selectedTarget = .none
        lastCycleDecision = nil
        resolver.reset()
    }
}
