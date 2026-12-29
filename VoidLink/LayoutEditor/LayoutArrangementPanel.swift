//
//  LayoutArrangementPanel.swift
//  VoidLink
//
//  Interactive temporary arrangement panel and transparent canvas overlay
//  for the layout editor. Provides real-time preview, region move/resize/redraw,
//  anti-occlusion floating controls adapted for small landscape screens,
//  single-side linked mirror dragging, and arbitrary slot/pair reordering.
//
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

#if !os(tvOS)

private final class ArrangementControlScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UISlider {
            return false
        }
        return true
    }
}

private enum RegionHandle: CaseIterable {
    case topLeft, top, topRight
    case right
    case bottomRight, bottom, bottomLeft
    case left
}

private enum CanvasDragSession {
    case none
    case moveRegion(startRegion: CGRect, startPoint: CGPoint)
    case resizeRegion(handle: RegionHandle, startRegion: CGRect, startPoint: CGPoint)
    case redrawRegion(anchor: CGPoint)
    case dragFreeItem(originalIndex: Int, lastPoint: CGPoint)
    case dragMirrorItem(originalIndex: Int, lastPoint: CGPoint)
    case dragMirrorAxis
}

@MainActor
final class LayoutArrangementPanel: UIView {
    nonisolated static let edgePadding: CGFloat = 8
    nonisolated static let collapsedPanelHeight: CGFloat = 44

    // MARK: - Immutable Input & Callbacks

    private let originalItems: [LayoutItemGeometry]
    private let itemLabels: [String]
    private let initialLayoutBounds: CGRect
    private let initialRegion: CGRect
    private let onPreview: ([LayoutItemGeometry]) -> Void
    private let onFinish: (Bool) -> Void

    // MARK: - Temporary Editing State (Never Persisted)

    private var activeLayoutBounds: CGRect
    private var parameters: LayoutArrangementParameters
    private var currentPreview: [LayoutItemGeometry]
    private var didFinish = false

    private var isCollapsed = false
    private var isRedrawRegionMode = false
    private var manualPanelOrigin: CGPoint?
    private var panelDragStartOrigin: CGPoint = .zero
    private var pendingSwapSlot: Int?
    private var canvasDrag: CanvasDragSession = .none
    private var marqueeRect: CGRect?
    private var lastContainerSize: CGSize = .zero

    // MARK: - Canvas Overlay Views & Layers

    private let canvasOverlayView = UIView()
    private let regionFillLayer = CAShapeLayer()
    private let regionBorderLayer = CAShapeLayer()
    private let regionHandlesLayer = CAShapeLayer()
    private let mirrorLinksLayer = CAShapeLayer()
    private let mirrorAxisLayer = CAShapeLayer()
    private let marqueeLayer = CAShapeLayer()
    private var itemBadgeLabels: [UILabel] = []

    // MARK: - Floating Control Panel Views

    private let panelContainer = UIView()
    private let panelBlurView: UIVisualEffectView
    private let panelRootStack = UIStackView()

    // Header
    private let headerView = UIView()
    private let collapseButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let dodgeButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    private let headerCancelButton = UIButton(type: .system)
    private let headerApplyButton = UIButton(type: .system)

    // Mode Bar
    private let modeScrollView = UIScrollView()
    private let modeStackView = UIStackView()
    private var modeButtons: [LayoutArrangementMode: UIButton] = [:]

    // Scrollable Parameters Body
    private let bodyScrollView = ArrangementControlScrollView()
    private let bodyStackView = UIStackView()

    // Quick Region Actions Row
    private let regionActionRow = UIStackView()
    private let redrawAreaButton = UIButton(type: .system)
    private let fitAreaButton = UIButton(type: .system)
    private let avoidOverlapButton = UIButton(type: .system)

    // Dynamic Control Rows
    private let groupScaleRow = ArrangementSliderRow()
    private let sizeScaleRow = ArrangementSliderRow()
    private let groupRotateRow = ArrangementSliderRow()
    private let itemRotateRow = ArrangementSliderRow()
    private let rotateWithGroupRow = ArrangementSwitchRow()

    private let freeSpacingXRow = ArrangementSliderRow()
    private let freeSpacingYRow = ArrangementSliderRow()
    private let resetOffsetsButton = UIButton(type: .system)

    private let lineAngleRow = ArrangementSliderRow()
    private let linePresetsRow = UIStackView()

    private let spacingXRow = ArrangementSliderRow()
    private let spacingYRow = ArrangementSliderRow()

    private let gridColumnsRow = ArrangementStepperRow()
    private let gridRowStaggerRow = ArrangementSliderRow()
    private let gridColStaggerRow = ArrangementSliderRow()

    private let arcPresetsRow = UIStackView()
    private let arcStartRow = ArrangementSliderRow()
    private let arcSweepRow = ArrangementSliderRow()
    private let arcClockwiseRow = ArrangementSwitchRow()

    private let crossCenterRow = ArrangementSwitchRow()

    private let mirrorAxisRow = ArrangementSegmentedRow()
    private let mirrorOrientationRow = ArrangementSegmentedRow()
    private let mirrorAxisPosRow = ArrangementSliderRow()
    private let mirrorAxisSpacingRow = ArrangementSliderRow()
    private let mirrorVSpacingRow = ArrangementSliderRow()
    private let mirrorSlopeRow = ArrangementSliderRow()
    private let mirrorTiltRow = ArrangementSliderRow()
    private let mirrorOppositeTiltRow = ArrangementSwitchRow()
    private let mirrorHintLabel = UILabel()

    // Order / Pair Editor Section (UIView wrapper avoids nested vertical stack spacing conflict when hidden)
    private let orderSectionView = UIView()
    private let orderInnerStack = UIStackView()
    private let orderTitleLabel = UILabel()
    private let orderAction1Button = UIButton(type: .system)
    private let orderAction2Button = UIButton(type: .system)
    private let orderAction3Button = UIButton(type: .system)
    private let orderChipScrollView = UIScrollView()
    private let orderChipStackView = UIStackView()
    private let orderHintLabel = UILabel()

    // Footer (Cancel / Apply)
    private let footerRow = UIStackView()
    private let cancelButton = UIButton(type: .system)
    private let applyButton = UIButton(type: .system)

    // MARK: - Initializer (Required Editor Contract)

    init(
        frame: CGRect,
        items: [LayoutItemGeometry],
        labels: [String],
        layoutBounds: CGRect,
        onPreview: @escaping ([LayoutItemGeometry]) -> Void,
        onFinish: @escaping (Bool) -> Void
    ) {
        self.originalItems = items
        self.itemLabels = (0..<items.count).map { idx in
            if idx < labels.count {
                let trimmed = labels[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            return "#\(idx + 1)"
        }
        let resolvedBounds: CGRect = {
            let std = layoutBounds.standardized
            if std.width > 1 && std.height > 1 { return std }
            let fallback = frame.standardized
            return (fallback.width > 1 && fallback.height > 1)
                ? fallback
                : CGRect(x: 0, y: 0, width: 320, height: 240)
        }()
        self.initialLayoutBounds = resolvedBounds
        self.activeLayoutBounds = resolvedBounds

        let computedInitialRegion = LayoutArrangement.boundingRect(
            of: items,
            fallbackBounds: resolvedBounds
        ).intersection(resolvedBounds)
        let safeInitialRegion: CGRect = (computedInitialRegion.isNull || computedInitialRegion.width < 44 || computedInitialRegion.height < 44)
            ? CGRect(
                x: max(resolvedBounds.minX, min(resolvedBounds.maxX - 120, resolvedBounds.midX - 60)),
                y: max(resolvedBounds.minY, min(resolvedBounds.maxY - 120, resolvedBounds.midY - 60)),
                width: min(resolvedBounds.width, max(120, computedInitialRegion.isNull ? 160 : computedInitialRegion.width)),
                height: min(resolvedBounds.height, max(120, computedInitialRegion.isNull ? 160 : computedInitialRegion.height))
            )
            : computedInitialRegion
        self.initialRegion = safeInitialRegion
        self.parameters = LayoutArrangementParameters(
            mode: .free,
            region: safeInitialRegion,
            order: Array(0..<items.count),
            avoidOverlap: false
        )
        self.currentPreview = items
        self.onPreview = onPreview
        self.onFinish = onFinish

        if #available(iOS 13.0, *) {
            self.panelBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        } else {
            self.panelBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        }

        super.init(frame: frame)

        setupCanvasOverlay()
        setupFloatingPanel()
        syncAllControlsFromParameters()
        updateVisibleControlsForMode()
        rebuildOrderChips()
        updatePanelFrame(animated: false)
        updateCanvasVisuals()

        AppLogger.shared.info(
            .layoutEditor,
            event: "layout.arrange.opened",
            "Opened layout arrangement panel",
            fields: [
                "item_count": .int(Int64(items.count)),
                "initial_mode": .string(parameters.mode.rawValue),
            ]
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle & Adaptive Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        canvasOverlayView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        regionFillLayer.frame = bounds
        regionBorderLayer.frame = bounds
        regionHandlesLayer.frame = bounds
        mirrorLinksLayer.frame = bounds
        mirrorAxisLayer.frame = bounds
        marqueeLayer.frame = bounds
        CATransaction.commit()

        if bounds.size != lastContainerSize && bounds.width > 1 && bounds.height > 1 {
            if lastContainerSize != .zero {
                let insetBounds = bounds.inset(by: safeAreaInsets)
                activeLayoutBounds = (insetBounds.width >= 44 && insetBounds.height >= 44) ? insetBounds : bounds
                parameters.region = clampRegionToBounds(parameters.region)
                if parameters.mode == .mirror { syncMirrorAxisSlider() }
            }
            lastContainerSize = bounds.size
            updatePanelFrame(animated: false)
            updateCanvasVisuals()
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updatePanelFrame(animated: false)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            panelBlurView.layer.borderColor = UIColor.separator.cgColor
        }
    }

    // MARK: - Pure Anti-Occlusion Placement (Testable)

    nonisolated static func computePreferredPanelSize(
        containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets,
        isCollapsed: Bool
    ) -> CGSize {
        let safeW = max(180, containerBounds.width - safeAreaInsets.left - safeAreaInsets.right - edgePadding * 2)
        let safeH = max(collapsedPanelHeight, containerBounds.height - safeAreaInsets.top - safeAreaInsets.bottom - edgePadding * 2)
        let isLandscape = safeW >= safeH

        if isCollapsed {
            let width = min(272, max(200, safeW))
            return CGSize(width: width, height: min(collapsedPanelHeight, safeH))
        }

        if isLandscape {
            let width = min(288, max(224, floor(safeW * 0.39)))
            let height = min(336, max(180, safeH))
            return CGSize(width: min(width, safeW), height: min(height, safeH))
        } else {
            let width = min(320, max(236, safeW))
            let height = min(340, max(200, floor(safeH * 0.48)))
            return CGSize(width: min(width, safeW), height: min(height, safeH))
        }
    }

    /// Computes a safe-area-clamped panel frame that avoids occluding `avoidingRect`.
    /// When `preferredOrigin` is provided (user dragged the panel), respects and clamps it inside safe bounds.
    nonisolated static func computePanelFrame(
        avoiding avoidingRect: CGRect,
        panelSize: CGSize,
        containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets,
        preferredOrigin: CGPoint? = nil
    ) -> CGRect {
        let safeX = containerBounds.minX + safeAreaInsets.left + edgePadding
        let safeY = containerBounds.minY + safeAreaInsets.top + edgePadding
        let safeW = max(panelSize.width, containerBounds.width - safeAreaInsets.left - safeAreaInsets.right - edgePadding * 2)
        let safeH = max(panelSize.height, containerBounds.height - safeAreaInsets.top - safeAreaInsets.bottom - edgePadding * 2)
        let safeRect = CGRect(x: safeX, y: safeY, width: safeW, height: safeH)

        func clampOrigin(_ pt: CGPoint) -> CGPoint {
            let maxX = max(safeRect.minX, safeRect.maxX - panelSize.width)
            let maxY = max(safeRect.minY, safeRect.maxY - panelSize.height)
            return CGPoint(
                x: min(max(pt.x, safeRect.minX), maxX),
                y: min(max(pt.y, safeRect.minY), maxY)
            )
        }

        if let preferred = preferredOrigin, preferred.x.isFinite, preferred.y.isFinite {
            return CGRect(origin: clampOrigin(preferred), size: panelSize)
        }

        let isLandscape = safeRect.width >= safeRect.height
        let leftDock = CGRect(
            origin: clampOrigin(CGPoint(x: safeRect.minX, y: safeRect.midY - panelSize.height * 0.5)),
            size: panelSize
        )
        let rightDock = CGRect(
            origin: clampOrigin(CGPoint(x: safeRect.maxX - panelSize.width, y: safeRect.midY - panelSize.height * 0.5)),
            size: panelSize
        )
        let bottomDock = CGRect(
            origin: clampOrigin(CGPoint(x: safeRect.midX - panelSize.width * 0.5, y: safeRect.maxY - panelSize.height)),
            size: panelSize
        )
        let topDock = CGRect(
            origin: clampOrigin(CGPoint(x: safeRect.midX - panelSize.width * 0.5, y: safeRect.minY)),
            size: panelSize
        )

        let candidates: [CGRect] = isLandscape
            ? [rightDock, leftDock, bottomDock, topDock]
            : [bottomDock, topDock, rightDock, leftDock]

        let target = avoidingRect.standardized
        guard !target.isNull && target.width > 0 && target.height > 0 else {
            return candidates[0]
        }

        var best = candidates[0]
        var bestArea = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let inter = candidate.intersection(target)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area < bestArea - 0.5 {
                bestArea = area
                best = candidate
                if area <= 0.01 { break }
            }
        }
        return best
    }

    // MARK: - Setup: Canvas Overlay

    private func setupCanvasOverlay() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]

        canvasOverlayView.backgroundColor = .clear
        canvasOverlayView.isOpaque = false
        canvasOverlayView.isUserInteractionEnabled = true
        addSubview(canvasOverlayView)

        regionFillLayer.fillColor = UIColor.systemTeal.withAlphaComponent(0.06).cgColor
        regionFillLayer.strokeColor = UIColor.clear.cgColor
        canvasOverlayView.layer.addSublayer(regionFillLayer)

        regionBorderLayer.fillColor = UIColor.clear.cgColor
        regionBorderLayer.strokeColor = UIColor.systemTeal.withAlphaComponent(0.9).cgColor
        regionBorderLayer.lineWidth = 1.75
        regionBorderLayer.lineDashPattern = [6, 4]
        canvasOverlayView.layer.addSublayer(regionBorderLayer)

        mirrorLinksLayer.fillColor = UIColor.clear.cgColor
        mirrorLinksLayer.strokeColor = UIColor.systemOrange.withAlphaComponent(0.55).cgColor
        mirrorLinksLayer.lineWidth = 1.25
        mirrorLinksLayer.lineDashPattern = [3, 3]
        canvasOverlayView.layer.addSublayer(mirrorLinksLayer)

        mirrorAxisLayer.fillColor = UIColor.systemOrange.cgColor
        mirrorAxisLayer.strokeColor = UIColor.systemOrange.cgColor
        mirrorAxisLayer.lineWidth = 2.0
        mirrorAxisLayer.lineDashPattern = [6, 4]
        canvasOverlayView.layer.addSublayer(mirrorAxisLayer)

        regionHandlesLayer.fillColor = UIColor.white.cgColor
        regionHandlesLayer.strokeColor = UIColor.systemTeal.cgColor
        regionHandlesLayer.lineWidth = 2.0
        canvasOverlayView.layer.addSublayer(regionHandlesLayer)

        marqueeLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.10).cgColor
        marqueeLayer.strokeColor = UIColor.systemYellow.cgColor
        marqueeLayer.lineWidth = 2.0
        marqueeLayer.lineDashPattern = [5, 3]
        canvasOverlayView.layer.addSublayer(marqueeLayer)

        // Center badges for direct item identification, tap-to-swap, and free/mirror dragging
        for _ in 0..<originalItems.count {
            let badge = UILabel()
            badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
            badge.textAlignment = .center
            badge.textColor = .white
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
            badge.layer.cornerRadius = 9
            badge.layer.masksToBounds = true
            badge.layer.borderWidth = 1.25
            badge.layer.borderColor = UIColor.systemTeal.cgColor
            badge.isUserInteractionEnabled = false
            canvasOverlayView.addSubview(badge)
            itemBadgeLabels.append(badge)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCanvasPan(_:)))
        pan.maximumNumberOfTouches = 1
        canvasOverlayView.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCanvasTap(_:)))
        canvasOverlayView.addGestureRecognizer(tap)
    }

    // MARK: - Setup: Floating Panel

    private func setupFloatingPanel() {
        panelContainer.backgroundColor = .clear
        panelContainer.layer.shadowColor = UIColor.black.cgColor
        panelContainer.layer.shadowOpacity = 0.32
        panelContainer.layer.shadowOffset = CGSize(width: 0, height: 4)
        panelContainer.layer.shadowRadius = 12
        addSubview(panelContainer)

        panelBlurView.frame = panelContainer.bounds
        panelBlurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        panelBlurView.layer.cornerRadius = 14
        panelBlurView.layer.masksToBounds = true
        if #available(iOS 13.0, *) {
            panelBlurView.layer.borderColor = UIColor.separator.cgColor
        } else {
            panelBlurView.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        }
        panelBlurView.layer.borderWidth = 0.75
        panelContainer.addSubview(panelBlurView)

        panelRootStack.axis = .vertical
        panelRootStack.spacing = 6
        panelRootStack.translatesAutoresizingMaskIntoConstraints = false
        panelBlurView.contentView.addSubview(panelRootStack)

        NSLayoutConstraint.activate([
            panelRootStack.topAnchor.constraint(equalTo: panelBlurView.contentView.topAnchor, constant: 6),
            panelRootStack.bottomAnchor.constraint(equalTo: panelBlurView.contentView.bottomAnchor, constant: -6).withPriority(.arrangementFlexibleRequired),
            panelRootStack.leadingAnchor.constraint(equalTo: panelBlurView.contentView.leadingAnchor, constant: 8),
            panelRootStack.trailingAnchor.constraint(equalTo: panelBlurView.contentView.trailingAnchor, constant: -8).withPriority(.arrangementFlexibleRequired),
        ])

        setupHeader()
        setupModeBar()
        setupBodyControls()
        setupFooter()

        panelRootStack.addArrangedSubview(headerView)
        panelRootStack.addArrangedSubview(modeScrollView)
        panelRootStack.addArrangedSubview(bodyScrollView)
        panelRootStack.addArrangedSubview(footerRow)
    }

    private func setupHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.heightAnchor.constraint(equalToConstant: 32).withPriority(.arrangementFlexibleRequired).isActive = true

        let headerPan = UIPanGestureRecognizer(target: self, action: #selector(handlePanelHeaderPan(_:)))
        headerView.addGestureRecognizer(headerPan)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
        ])

        configureIconButton(
            collapseButton,
            symbol: "chevron.down",
            fallback: "▾",
            tint: .arrangementPrimaryLabel,
            accessibility: L("Collapse"),
            action: #selector(toggleCollapseTapped)
        )
        titleLabel.text = L("Arrange")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .arrangementPrimaryLabel
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        configureIconButton(
            dodgeButton,
            symbol: "rectangle.portrait.and.arrow.right",
            fallback: "⇄",
            tint: .arrangementSecondaryLabel,
            accessibility: L("Dodge Area"),
            action: #selector(dodgeAreaTapped)
        )
        configureIconButton(
            resetButton,
            symbol: "arrow.counterclockwise",
            fallback: "↺",
            tint: .arrangementSecondaryLabel,
            accessibility: L("Reset"),
            action: #selector(resetTapped)
        )
        configureIconButton(
            headerCancelButton,
            symbol: "xmark.circle.fill",
            fallback: "✕",
            tint: .systemRed,
            accessibility: L("Cancel"),
            action: #selector(cancelTapped)
        )
        configureIconButton(
            headerApplyButton,
            symbol: "checkmark.circle.fill",
            fallback: "✓",
            tint: .systemTeal,
            accessibility: L("Apply"),
            action: #selector(applyTapped)
        )
        headerCancelButton.isHidden = true
        headerApplyButton.isHidden = true

        stack.addArrangedSubview(collapseButton)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(dodgeButton)
        stack.addArrangedSubview(resetButton)
        stack.addArrangedSubview(headerCancelButton)
        stack.addArrangedSubview(headerApplyButton)
    }

    private func setupModeBar() {
        modeScrollView.showsHorizontalScrollIndicator = false
        modeScrollView.showsVerticalScrollIndicator = false
        modeScrollView.heightAnchor.constraint(equalToConstant: 28).withPriority(.arrangementFlexibleRequired).isActive = true

        modeStackView.axis = .horizontal
        modeStackView.spacing = 4
        modeStackView.translatesAutoresizingMaskIntoConstraints = false
        modeScrollView.addSubview(modeStackView)
        NSLayoutConstraint.activate([
            modeStackView.topAnchor.constraint(equalTo: modeScrollView.topAnchor),
            modeStackView.bottomAnchor.constraint(equalTo: modeScrollView.bottomAnchor),
            modeStackView.leadingAnchor.constraint(equalTo: modeScrollView.leadingAnchor),
            modeStackView.trailingAnchor.constraint(equalTo: modeScrollView.trailingAnchor),
            modeStackView.heightAnchor.constraint(equalTo: modeScrollView.heightAnchor).withPriority(.arrangementFlexibleRequired),
        ])

        let modeTitles: [(LayoutArrangementMode, String)] = [
            (.free, L("Free")),
            (.diamond, L("Diamond")),
            (.line, L("Line")),
            (.grid, L("Grid")),
            (.arc, L("Arc")),
            (.cross, L("Cross")),
            (.rectangle, L("Rect")),
            (.mirror, L("Mirror")),
        ]

        for (mode, title) in modeTitles {
            let btn = UIButton(type: .system)
            btn.setTitle(title, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
            btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9)
            btn.layer.cornerRadius = 12
            btn.layer.masksToBounds = true
            btn.tag = LayoutArrangementMode.allCases.firstIndex(of: mode) ?? 0
            btn.addTarget(self, action: #selector(modeButtonTapped(_:)), for: .touchUpInside)
            modeButtons[mode] = btn
            modeStackView.addArrangedSubview(btn)
        }
    }

    private func setupBodyControls() {
        bodyScrollView.showsHorizontalScrollIndicator = false
        bodyScrollView.showsVerticalScrollIndicator = true
        bodyScrollView.delaysContentTouches = false
        bodyScrollView.canCancelContentTouches = true
        bodyScrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        bodyStackView.axis = .vertical
        bodyStackView.spacing = 6
        bodyStackView.translatesAutoresizingMaskIntoConstraints = false
        bodyScrollView.addSubview(bodyStackView)

        NSLayoutConstraint.activate([
            bodyStackView.topAnchor.constraint(equalTo: bodyScrollView.topAnchor),
            bodyStackView.bottomAnchor.constraint(equalTo: bodyScrollView.bottomAnchor, constant: -4),
            bodyStackView.leadingAnchor.constraint(equalTo: bodyScrollView.leadingAnchor),
            bodyStackView.trailingAnchor.constraint(equalTo: bodyScrollView.trailingAnchor),
            bodyStackView.widthAnchor.constraint(equalTo: bodyScrollView.widthAnchor).withPriority(.arrangementFlexibleRequired),
        ])

        // 1. Compact Region Actions Row
        regionActionRow.axis = .horizontal
        regionActionRow.spacing = 5
        regionActionRow.distribution = .fillEqually
        configurePillButton(redrawAreaButton, title: L("Redraw Area"), action: #selector(toggleRedrawAreaTapped))
        configurePillButton(fitAreaButton, title: L("Fit Area"), action: #selector(fitAreaTapped))
        configurePillButton(avoidOverlapButton, title: L("No Overlap"), action: #selector(toggleAvoidOverlapTapped))
        regionActionRow.addArrangedSubview(redrawAreaButton)
        regionActionRow.addArrangedSubview(fitAreaButton)
        regionActionRow.addArrangedSubview(avoidOverlapButton)
        bodyStackView.addArrangedSubview(regionActionRow)

        // 2. Common Scale & Rotation Rows
        groupScaleRow.configure(title: L("Group Scale"), min: 0.25, max: 2.5, value: 1.0, format: .multiplier) { [weak self] val in
            self?.parameters.groupScale = CGFloat(val)
            self?.emitPreview(reason: "group_scale")
        }
        sizeScaleRow.configure(title: L("Widget Size"), min: 0.4, max: 2.5, value: 1.0, format: .multiplier) { [weak self] val in
            self?.parameters.sizeScale = CGFloat(val)
            self?.emitPreview(reason: "size_scale")
        }
        groupRotateRow.configure(title: L("Group Rotate"), min: -180, max: 180, value: 0, format: .degrees) { [weak self] val in
            self?.parameters.groupRotationDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "group_rotate")
        }
        itemRotateRow.configure(title: L("Self Rotate"), min: -180, max: 180, value: 0, format: .degrees) { [weak self] val in
            self?.parameters.itemRotationDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "item_rotate")
        }
        rotateWithGroupRow.configure(title: L("Rotate With Group"), isOn: false) { [weak self] on in
            self?.parameters.rotateItemsWithGroup = on
            self?.emitPreview(reason: "rotate_with_group")
        }

        // 3. Free Mode Specific
        freeSpacingXRow.configure(title: L("H Spacing"), min: 0.25, max: 2.5, value: 1.0, format: .multiplier) { [weak self] val in
            self?.parameters.freeSpacingScaleX = CGFloat(val)
            self?.emitPreview(reason: "free_spacing_x")
        }
        freeSpacingYRow.configure(title: L("V Spacing"), min: 0.25, max: 2.5, value: 1.0, format: .multiplier) { [weak self] val in
            self?.parameters.freeSpacingScaleY = CGFloat(val)
            self?.emitPreview(reason: "free_spacing_y")
        }
        configurePillButton(resetOffsetsButton, title: L("Reset Offsets"), action: #selector(resetFreeOffsetsTapped))

        // 4. Line Mode Specific
        lineAngleRow.configure(title: L("Line Angle"), min: -180, max: 180, value: 0, format: .degrees) { [weak self] val in
            self?.parameters.lineAngleDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "line_angle")
        }
        linePresetsRow.axis = .horizontal
        linePresetsRow.spacing = 4
        linePresetsRow.distribution = .fillEqually
        for deg in [0, 45, 90, -45] {
            let btn = UIButton(type: .system)
            configurePillButton(btn, title: "\(deg)°", action: #selector(linePresetTapped(_:)))
            btn.tag = deg
            linePresetsRow.addArrangedSubview(btn)
        }

        // 5. Generic Spacing Rows (Line / Grid / Cross / Diamond)
        spacingXRow.configure(title: L("H Spacing"), min: -12, max: 96, value: 12, format: .points) { [weak self] val in
            guard let self else { return }
            self.parameters.fitSpacingToRegion = false
            self.parameters.horizontalSpacing = CGFloat(val.rounded())
            self.emitPreview(reason: "spacing_x")
        }
        spacingYRow.configure(title: L("V Spacing"), min: -12, max: 96, value: 12, format: .points) { [weak self] val in
            guard let self else { return }
            self.parameters.fitSpacingToRegion = false
            self.parameters.verticalSpacing = CGFloat(val.rounded())
            self.emitPreview(reason: "spacing_y")
        }

        // 6. Grid Specific
        gridColumnsRow.configure(
            title: L("Columns"),
            min: 0,
            max: max(1, originalItems.count),
            value: 0,
            zeroText: L("Auto")
        ) { [weak self] cols in
            self?.parameters.gridColumns = cols
            self?.emitPreview(reason: "grid_columns")
        }
        gridRowStaggerRow.configure(title: L("Row Offset"), min: -1.0, max: 1.0, value: 0, format: .percent) { [weak self] val in
            self?.parameters.gridRowStagger = CGFloat((val * 20).rounded() / 20)
            self?.emitPreview(reason: "grid_row_stagger")
        }
        gridColStaggerRow.configure(title: L("Col Offset"), min: -1.0, max: 1.0, value: 0, format: .percent) { [weak self] val in
            self?.parameters.gridColumnStagger = CGFloat((val * 20).rounded() / 20)
            self?.emitPreview(reason: "grid_col_stagger")
        }

        // 7. Arc / Circle Specific
        arcPresetsRow.axis = .horizontal
        arcPresetsRow.spacing = 4
        arcPresetsRow.distribution = .fillEqually
        let arcPresets: [(String, Int)] = [(L("Circle"), 360), (L("Half"), 180), (L("Arc"), 120)]
        for (title, sweep) in arcPresets {
            let btn = UIButton(type: .system)
            configurePillButton(btn, title: title, action: #selector(arcPresetTapped(_:)))
            btn.tag = sweep
            arcPresetsRow.addArrangedSubview(btn)
        }
        arcStartRow.configure(title: L("Start Angle"), min: -180, max: 180, value: -90, format: .degrees) { [weak self] val in
            self?.parameters.arcStartAngleDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "arc_start")
        }
        arcSweepRow.configure(title: L("Sweep Angle"), min: 15, max: 360, value: 360, format: .degrees) { [weak self] val in
            self?.parameters.arcSweepAngleDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "arc_sweep")
        }
        arcClockwiseRow.configure(title: L("Clockwise"), isOn: true) { [weak self] on in
            self?.parameters.arcClockwise = on
            self?.emitPreview(reason: "arc_clockwise")
        }

        // 8. Cross Specific
        crossCenterRow.configure(title: L("Center Item"), isOn: originalItems.count % 2 == 1) { [weak self] on in
            self?.parameters.crossIncludeCenter = on
            self?.emitPreview(reason: "cross_center")
        }

        // 9. Mirror Specific
        mirrorAxisRow.configure(title: L("Mirror Axis"), items: [L("Screen"), L("Area"), L("Custom")], selectedIndex: 0) { [weak self] idx in
            guard let self else { return }
            let axisName: String
            switch idx {
            case 0:
                self.parameters.mirrorAxisSource = .screenCenter
                axisName = "screen"
            case 1:
                self.parameters.mirrorAxisSource = .regionCenter
                axisName = "region"
            default:
                let current = LayoutArrangement.resolveMirrorAxis(
                    source: self.parameters.mirrorAxisSource,
                    orientation: self.parameters.mirrorOrientation,
                    layoutBounds: self.activeLayoutBounds,
                    region: self.parameters.region
                )
                self.parameters.mirrorAxisSource = .custom(current)
                axisName = "custom"
            }
            AppLogger.shared.debug(
                .layoutGeometry,
                event: "layout.arrange.mirror_axis_changed",
                "Changed mirror axis source",
                fields: ["axis_mode": .string(axisName)]
            )
            self.syncMirrorAxisSlider()
            self.emitPreview(reason: "mirror_axis_source")
        }
        mirrorOrientationRow.configure(title: L("Axis Dir"), items: [L("Vertical"), L("Horizontal")], selectedIndex: 0) { [weak self] idx in
            guard let self else { return }
            self.parameters.mirrorOrientation = (idx == 0) ? .vertical : .horizontal
            if case .custom = self.parameters.mirrorAxisSource {
                let mid = self.parameters.mirrorOrientation == .vertical
                    ? self.activeLayoutBounds.midX
                    : self.activeLayoutBounds.midY
                self.parameters.mirrorAxisSource = .custom(mid)
            }
            self.parameters.mirrorPairOffsets = []
            self.parameters.mirrorCenterOffset = 0
            self.syncMirrorAxisSlider()
            self.emitPreview(reason: "mirror_orientation")
        }
        mirrorAxisPosRow.configure(
            title: L("Axis Position"),
            min: Float(activeLayoutBounds.minX),
            max: Float(max(activeLayoutBounds.minX + 1, activeLayoutBounds.maxX)),
            value: Float(activeLayoutBounds.midX),
            format: .points
        ) { [weak self] val in
            guard let self else { return }
            self.parameters.mirrorAxisSource = .custom(CGFloat(val.rounded()))
            self.mirrorAxisRow.setSelectedIndex(2)
            self.emitPreview(reason: "mirror_axis_pos")
        }
        mirrorAxisSpacingRow.configure(title: L("Axis Spacing"), min: -160, max: 240, value: 0, format: .points) { [weak self] val in
            self?.parameters.mirrorAxisSpacing = CGFloat(val.rounded())
            self?.emitPreview(reason: "mirror_axis_spacing")
        }
        mirrorVSpacingRow.configure(title: L("V Spacing"), min: -12, max: 96, value: 12, format: .points) { [weak self] val in
            self?.parameters.mirrorVerticalSpacing = CGFloat(val.rounded())
            self?.emitPreview(reason: "mirror_v_spacing")
        }
        mirrorSlopeRow.configure(title: L("Slope Angle"), min: -60, max: 60, value: 0, format: .degrees) { [weak self] val in
            self?.parameters.mirrorSlopeAngleDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "mirror_slope")
        }
        mirrorTiltRow.configure(title: L("Tilt Angle"), min: -90, max: 90, value: 0, format: .degrees) { [weak self] val in
            self?.parameters.mirrorTiltAngleDegrees = CGFloat(val.rounded())
            self?.emitPreview(reason: "mirror_tilt")
        }
        mirrorOppositeTiltRow.configure(title: L("Opposite Tilt"), isOn: true) { [weak self] on in
            self?.parameters.mirrorOppositeTilt = on
            self?.emitPreview(reason: "mirror_opposite_tilt")
        }
        mirrorHintLabel.text = L("Drag any item handle to mirror-move its pair")
        mirrorHintLabel.font = .systemFont(ofSize: 10, weight: .regular)
        mirrorHintLabel.textColor = .arrangementSecondaryLabel
        mirrorHintLabel.numberOfLines = 2

        // 10. Order / Pair Editor Section
        setupOrderSection()

        // Add all rows into bodyStackView (visibility toggled per mode)
        let allRows: [UIView] = [
            mirrorAxisRow,
            mirrorOrientationRow,
            mirrorAxisPosRow,
            mirrorAxisSpacingRow,
            mirrorVSpacingRow,
            mirrorSlopeRow,
            mirrorTiltRow,
            mirrorOppositeTiltRow,
            mirrorHintLabel,
            lineAngleRow,
            linePresetsRow,
            gridColumnsRow,
            arcPresetsRow,
            arcStartRow,
            arcSweepRow,
            arcClockwiseRow,
            crossCenterRow,
            groupScaleRow,
            sizeScaleRow,
            freeSpacingXRow,
            freeSpacingYRow,
            spacingXRow,
            spacingYRow,
            gridRowStaggerRow,
            gridColStaggerRow,
            groupRotateRow,
            itemRotateRow,
            rotateWithGroupRow,
            resetOffsetsButton,
            orderSectionView,
        ]
        for row in allRows {
            bodyStackView.addArrangedSubview(row)
        }
    }

    private func setupOrderSection() {
        orderSectionView.clipsToBounds = true
        orderInnerStack.axis = .vertical
        orderInnerStack.spacing = 4
        orderInnerStack.translatesAutoresizingMaskIntoConstraints = false
        orderSectionView.addSubview(orderInnerStack)
        NSLayoutConstraint.activate([
            orderInnerStack.topAnchor.constraint(equalTo: orderSectionView.topAnchor),
            orderInnerStack.leadingAnchor.constraint(equalTo: orderSectionView.leadingAnchor),
            orderInnerStack.trailingAnchor.constraint(equalTo: orderSectionView.trailingAnchor),
            orderInnerStack.bottomAnchor.constraint(equalTo: orderSectionView.bottomAnchor).withPriority(.arrangementFlexibleRequired),
        ])

        let topBar = UIStackView()
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 4

        orderTitleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        orderTitleLabel.textColor = .arrangementPrimaryLabel
        orderTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        configureCompactActionButton(orderAction1Button, title: "↺", action: #selector(orderAction1Tapped))
        configureCompactActionButton(orderAction2Button, title: "↻", action: #selector(orderAction2Tapped))
        configureCompactActionButton(orderAction3Button, title: "⇄", action: #selector(orderAction3Tapped))

        topBar.addArrangedSubview(orderTitleLabel)
        topBar.addArrangedSubview(orderAction1Button)
        topBar.addArrangedSubview(orderAction2Button)
        topBar.addArrangedSubview(orderAction3Button)

        orderChipScrollView.showsHorizontalScrollIndicator = false
        orderChipScrollView.heightAnchor.constraint(equalToConstant: 28).withPriority(.arrangementFlexibleRequired).isActive = true

        orderChipStackView.axis = .horizontal
        orderChipStackView.alignment = .center
        orderChipStackView.spacing = 4
        orderChipStackView.translatesAutoresizingMaskIntoConstraints = false
        orderChipScrollView.addSubview(orderChipStackView)
        NSLayoutConstraint.activate([
            orderChipStackView.topAnchor.constraint(equalTo: orderChipScrollView.topAnchor),
            orderChipStackView.bottomAnchor.constraint(equalTo: orderChipScrollView.bottomAnchor),
            orderChipStackView.leadingAnchor.constraint(equalTo: orderChipScrollView.leadingAnchor),
            orderChipStackView.trailingAnchor.constraint(equalTo: orderChipScrollView.trailingAnchor),
            orderChipStackView.heightAnchor.constraint(equalTo: orderChipScrollView.heightAnchor).withPriority(.arrangementFlexibleRequired),
        ])

        orderHintLabel.text = L("Tap two chips to swap")
        orderHintLabel.font = .systemFont(ofSize: 10, weight: .regular)
        orderHintLabel.textColor = .arrangementSecondaryLabel

        orderInnerStack.addArrangedSubview(topBar)
        orderInnerStack.addArrangedSubview(orderChipScrollView)
        orderInnerStack.addArrangedSubview(orderHintLabel)
    }

    private func setupFooter() {
        footerRow.axis = .horizontal
        footerRow.spacing = 8
        footerRow.distribution = .fillEqually
        footerRow.heightAnchor.constraint(equalToConstant: 32).withPriority(.arrangementFlexibleRequired).isActive = true

        cancelButton.setTitle(L("Cancel"), for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        cancelButton.setTitleColor(.arrangementPrimaryLabel, for: .normal)
        cancelButton.backgroundColor = UIColor.arrangementSecondaryFill
        cancelButton.layer.cornerRadius = 8
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        applyButton.setTitle(L("Apply"), for: .normal)
        applyButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        applyButton.setTitleColor(.white, for: .normal)
        applyButton.backgroundColor = .systemTeal
        applyButton.layer.cornerRadius = 8
        applyButton.addTarget(self, action: #selector(applyTapped), for: .touchUpInside)

        footerRow.addArrangedSubview(cancelButton)
        footerRow.addArrangedSubview(applyButton)
    }

    // MARK: - Control Visibility & Sync

    private func updateVisibleControlsForMode() {
        let mode = parameters.mode
        let hasMultiple = originalItems.count > 1

        for (m, btn) in modeButtons {
            let selected = (m == mode)
            btn.backgroundColor = selected ? .systemTeal : UIColor.arrangementSecondaryFill
            btn.setTitleColor(selected ? .white : .arrangementPrimaryLabel, for: .normal)
        }

        // Hide everything first, then selectively reveal relevant controls
        let allToggleable: [UIView] = [
            groupScaleRow, sizeScaleRow, groupRotateRow, itemRotateRow, rotateWithGroupRow,
            freeSpacingXRow, freeSpacingYRow, resetOffsetsButton,
            lineAngleRow, linePresetsRow,
            spacingXRow, spacingYRow,
            gridColumnsRow, gridRowStaggerRow, gridColStaggerRow,
            arcPresetsRow, arcStartRow, arcSweepRow, arcClockwiseRow,
            crossCenterRow,
            mirrorAxisRow, mirrorOrientationRow, mirrorAxisPosRow, mirrorAxisSpacingRow,
            mirrorVSpacingRow, mirrorSlopeRow, mirrorTiltRow, mirrorOppositeTiltRow, mirrorHintLabel,
            orderSectionView,
        ]
        for v in allToggleable { v.isHidden = true }

        groupScaleRow.isHidden = false
        sizeScaleRow.isHidden = false

        switch mode {
        case .free:
            groupScaleRow.isHidden = false
            groupRotateRow.isHidden = false
            freeSpacingXRow.isHidden = false
            freeSpacingYRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Rotate With Group"))
            rotateWithGroupRow.isHidden = false
            let hasOffsets = parameters.freeOffsets.contains { abs($0.x) > 0.5 || abs($0.y) > 0.5 }
            resetOffsetsButton.isHidden = !hasOffsets

        case .diamond:
            groupScaleRow.isHidden = false
            spacingXRow.setTitle(L("H Spacing"))
            spacingYRow.setTitle(L("V Spacing"))
            spacingXRow.isHidden = false
            spacingYRow.isHidden = false
            groupRotateRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Follow Angle"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .line:
            lineAngleRow.isHidden = false
            linePresetsRow.isHidden = false
            spacingXRow.setTitle(L("Spacing"))
            spacingXRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Align To Line"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .grid:
            gridColumnsRow.isHidden = !hasMultiple
            spacingXRow.setTitle(L("H Spacing"))
            spacingYRow.setTitle(L("V Spacing"))
            spacingXRow.isHidden = false
            spacingYRow.isHidden = false
            gridRowStaggerRow.isHidden = !hasMultiple
            gridColStaggerRow.isHidden = !hasMultiple
            groupRotateRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Rotate With Group"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .arc:
            arcPresetsRow.isHidden = false
            arcStartRow.isHidden = false
            arcSweepRow.isHidden = false
            arcClockwiseRow.isHidden = false
            groupScaleRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Tangent Rotate"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .cross:
            crossCenterRow.isHidden = !hasMultiple
            spacingXRow.setTitle(L("H Spacing"))
            spacingYRow.setTitle(L("V Spacing"))
            spacingXRow.isHidden = false
            spacingYRow.isHidden = false
            groupRotateRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Rotate With Group"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .rectangle:
            groupScaleRow.isHidden = false
            groupRotateRow.isHidden = false
            itemRotateRow.isHidden = false
            rotateWithGroupRow.setTitle(L("Follow Angle"))
            rotateWithGroupRow.isHidden = false
            orderSectionView.isHidden = !hasMultiple

        case .mirror:
            mirrorAxisRow.isHidden = false
            mirrorOrientationRow.isHidden = false
            mirrorAxisPosRow.isHidden = false
            mirrorAxisSpacingRow.isHidden = false
            mirrorVSpacingRow.isHidden = !hasMultiple
            mirrorSlopeRow.isHidden = originalItems.count < 4
            mirrorTiltRow.isHidden = false
            mirrorOppositeTiltRow.isHidden = false
            itemRotateRow.isHidden = false
            mirrorHintLabel.isHidden = !hasMultiple
            orderSectionView.isHidden = !hasMultiple
        }

        // Update Order section header & buttons for Mirror vs General modes
        if mode == .mirror {
            orderTitleLabel.text = L("Pairs")
            orderAction1Button.setTitle(L("Auto"), for: .normal)
            orderAction2Button.setTitle(L("Swap Sides"), for: .normal)
            orderAction3Button.setTitle(L("Reverse"), for: .normal)
        } else {
            orderTitleLabel.text = L("Order")
            orderAction1Button.setTitle("↺", for: .normal)
            orderAction2Button.setTitle("↻", for: .normal)
            orderAction3Button.setTitle("⇄", for: .normal)
        }

        updateRegionActionButtonStyles()
    }

    private func syncAllControlsFromParameters() {
        groupScaleRow.setValue(Float(parameters.groupScale))
        sizeScaleRow.setValue(Float(parameters.sizeScale))
        groupRotateRow.setValue(Float(parameters.groupRotationDegrees))
        itemRotateRow.setValue(Float(parameters.itemRotationDegrees))
        rotateWithGroupRow.setOn(parameters.rotateItemsWithGroup)

        freeSpacingXRow.setValue(Float(parameters.freeSpacingScaleX))
        freeSpacingYRow.setValue(Float(parameters.freeSpacingScaleY))

        lineAngleRow.setValue(Float(parameters.lineAngleDegrees))
        spacingXRow.setValue(Float(parameters.horizontalSpacing))
        spacingYRow.setValue(Float(parameters.verticalSpacing))

        gridColumnsRow.setValue(parameters.gridColumns)
        gridRowStaggerRow.setValue(Float(parameters.gridRowStagger))
        gridColStaggerRow.setValue(Float(parameters.gridColumnStagger))

        arcStartRow.setValue(Float(parameters.arcStartAngleDegrees))
        arcSweepRow.setValue(Float(parameters.arcSweepAngleDegrees))
        arcClockwiseRow.setOn(parameters.arcClockwise)

        let includeCenter = parameters.crossIncludeCenter ?? (originalItems.count % 2 == 1)
        crossCenterRow.setOn(includeCenter)

        switch parameters.mirrorAxisSource {
        case .screenCenter: mirrorAxisRow.setSelectedIndex(0)
        case .regionCenter: mirrorAxisRow.setSelectedIndex(1)
        case .custom: mirrorAxisRow.setSelectedIndex(2)
        }
        mirrorOrientationRow.setSelectedIndex(parameters.mirrorOrientation == .vertical ? 0 : 1)
        syncMirrorAxisSlider()
        mirrorAxisSpacingRow.setValue(Float(parameters.mirrorAxisSpacing))
        mirrorVSpacingRow.setValue(Float(parameters.mirrorVerticalSpacing))
        mirrorSlopeRow.setValue(Float(parameters.mirrorSlopeAngleDegrees))
        mirrorTiltRow.setValue(Float(parameters.mirrorTiltAngleDegrees))
        mirrorOppositeTiltRow.setOn(parameters.mirrorOppositeTilt)

        updateRegionActionButtonStyles()
    }

    private func syncMirrorAxisSlider() {
        let minAxis = parameters.mirrorOrientation == .vertical ? activeLayoutBounds.minX : activeLayoutBounds.minY
        let maxAxis = parameters.mirrorOrientation == .vertical ? activeLayoutBounds.maxX : activeLayoutBounds.maxY
        let current = LayoutArrangement.resolveMirrorAxis(
            source: parameters.mirrorAxisSource,
            orientation: parameters.mirrorOrientation,
            layoutBounds: activeLayoutBounds,
            region: parameters.region
        )
        mirrorAxisPosRow.setRange(min: Float(minAxis), max: Float(max(minAxis + 1, maxAxis)))
        mirrorAxisPosRow.setValue(Float(current))
    }

    private func updateRegionActionButtonStyles() {
        redrawAreaButton.backgroundColor = isRedrawRegionMode ? .systemYellow : UIColor.arrangementSecondaryFill
        redrawAreaButton.setTitleColor(isRedrawRegionMode ? .black : .arrangementPrimaryLabel, for: .normal)

        fitAreaButton.backgroundColor = UIColor.arrangementSecondaryFill
        fitAreaButton.setTitleColor(.arrangementPrimaryLabel, for: .normal)

        avoidOverlapButton.backgroundColor = parameters.avoidOverlap ? .systemTeal : UIColor.arrangementSecondaryFill
        avoidOverlapButton.setTitleColor(parameters.avoidOverlap ? .white : .arrangementPrimaryLabel, for: .normal)
    }

    private func rebuildOrderChips() {
        for sub in orderChipStackView.arrangedSubviews {
            orderChipStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let validOrder = LayoutArrangement.sanitizedOrder(parameters.order, count: originalItems.count)
        parameters.order = validOrder

        let isMirror = (parameters.mode == .mirror)
        let pairCount = validOrder.count / 2

        for slot in 0..<validOrder.count {
            let origIdx = validOrder[slot]
            let label = itemLabels[origIdx]
            let prefix: String
            if isMirror {
                if slot < pairCount * 2 {
                    let pairNum = (slot / 2) + 1
                    let sideTag = (slot % 2 == 0) ? "L" : "R"
                    prefix = "\(pairNum)\(sideTag):"
                } else {
                    prefix = "C:"
                }
            } else {
                prefix = "\(slot + 1):"
            }

            let chip = UIButton(type: .system)
            let shortLabel = label.count > 8 ? String(label.prefix(8)) : label
            chip.setTitle("\(prefix)\(shortLabel)", for: .normal)
            chip.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            chip.contentEdgeInsets = UIEdgeInsets(top: 3, left: 7, bottom: 3, right: 7)
            chip.layer.cornerRadius = 10
            chip.layer.masksToBounds = true
            chip.tag = slot
            let isPending = (pendingSwapSlot == slot)
            chip.backgroundColor = isPending ? .systemOrange : UIColor.arrangementSecondaryFill
            chip.setTitleColor(isPending ? .white : .arrangementPrimaryLabel, for: .normal)
            chip.addTarget(self, action: #selector(orderChipTapped(_:)), for: .touchUpInside)
            orderChipStackView.addArrangedSubview(chip)

            if isMirror && slot < pairCount * 2 && slot % 2 == 0 {
                let link = UILabel()
                link.text = "↔"
                link.font = .systemFont(ofSize: 10, weight: .bold)
                link.textColor = .systemOrange
                orderChipStackView.addArrangedSubview(link)
            }
        }
    }

    // MARK: - Live Preview & Overlay Rendering

    private func emitPreview(reason: String) {
        guard !originalItems.isEmpty else { return }
        let computed = LayoutArrangement.compute(
            originalItems,
            in: activeLayoutBounds,
            parameters: parameters,
            initialRegion: initialRegion
        )
        currentPreview = computed
        onPreview(computed)
        updateCanvasVisuals()

        if parameters.mode == .free {
            let hasOffsets = parameters.freeOffsets.contains { abs($0.x) > 0.5 || abs($0.y) > 0.5 }
            resetOffsetsButton.isHidden = !hasOffsets
        }

        AppLogger.shared.trace(
            .layoutGeometry,
            event: "layout.arrange.preview",
            "Updated layout arrangement preview",
            fields: [
                "mode": .string(parameters.mode.rawValue),
                "reason": .string(reason),
                "item_count": .int(Int64(computed.count)),
            ],
            rateLimitKey: "layout.arrange.preview",
            minInterval: 0.25
        )
    }

    private func updateCanvasVisuals() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let reg = parameters.region
        let regPath = UIBezierPath(roundedRect: reg, cornerRadius: 4)
        regionFillLayer.path = regPath.cgPath
        regionBorderLayer.path = regPath.cgPath

        // 8 region resize handles
        let handlesPath = UIBezierPath()
        let handleRadius: CGFloat = 5.5
        for handle in RegionHandle.allCases {
            let pt = point(for: handle, in: reg)
            handlesPath.append(UIBezierPath(
                ovalIn: CGRect(x: pt.x - handleRadius, y: pt.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2)
            ))
        }
        regionHandlesLayer.path = handlesPath.cgPath

        // Mirror axis & pair links
        if parameters.mode == .mirror {
            let axisCoord = LayoutArrangement.resolveMirrorAxis(
                source: parameters.mirrorAxisSource,
                orientation: parameters.mirrorOrientation,
                layoutBounds: activeLayoutBounds,
                region: reg
            )
            let axisPath = UIBezierPath()
            let knobCenter: CGPoint
            if parameters.mirrorOrientation == .vertical {
                axisPath.move(to: CGPoint(x: axisCoord, y: activeLayoutBounds.minY))
                axisPath.addLine(to: CGPoint(x: axisCoord, y: activeLayoutBounds.maxY))
                knobCenter = CGPoint(x: axisCoord, y: reg.midY)
            } else {
                axisPath.move(to: CGPoint(x: activeLayoutBounds.minX, y: axisCoord))
                axisPath.addLine(to: CGPoint(x: activeLayoutBounds.maxX, y: axisCoord))
                knobCenter = CGPoint(x: reg.midX, y: axisCoord)
            }
            axisPath.append(UIBezierPath(ovalIn: CGRect(x: knobCenter.x - 7, y: knobCenter.y - 7, width: 14, height: 14)))
            mirrorAxisLayer.path = axisPath.cgPath

            let linkPath = UIBezierPath()
            let validOrder = LayoutArrangement.sanitizedOrder(parameters.order, count: currentPreview.count)
            let pairCount = validOrder.count / 2
            for p in 0..<pairCount {
                let pCenter = currentPreview[validOrder[2 * p]].center
                let sCenter = currentPreview[validOrder[2 * p + 1]].center
                linkPath.move(to: pCenter)
                linkPath.addLine(to: sCenter)
            }
            mirrorLinksLayer.path = linkPath.cgPath
        } else {
            mirrorAxisLayer.path = nil
            mirrorLinksLayer.path = nil
        }

        // Marquee redraw preview
        if let mRect = marqueeRect {
            marqueeLayer.path = UIBezierPath(rect: mRect).cgPath
        } else {
            marqueeLayer.path = nil
        }

        // Update item center badges
        let validOrder = LayoutArrangement.sanitizedOrder(parameters.order, count: currentPreview.count)
        let pairCount = validOrder.count / 2
        var slotByOriginal = Array(repeating: 0, count: currentPreview.count)
        for (slot, origIdx) in validOrder.enumerated() where origIdx < slotByOriginal.count {
            slotByOriginal[origIdx] = slot
        }

        for origIdx in 0..<min(currentPreview.count, itemBadgeLabels.count) {
            let badge = itemBadgeLabels[origIdx]
            let geom = currentPreview[origIdx]
            let slot = slotByOriginal[origIdx]
            let text: String
            if parameters.mode == .mirror {
                if slot < pairCount * 2 {
                    text = "\((slot / 2) + 1)\((slot % 2 == 0) ? "L" : "R")"
                } else {
                    text = "C"
                }
            } else {
                text = "\(slot + 1)"
            }
            badge.text = text
            let badgeWidth: CGFloat = max(20, CGFloat(text.count) * 7 + 8)
            badge.bounds = CGRect(x: 0, y: 0, width: badgeWidth, height: 18)
            badge.center = geom.center

            let isPendingSwap = (pendingSwapSlot == slot)
            badge.layer.borderColor = (isPendingSwap ? UIColor.systemOrange : (parameters.mode == .mirror ? UIColor.systemOrange : UIColor.systemTeal)).cgColor
            badge.backgroundColor = isPendingSwap
                ? UIColor.systemOrange.withAlphaComponent(0.92)
                : UIColor.black.withAlphaComponent(0.68)
        }

        CATransaction.commit()
    }

    private func updatePanelFrame(animated: Bool) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        let preferredSize = Self.computePreferredPanelSize(
            containerBounds: bounds,
            safeAreaInsets: safeAreaInsets,
            isCollapsed: isCollapsed
        )

        var avoidRect = parameters.region
        if !currentPreview.isEmpty {
            let previewRect = LayoutArrangement.boundingRect(of: currentPreview, fallbackBounds: avoidRect)
            avoidRect = avoidRect.union(previewRect)
        }

        let targetFrame = Self.computePanelFrame(
            avoiding: avoidRect,
            panelSize: preferredSize,
            containerBounds: bounds,
            safeAreaInsets: safeAreaInsets,
            preferredOrigin: manualPanelOrigin
        )

        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.panelContainer.frame = targetFrame
                self.panelContainer.layoutIfNeeded()
            }
        } else {
            panelContainer.frame = targetFrame
        }
    }

    // MARK: - Canvas Gesture Handlers

    @objc private func handleCanvasPan(_ gesture: UIPanGestureRecognizer) {
        let pt = gesture.location(in: canvasOverlayView)

        switch gesture.state {
        case .began:
            canvasDrag = resolveCanvasDragStart(at: pt)
            if case .redrawRegion(let anchor) = canvasDrag {
                marqueeRect = CGRect(origin: anchor, size: .zero)
                updateCanvasVisuals()
            }

        case .changed:
            switch canvasDrag {
            case .none:
                break

            case .moveRegion(let startRegion, let startPoint):
                let dx = pt.x - startPoint.x
                let dy = pt.y - startPoint.y
                var moved = startRegion.offsetBy(dx: dx, dy: dy)
                moved = clampRegionToBounds(moved)
                parameters.region = moved
                if parameters.mode == .mirror { syncMirrorAxisSlider() }
                emitPreview(reason: "move_region")

            case .resizeRegion(let handle, let startRegion, let startPoint):
                let dx = pt.x - startPoint.x
                let dy = pt.y - startPoint.y
                let resized = resizeRegion(startRegion, handle: handle, dx: dx, dy: dy)
                parameters.region = resized
                if parameters.mode != .free && parameters.mode != .mirror {
                    parameters.fitSpacingToRegion = true
                }
                if parameters.mode == .mirror { syncMirrorAxisSlider() }
                emitPreview(reason: "resize_region")

            case .redrawRegion(let anchor):
                let raw = CGRect(
                    x: min(anchor.x, pt.x),
                    y: min(anchor.y, pt.y),
                    width: abs(pt.x - anchor.x),
                    height: abs(pt.y - anchor.y)
                ).intersection(activeLayoutBounds)
                marqueeRect = raw.isNull ? nil : raw
                if let mRect = marqueeRect, mRect.width >= 20 && mRect.height >= 20 {
                    parameters.region = clampRegionToBounds(CGRect(
                        x: mRect.minX,
                        y: mRect.minY,
                        width: max(LayoutArrangement.minRegionDimension, mRect.width),
                        height: max(LayoutArrangement.minRegionDimension, mRect.height)
                    ))
                    if parameters.mode != .free && parameters.mode != .mirror {
                        parameters.fitSpacingToRegion = true
                    }
                    if parameters.mode == .mirror { syncMirrorAxisSlider() }
                    emitPreview(reason: "redraw_region")
                } else {
                    updateCanvasVisuals()
                }

            case .dragFreeItem(let origIdx, let lastPoint):
                let delta = CGPoint(x: pt.x - lastPoint.x, y: pt.y - lastPoint.y)
                canvasDrag = .dragFreeItem(originalIndex: origIdx, lastPoint: pt)
                LayoutArrangement.applyFreeDrag(
                    itemOriginalIndex: origIdx,
                    delta: delta,
                    to: &parameters,
                    itemCount: originalItems.count
                )
                emitPreview(reason: "drag_free_item")

            case .dragMirrorItem(let origIdx, let lastPoint):
                let delta = CGPoint(x: pt.x - lastPoint.x, y: pt.y - lastPoint.y)
                canvasDrag = .dragMirrorItem(originalIndex: origIdx, lastPoint: pt)
                LayoutArrangement.applyMirrorDrag(
                    itemOriginalIndex: origIdx,
                    delta: delta,
                    to: &parameters,
                    itemCount: originalItems.count
                )
                emitPreview(reason: "drag_mirror_item")

            case .dragMirrorAxis:
                let newCoord = parameters.mirrorOrientation == .vertical ? pt.x : pt.y
                let minBound = parameters.mirrorOrientation == .vertical ? activeLayoutBounds.minX : activeLayoutBounds.minY
                let maxBound = parameters.mirrorOrientation == .vertical ? activeLayoutBounds.maxX : activeLayoutBounds.maxY
                let clamped = min(max(newCoord, minBound), maxBound)
                parameters.mirrorAxisSource = .custom(clamped)
                mirrorAxisRow.setSelectedIndex(2)
                mirrorAxisPosRow.setValue(Float(clamped))
                emitPreview(reason: "drag_mirror_axis")
            }

        case .ended, .cancelled, .failed:
            let wasRedraw = {
                if case .redrawRegion = canvasDrag { return true }
                return false
            }()
            marqueeRect = nil
            canvasDrag = .none
            if wasRedraw && isRedrawRegionMode {
                isRedrawRegionMode = false
                updateRegionActionButtonStyles()
            }
            updateCanvasVisuals()
            if manualPanelOrigin == nil {
                updatePanelFrame(animated: true)
            }

        default:
            break
        }
    }

    @objc private func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: canvasOverlayView)
        guard parameters.mode != .free, originalItems.count > 1 else {
            pendingSwapSlot = nil
            updateCanvasVisuals()
            return
        }

        if let hitOrigIdx = hitTestItemCenter(at: pt, radius: 26) {
            let validOrder = LayoutArrangement.sanitizedOrder(parameters.order, count: originalItems.count)
            if let tappedSlot = validOrder.firstIndex(of: hitOrigIdx) {
                handleSlotSelectionForSwap(tappedSlot)
                return
            }
        }

        if pendingSwapSlot != nil {
            pendingSwapSlot = nil
            rebuildOrderChips()
            updateCanvasVisuals()
        }
    }

    @objc private func handlePanelHeaderPan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            panelDragStartOrigin = panelContainer.frame.origin
        case .changed:
            let proposed = CGPoint(
                x: panelDragStartOrigin.x + translation.x,
                y: panelDragStartOrigin.y + translation.y
            )
            manualPanelOrigin = proposed
            updatePanelFrame(animated: false)
        case .ended, .cancelled:
            manualPanelOrigin = panelContainer.frame.origin
        default:
            break
        }
    }

    private func resolveCanvasDragStart(at pt: CGPoint) -> CanvasDragSession {
        if isRedrawRegionMode {
            return .redrawRegion(anchor: pt)
        }

        // 1. Mirror axis drag hit-test (when in mirror mode)
        if parameters.mode == .mirror {
            let axisCoord = LayoutArrangement.resolveMirrorAxis(
                source: parameters.mirrorAxisSource,
                orientation: parameters.mirrorOrientation,
                layoutBounds: activeLayoutBounds,
                region: parameters.region
            )
            let distToAxis = parameters.mirrorOrientation == .vertical
                ? abs(pt.x - axisCoord)
                : abs(pt.y - axisCoord)
            let knobCenter = parameters.mirrorOrientation == .vertical
                ? CGPoint(x: axisCoord, y: parameters.region.midY)
                : CGPoint(x: parameters.region.midX, y: axisCoord)
            let distToKnob = hypot(pt.x - knobCenter.x, pt.y - knobCenter.y)
            if distToKnob <= 26 || (distToAxis <= 14 && hitTestItemCenter(at: pt, radius: 22) == nil) {
                return .dragMirrorAxis
            }
        }

        // 2. Direct item drag in Mirror or Free modes
        if parameters.mode == .mirror || parameters.mode == .free {
            if let hitIdx = hitTestItemCenter(at: pt, radius: 26) {
                return parameters.mode == .mirror
                    ? .dragMirrorItem(originalIndex: hitIdx, lastPoint: pt)
                    : .dragFreeItem(originalIndex: hitIdx, lastPoint: pt)
            }
        }

        // 3. Region resize handles
        for handle in RegionHandle.allCases {
            let hp = point(for: handle, in: parameters.region)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 22 {
                return .resizeRegion(handle: handle, startRegion: parameters.region, startPoint: pt)
            }
        }

        // 4. Inside region -> move region
        if parameters.region.insetBy(dx: -8, dy: -8).contains(pt) {
            return .moveRegion(startRegion: parameters.region, startPoint: pt)
        }

        // 5. Empty space outside region -> draw new region directly
        return .redrawRegion(anchor: pt)
    }

    private func hitTestItemCenter(at pt: CGPoint, radius: CGFloat) -> Int? {
        var bestIdx: Int?
        var bestDist = radius
        for (idx, geom) in currentPreview.enumerated() {
            let d = hypot(pt.x - geom.center.x, pt.y - geom.center.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func point(for handle: RegionHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func resizeRegion(_ start: CGRect, handle: RegionHandle, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = start.minX
        var maxX = start.maxX
        var minY = start.minY
        var maxY = start.maxY
        let minDim = LayoutArrangement.minRegionDimension

        switch handle {
        case .topLeft:
            minX = min(maxX - minDim, max(activeLayoutBounds.minX, minX + dx))
            minY = min(maxY - minDim, max(activeLayoutBounds.minY, minY + dy))
        case .top:
            minY = min(maxY - minDim, max(activeLayoutBounds.minY, minY + dy))
        case .topRight:
            maxX = max(minX + minDim, min(activeLayoutBounds.maxX, maxX + dx))
            minY = min(maxY - minDim, max(activeLayoutBounds.minY, minY + dy))
        case .right:
            maxX = max(minX + minDim, min(activeLayoutBounds.maxX, maxX + dx))
        case .bottomRight:
            maxX = max(minX + minDim, min(activeLayoutBounds.maxX, maxX + dx))
            maxY = max(minY + minDim, min(activeLayoutBounds.maxY, maxY + dy))
        case .bottom:
            maxY = max(minY + minDim, min(activeLayoutBounds.maxY, maxY + dy))
        case .bottomLeft:
            minX = min(maxX - minDim, max(activeLayoutBounds.minX, minX + dx))
            maxY = max(minY + minDim, min(activeLayoutBounds.maxY, maxY + dy))
        case .left:
            minX = min(maxX - minDim, max(activeLayoutBounds.minX, minX + dx))
        }
        return CGRect(x: minX, y: minY, width: max(minDim, maxX - minX), height: max(minDim, maxY - minY))
    }

    private func clampRegionToBounds(_ rect: CGRect) -> CGRect {
        let std = rect.standardized
        let w = min(max(LayoutArrangement.minRegionDimension, std.width), activeLayoutBounds.width)
        let h = min(max(LayoutArrangement.minRegionDimension, std.height), activeLayoutBounds.height)
        let x = min(max(std.minX, activeLayoutBounds.minX), max(activeLayoutBounds.minX, activeLayoutBounds.maxX - w))
        let y = min(max(std.minY, activeLayoutBounds.minY), max(activeLayoutBounds.minY, activeLayoutBounds.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Button Actions

    @objc private func modeButtonTapped(_ sender: UIButton) {
        let modes = LayoutArrangementMode.allCases
        guard sender.tag >= 0 && sender.tag < modes.count else { return }
        let newMode = modes[sender.tag]
        guard newMode != parameters.mode else { return }

        parameters.mode = newMode
        pendingSwapSlot = nil

        if newMode == .mirror {
            let axisCoord = LayoutArrangement.resolveMirrorAxis(
                source: parameters.mirrorAxisSource,
                orientation: parameters.mirrorOrientation,
                layoutBounds: activeLayoutBounds,
                region: parameters.region
            )
            parameters.order = LayoutArrangement.suggestedMirrorOrder(
                for: currentPreview,
                axisCoord: axisCoord,
                orientation: parameters.mirrorOrientation
            )
            parameters.mirrorPairOffsets = []
            parameters.mirrorCenterOffset = 0
            parameters.avoidOverlap = true
            syncMirrorAxisSlider()
        } else if newMode != .free {
            parameters.fitSpacingToRegion = true
        }

        AppLogger.shared.debug(
            .layoutGeometry,
            event: "layout.arrange.mode_changed",
            "Switched arrangement mode",
            fields: [
                "mode": .string(newMode.rawValue),
                "item_count": .int(Int64(originalItems.count)),
            ]
        )

        updateVisibleControlsForMode()
        syncAllControlsFromParameters()
        rebuildOrderChips()
        emitPreview(reason: "mode_changed")
        if manualPanelOrigin == nil {
            updatePanelFrame(animated: true)
        }
    }

    @objc private func toggleCollapseTapped() {
        isCollapsed.toggle()
        modeScrollView.isHidden = isCollapsed
        bodyScrollView.isHidden = isCollapsed
        footerRow.isHidden = isCollapsed
        dodgeButton.isHidden = isCollapsed
        resetButton.isHidden = isCollapsed
        headerCancelButton.isHidden = !isCollapsed
        headerApplyButton.isHidden = !isCollapsed

        applyIconStyle(
            collapseButton,
            symbol: isCollapsed ? "chevron.up" : "chevron.down",
            fallback: isCollapsed ? "▴" : "▾",
            tint: .arrangementPrimaryLabel,
            accessibility: isCollapsed ? L("Expand") : L("Collapse")
        )
        updatePanelFrame(animated: true)
    }

    @objc private func dodgeAreaTapped() {
        manualPanelOrigin = nil
        updatePanelFrame(animated: true)
    }

    @objc private func resetTapped() {
        let keepMode = parameters.mode
        parameters = LayoutArrangementParameters(
            mode: keepMode,
            region: initialRegion,
            order: keepMode == .mirror
                ? LayoutArrangement.suggestedMirrorOrder(for: originalItems, axisCoord: activeLayoutBounds.midX)
                : Array(0..<originalItems.count),
            avoidOverlap: keepMode == .mirror
        )
        pendingSwapSlot = nil
        isRedrawRegionMode = false

        AppLogger.shared.debug(
            .layoutGeometry,
            event: "layout.arrange.reset",
            "Reset layout arrangement parameters",
            fields: ["mode": .string(keepMode.rawValue)]
        )

        syncAllControlsFromParameters()
        updateVisibleControlsForMode()
        rebuildOrderChips()
        emitPreview(reason: "reset")
    }

    @objc private func toggleRedrawAreaTapped() {
        isRedrawRegionMode.toggle()
        updateRegionActionButtonStyles()
    }

    @objc private func fitAreaTapped() {
        let fitted = LayoutArrangement.boundingRect(of: currentPreview, fallbackBounds: initialRegion)
        parameters.region = clampRegionToBounds(fitted)
        if parameters.mode == .mirror { syncMirrorAxisSlider() }
        updateCanvasVisuals()
        if manualPanelOrigin == nil {
            updatePanelFrame(animated: true)
        }
    }

    @objc private func toggleAvoidOverlapTapped() {
        parameters.avoidOverlap.toggle()
        updateRegionActionButtonStyles()
        emitPreview(reason: "avoid_overlap")
    }

    @objc private func resetFreeOffsetsTapped() {
        parameters.freeOffsets = []
        resetOffsetsButton.isHidden = true
        emitPreview(reason: "reset_free_offsets")
    }

    @objc private func linePresetTapped(_ sender: UIButton) {
        parameters.lineAngleDegrees = CGFloat(sender.tag)
        lineAngleRow.setValue(Float(sender.tag))
        emitPreview(reason: "line_preset")
    }

    @objc private func arcPresetTapped(_ sender: UIButton) {
        let sweep = CGFloat(sender.tag)
        parameters.arcSweepAngleDegrees = sweep
        arcSweepRow.setValue(Float(sweep))
        if sweep >= 360 {
            parameters.arcStartAngleDegrees = -90
            arcStartRow.setValue(-90)
        } else if sweep == 180 {
            parameters.arcStartAngleDegrees = -180
            arcStartRow.setValue(-180)
        }
        emitPreview(reason: "arc_preset")
    }

    @objc private func orderChipTapped(_ sender: UIButton) {
        handleSlotSelectionForSwap(sender.tag)
    }

    private func handleSlotSelectionForSwap(_ slot: Int) {
        guard slot >= 0 && slot < originalItems.count else { return }
        if let first = pendingSwapSlot {
            if first != slot {
                parameters.order = LayoutArrangement.swappedOrder(
                    parameters.order,
                    count: originalItems.count,
                    slotA: first,
                    slotB: slot
                )
                AppLogger.shared.debug(
                    .layoutGeometry,
                    event: "layout.arrange.order_changed",
                    "Swapped arrangement order slots",
                    fields: [
                        "action": .string("swap"),
                        "item_count": .int(Int64(originalItems.count)),
                    ]
                )
                pendingSwapSlot = nil
                rebuildOrderChips()
                emitPreview(reason: "order_swap")
            } else {
                pendingSwapSlot = nil
                rebuildOrderChips()
                updateCanvasVisuals()
            }
        } else {
            pendingSwapSlot = slot
            rebuildOrderChips()
            updateCanvasVisuals()
        }
    }

    @objc private func orderAction1Tapped() {
        pendingSwapSlot = nil
        if parameters.mode == .mirror {
            let axisCoord = LayoutArrangement.resolveMirrorAxis(
                source: parameters.mirrorAxisSource,
                orientation: parameters.mirrorOrientation,
                layoutBounds: activeLayoutBounds,
                region: parameters.region
            )
            parameters.order = LayoutArrangement.suggestedMirrorOrder(
                for: originalItems,
                axisCoord: axisCoord,
                orientation: parameters.mirrorOrientation
            )
            parameters.mirrorPairOffsets = []
            parameters.mirrorCenterOffset = 0
            logOrderChange("auto_pair")
        } else {
            parameters.order = LayoutArrangement.rotatedOrder(parameters.order, count: originalItems.count, by: -1)
            logOrderChange("rotate_ccw")
        }
        rebuildOrderChips()
        emitPreview(reason: "order_action_1")
    }

    @objc private func orderAction2Tapped() {
        pendingSwapSlot = nil
        if parameters.mode == .mirror {
            parameters.order = LayoutArrangement.swappedMirrorSides(parameters.order, count: originalItems.count)
            logOrderChange("swap_sides")
        } else {
            parameters.order = LayoutArrangement.rotatedOrder(parameters.order, count: originalItems.count, by: 1)
            logOrderChange("rotate_cw")
        }
        rebuildOrderChips()
        emitPreview(reason: "order_action_2")
    }

    @objc private func orderAction3Tapped() {
        pendingSwapSlot = nil
        parameters.order = LayoutArrangement.reversedOrder(parameters.order, count: originalItems.count)
        logOrderChange("reverse")
        rebuildOrderChips()
        emitPreview(reason: "order_action_3")
    }

    private func logOrderChange(_ action: String) {
        AppLogger.shared.debug(
            .layoutGeometry,
            event: "layout.arrange.order_changed",
            "Updated arrangement item order",
            fields: [
                "action": .string(action),
                "item_count": .int(Int64(originalItems.count)),
            ]
        )
    }

    @objc private func cancelTapped() {
        guard !didFinish else { return }
        didFinish = true
        onPreview(originalItems)
        AppLogger.shared.info(
            .layoutEditor,
            event: "layout.arrange.finished",
            "Cancelled layout arrangement panel",
            fields: [
                "confirmed": .bool(false),
                "mode": .string(parameters.mode.rawValue),
                "item_count": .int(Int64(originalItems.count)),
            ]
        )
        onFinish(false)
    }

    @objc private func applyTapped() {
        guard !didFinish else { return }
        didFinish = true
        onPreview(currentPreview)
        AppLogger.shared.info(
            .layoutEditor,
            event: "layout.arrange.finished",
            "Confirmed layout arrangement panel",
            fields: [
                "confirmed": .bool(true),
                "mode": .string(parameters.mode.rawValue),
                "item_count": .int(Int64(originalItems.count)),
            ]
        )
        onFinish(true)
    }

    // MARK: - Styling & Localization Helpers

    private func L(_ key: String) -> String {
        LocalizationHelper.localizedString(forKey: key)
    }

    private func configureIconButton(
        _ button: UIButton,
        symbol: String,
        fallback: String,
        tint: UIColor,
        accessibility: String,
        action: Selector
    ) {
        applyIconStyle(button, symbol: symbol, fallback: fallback, tint: tint, accessibility: accessibility)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).withPriority(.arrangementFlexibleRequired).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func applyIconStyle(
        _ button: UIButton,
        symbol: String,
        fallback: String,
        tint: UIColor,
        accessibility: String
    ) {
        if #available(iOS 13.0, *) {
            let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
            button.setTitle(nil, for: .normal)
        } else {
            button.setImage(nil, for: .normal)
            button.setTitle(fallback, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        }
        button.tintColor = tint
        button.accessibilityLabel = accessibility
    }

    private func configurePillButton(_ button: UIButton, title: String, action: Selector) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.78
        button.setTitleColor(.arrangementPrimaryLabel, for: .normal)
        button.backgroundColor = UIColor.arrangementSecondaryFill
        button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        button.layer.cornerRadius = 7
        button.layer.masksToBounds = true
        button.heightAnchor.constraint(equalToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func configureCompactActionButton(_ button: UIButton, title: String, action: Selector) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 10, weight: .semibold)
        button.setTitleColor(.systemTeal, for: .normal)
        button.backgroundColor = UIColor.arrangementSecondaryFill
        button.contentEdgeInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        button.layer.cornerRadius = 6
        button.addTarget(self, action: action, for: .touchUpInside)
    }
}

// MARK: - Compact Reusable Control Rows

@MainActor
private final class ArrangementSliderRow: UIStackView {
    enum ValueFormat {
        case multiplier
        case degrees
        case points
        case percent
    }

    private let titleLabel = UILabel()
    private let slider = UISlider()
    private let valueLabel = UILabel()
    private var format: ValueFormat = .points
    private var onChange: ((Float) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        spacing = 6
        heightAnchor.constraint(equalToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .arrangementPrimaryLabel
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.78
        titleLabel.widthAnchor.constraint(equalToConstant: 76).withPriority(.arrangementFlexibleRequired).isActive = true

        slider.isContinuous = true
        slider.tintColor = .systemTeal
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        valueLabel.textColor = .arrangementSecondaryLabel
        valueLabel.textAlignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 38).withPriority(.arrangementFlexibleRequired).isActive = true

        addArrangedSubview(titleLabel)
        addArrangedSubview(slider)
        addArrangedSubview(valueLabel)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, min: Float, max: Float, value: Float, format: ValueFormat, onChange: @escaping (Float) -> Void) {
        self.format = format
        self.onChange = onChange
        titleLabel.text = title
        slider.minimumValue = min
        slider.maximumValue = Swift.max(min + 0.01, max)
        slider.value = Swift.min(Swift.max(value, min), slider.maximumValue)
        updateReadout()
    }

    func setTitle(_ title: String) {
        titleLabel.text = title
    }

    func setRange(min: Float, max: Float) {
        slider.minimumValue = min
        slider.maximumValue = Swift.max(min + 0.01, max)
    }

    func setValue(_ value: Float) {
        slider.value = Swift.min(Swift.max(value, slider.minimumValue), slider.maximumValue)
        updateReadout()
    }

    @objc private func sliderChanged() {
        updateReadout()
        onChange?(slider.value)
    }

    private func updateReadout() {
        switch format {
        case .multiplier:
            valueLabel.text = String(format: "%.2fx", slider.value)
        case .degrees:
            valueLabel.text = "\(Int(slider.value.rounded()))°"
        case .points:
            valueLabel.text = "\(Int(slider.value.rounded()))"
        case .percent:
            valueLabel.text = "\(Int((slider.value * 100).rounded()))%"
        }
    }
}

@MainActor
private final class ArrangementSwitchRow: UIStackView {
    private let titleLabel = UILabel()
    private let toggle = UISwitch()
    private var onChange: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        spacing = 6
        heightAnchor.constraint(equalToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .arrangementPrimaryLabel
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toggle.onTintColor = .systemTeal
        toggle.transform = CGAffineTransform(scaleX: 0.76, y: 0.76)
        toggle.addTarget(self, action: #selector(switchChanged), for: .valueChanged)

        addArrangedSubview(titleLabel)
        addArrangedSubview(toggle)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        titleLabel.text = title
        toggle.isOn = isOn
        self.onChange = onChange
    }

    func setTitle(_ title: String) {
        titleLabel.text = title
    }

    func setOn(_ isOn: Bool) {
        toggle.isOn = isOn
    }

    @objc private func switchChanged() {
        onChange?(toggle.isOn)
    }
}

@MainActor
private final class ArrangementSegmentedRow: UIStackView {
    private let titleLabel = UILabel()
    private let segmented = UISegmentedControl()
    private var onChange: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        spacing = 6
        heightAnchor.constraint(equalToConstant: 28).withPriority(.arrangementFlexibleRequired).isActive = true

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .arrangementPrimaryLabel
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.78
        titleLabel.widthAnchor.constraint(equalToConstant: 64).withPriority(.arrangementFlexibleRequired).isActive = true

        segmented.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 11, weight: .medium)], for: .normal)
        segmented.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)

        addArrangedSubview(titleLabel)
        addArrangedSubview(segmented)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, items: [String], selectedIndex: Int, onChange: @escaping (Int) -> Void) {
        titleLabel.text = title
        segmented.removeAllSegments()
        for (idx, item) in items.enumerated() {
            segmented.insertSegment(withTitle: item, at: idx, animated: false)
        }
        if selectedIndex >= 0 && selectedIndex < items.count {
            segmented.selectedSegmentIndex = selectedIndex
        }
        self.onChange = onChange
    }

    func setSelectedIndex(_ index: Int) {
        if index >= 0 && index < segmented.numberOfSegments {
            segmented.selectedSegmentIndex = index
        }
    }

    @objc private func segmentChanged() {
        onChange?(segmented.selectedSegmentIndex)
    }
}

@MainActor
private final class ArrangementStepperRow: UIStackView {
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let minusButton = UIButton(type: .system)
    private let plusButton = UIButton(type: .system)
    private var minValue = 0
    private var maxValue = 12
    private var currentValue = 0
    private var zeroText = "Auto"
    private var onChange: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        spacing = 6
        heightAnchor.constraint(equalToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .arrangementPrimaryLabel
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        valueLabel.textColor = .arrangementPrimaryLabel
        valueLabel.textAlignment = .center
        valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).withPriority(.arrangementFlexibleRequired).isActive = true

        for (btn, title, action) in [(minusButton, "−", #selector(decrement)), (plusButton, "+", #selector(increment))] {
            btn.setTitle(title, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
            btn.setTitleColor(.arrangementPrimaryLabel, for: .normal)
            btn.backgroundColor = UIColor.arrangementSecondaryFill
            btn.layer.cornerRadius = 6
            btn.widthAnchor.constraint(equalToConstant: 26).withPriority(.arrangementFlexibleRequired).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 24).withPriority(.arrangementFlexibleRequired).isActive = true
            btn.addTarget(self, action: action, for: .touchUpInside)
        }

        addArrangedSubview(titleLabel)
        addArrangedSubview(minusButton)
        addArrangedSubview(valueLabel)
        addArrangedSubview(plusButton)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, min: Int, max: Int, value: Int, zeroText: String, onChange: @escaping (Int) -> Void) {
        titleLabel.text = title
        self.minValue = min
        self.maxValue = Swift.max(min, max)
        self.zeroText = zeroText
        self.currentValue = Swift.min(Swift.max(value, minValue), maxValue)
        self.onChange = onChange
        updateReadout()
    }

    func setValue(_ value: Int) {
        currentValue = Swift.min(Swift.max(value, minValue), maxValue)
        updateReadout()
    }

    @objc private func decrement() {
        guard currentValue > minValue else { return }
        currentValue -= 1
        updateReadout()
        onChange?(currentValue)
    }

    @objc private func increment() {
        guard currentValue < maxValue else { return }
        currentValue += 1
        updateReadout()
        onChange?(currentValue)
    }

    private func updateReadout() {
        valueLabel.text = (currentValue == 0) ? zeroText : "\(currentValue)"
        minusButton.alpha = currentValue > minValue ? 1.0 : 0.35
        plusButton.alpha = currentValue < maxValue ? 1.0 : 0.35
    }
}

// MARK: - iOS 12+ Compatible Dynamic Color Helpers

private extension UILayoutPriority {
    /// High non-required priority (999) so fixed row/icon dimensions win over intrinsic hugging/compression
    /// when visible, while yielding cleanly to UIStackView's required 0-size hiding constraints (`UISV-hiding`).
    static let arrangementFlexibleRequired = UILayoutPriority(999)
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

private extension UIColor {
    static var arrangementPrimaryLabel: UIColor {
        if #available(iOS 13.0, *) { return .label }
        return .white
    }

    static var arrangementSecondaryLabel: UIColor {
        if #available(iOS 13.0, *) { return .secondaryLabel }
        return UIColor.white.withAlphaComponent(0.72)
    }

    static var arrangementSecondaryFill: UIColor {
        if #available(iOS 13.0, *) { return .secondarySystemFill }
        return UIColor.white.withAlphaComponent(0.14)
    }
}

#endif
