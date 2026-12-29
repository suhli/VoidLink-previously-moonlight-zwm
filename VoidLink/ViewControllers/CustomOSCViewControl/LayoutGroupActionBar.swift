//
//  LayoutGroupActionBar.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

#if !os(tvOS)

// MARK: - ABXY Xbox <-> Nintendo Switch Swap Helper

enum LayoutABXYFace: CaseIterable, Hashable {
    case a
    case b
    case x
    case y
}

enum LayoutABXYSwapHelper {
    static func face(for target: EditorSelectionTarget) -> LayoutABXYFace? {
        switch target {
        case .widget(let widget):
            switch widget.cmdString.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "OSCA": return .a
            case "OSCB": return .b
            case "OSCX": return .x
            case "OSCY": return .y
            default: return nil
            }
        case .legacyLayer(let layer):
            switch layer.name ?? "" {
            case "aButton": return .a
            case "bButton": return .b
            case "xButton": return .x
            case "yButton": return .y
            default: return nil
            }
        case .none:
            return nil
        }
    }

    static func matchedTargets(in targets: [EditorSelectionTarget]) -> [LayoutABXYFace: EditorSelectionTarget]? {
        guard targets.count == 4 else { return nil }
        var map: [LayoutABXYFace: EditorSelectionTarget] = [:]
        for target in targets {
            guard let matchedFace = face(for: target), map[matchedFace] == nil else {
                return nil
            }
            map[matchedFace] = target
        }
        return map.count == 4 ? map : nil
    }

    /// Swaps A <-> B and X <-> Y positions/angles while leaving every control's command mapping intact.
    static func swappedPositionsAndAngles(
        from current: [LayoutABXYFace: (center: CGPoint, angle: CGFloat)]
    ) -> [LayoutABXYFace: (center: CGPoint, angle: CGFloat)] {
        var result = current
        if let a = current[.a], let b = current[.b] {
            result[.a] = b
            result[.b] = a
        }
        if let x = current[.x], let y = current[.y] {
            result[.x] = y
            result[.y] = x
        }
        return result
    }
}

// MARK: - Floating Multi-Select & Group Contextual Bar

protocol LayoutGroupActionBarDelegate: AnyObject {
    func groupActionBarDidTapEnterMultiSelect(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapExitMultiSelect(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapGroup(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapUngroup(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapArrange(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapSwapABXY(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapEditSingleMember(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapSelectGroup(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapDeleteSelection(_ bar: LayoutGroupActionBar)
    func groupActionBarDidTapDismissGroup(_ bar: LayoutGroupActionBar)
}

/// Compact floating entry & contextual action bar for multi-selection, grouping, arrangement,
/// single-member drill-down, and Xbox/NS ABXY swapping in the layout editor.
final class LayoutGroupActionBar: UIView {
    enum Mode: Equatable {
        case hidden
        case idlePill
        case groupSelected(count: Int, canSwapABXY: Bool)
        case singleMemberInGroup(groupCount: Int)
        case multiSelect(
            count: Int,
            canGroup: Bool,
            isRegroup: Bool,
            canUngroup: Bool,
            canArrange: Bool,
            canSwapABXY: Bool
        )
    }

    weak var delegate: LayoutGroupActionBarDelegate?
    private(set) var currentMode: Mode = .hidden

    private let blurView: UIVisualEffectView
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()

    private let statusLabel = UILabel()
    private let idleMultiSelectButton = UIButton(type: .system)
    private let groupButton = UIButton(type: .system)
    private let ungroupButton = UIButton(type: .system)
    private let arrangeButton = UIButton(type: .system)
    private let swapABXYButton = UIButton(type: .system)
    private let editOneButton = UIButton(type: .system)
    private let selectGroupButton = UIButton(type: .system)
    private let enterMultiFromGroupButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    private static let barHeight: CGFloat = 42
    private static let edgePadding: CGFloat = 10
    private static let contentHorizontalPadding: CGFloat = 10

    override init(frame: CGRect) {
        if #available(iOS 13.0, *) {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        } else {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        }
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        if #available(iOS 13.0, *) {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        } else {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        }
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        backgroundColor = .clear
        isUserInteractionEnabled = true
        isHidden = true

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 10

        blurView.frame = bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.layer.cornerRadius = Self.barHeight * 0.5
        blurView.layer.masksToBounds = true
        if #available(iOS 13.0, *) {
            blurView.layer.borderColor = UIColor.separator.cgColor
        } else {
            blurView.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        }
        blurView.layer.borderWidth = 0.75
        addSubview(blurView)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.delaysContentTouches = false
        blurView.contentView.addSubview(scrollView)

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 6
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: blurView.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: Self.contentHorizontalPadding),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -Self.contentHorizontalPadding),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        if #available(iOS 13.0, *) {
            statusLabel.textColor = .secondaryLabel
        } else {
            statusLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        }
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configurePillButton(
            idleMultiSelectButton,
            title: LocalizationHelper.localizedString(forKey: "Multi-Select"),
            symbol: "square.on.square",
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Multi-Select"),
            action: #selector(enterMultiSelectTapped)
        )
        configurePillButton(
            arrangeButton,
            title: LocalizationHelper.localizedString(forKey: "Arrange"),
            symbol: "square.grid.2x2",
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Arrange"),
            action: #selector(arrangeTapped)
        )
        configurePillButton(
            groupButton,
            title: LocalizationHelper.localizedString(forKey: "Group"),
            symbol: "rectangle.stack",
            tint: .systemOrange,
            accessibility: LocalizationHelper.localizedString(forKey: "Group"),
            action: #selector(groupTapped)
        )
        configurePillButton(
            ungroupButton,
            title: LocalizationHelper.localizedString(forKey: "Ungroup"),
            symbol: "minus.circle",
            tint: .systemOrange,
            accessibility: LocalizationHelper.localizedString(forKey: "Ungroup"),
            action: #selector(ungroupTapped)
        )
        configurePillButton(
            swapABXYButton,
            title: LocalizationHelper.localizedString(forKey: "Xbox ↔ NS"),
            symbol: "arrow.left.arrow.right",
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Swap Xbox / Nintendo Switch ABXY Layout"),
            action: #selector(swapABXYTapped)
        )
        configurePillButton(
            editOneButton,
            title: LocalizationHelper.localizedString(forKey: "Edit One"),
            symbol: "pencil",
            tint: nil,
            accessibility: LocalizationHelper.localizedString(forKey: "Edit One"),
            action: #selector(editOneTapped)
        )
        configurePillButton(
            selectGroupButton,
            title: LocalizationHelper.localizedString(forKey: "Select Group"),
            symbol: "rectangle.stack",
            tint: .systemOrange,
            accessibility: LocalizationHelper.localizedString(forKey: "Select Group"),
            action: #selector(selectGroupTapped)
        )
        configurePillButton(
            enterMultiFromGroupButton,
            title: LocalizationHelper.localizedString(forKey: "Select"),
            symbol: "square.on.square",
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Multi-Select"),
            action: #selector(enterMultiSelectTapped)
        )
        configurePillButton(
            deleteButton,
            title: LocalizationHelper.localizedString(forKey: "Delete"),
            symbol: "trash",
            tint: .systemRed,
            accessibility: LocalizationHelper.localizedString(forKey: "Delete"),
            action: #selector(deleteTapped)
        )
        configurePillButton(
            doneButton,
            title: LocalizationHelper.localizedString(forKey: "Done"),
            symbol: "checkmark",
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Done"),
            action: #selector(doneTapped)
        )
        configurePillButton(
            dismissButton,
            title: nil,
            symbol: "xmark.circle.fill",
            fallbackTitle: "×",
            tint: nil,
            accessibility: LocalizationHelper.localizedString(forKey: "Close"),
            action: #selector(dismissTapped)
        )

        let arranged: [UIView] = [
            statusLabel,
            idleMultiSelectButton,
            arrangeButton,
            groupButton,
            swapABXYButton,
            editOneButton,
            selectGroupButton,
            ungroupButton,
            enterMultiFromGroupButton,
            deleteButton,
            doneButton,
            dismissButton,
        ]
        for item in arranged {
            item.isHidden = true
            stackView.addArrangedSubview(item)
        }
    }

    private func configurePillButton(
        _ button: UIButton,
        title: String?,
        symbol: String,
        fallbackTitle: String? = nil,
        tint: UIColor?,
        accessibility: String,
        action: Selector
    ) {
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        button.layer.cornerRadius = 13
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true

        if #available(iOS 13.0, *) {
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            if let img = UIImage(systemName: symbol, withConfiguration: symbolConfig) {
                button.setImage(img, for: .normal)
            }
            let resolvedTint = tint ?? .label
            button.tintColor = resolvedTint
            button.setTitleColor(resolvedTint, for: .normal)
            button.setTitleColor(resolvedTint.withAlphaComponent(0.35), for: .disabled)
            if let title, !title.isEmpty {
                button.setTitle(" \(title)", for: .normal)
            } else {
                button.setTitle(nil, for: .normal)
            }
        } else {
            let resolvedTint = tint ?? .white
            button.tintColor = resolvedTint
            button.setTitleColor(resolvedTint, for: .normal)
            button.setTitleColor(resolvedTint.withAlphaComponent(0.35), for: .disabled)
            button.setTitle(title ?? fallbackTitle, for: .normal)
        }
        button.accessibilityLabel = accessibility
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            blurView.layer.borderColor = UIColor.separator.cgColor
        }
    }

    // Consume touches on the floating bar so they never leak to canvas widgets.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}

    func apply(
        mode: Mode,
        in containerView: UIView,
        avoidingSelectionRect: CGRect? = nil,
        toolbarBottomY: CGFloat = 0
    ) {
        currentMode = mode
        for view in stackView.arrangedSubviews {
            view.isHidden = true
            view.alpha = 1.0
            if let btn = view as? UIButton {
                btn.isEnabled = true
            }
        }

        switch mode {
        case .hidden:
            isHidden = true
            return

        case .idlePill:
            idleMultiSelectButton.isHidden = false

        case .groupSelected(let count, let canSwapABXY):
            statusLabel.text = LocalizationHelper.localizedString(forKey: "Group · %d", count)
            statusLabel.isHidden = false
            arrangeButton.isHidden = false
            arrangeButton.isEnabled = count >= 2
            editOneButton.isHidden = false
            swapABXYButton.isHidden = !canSwapABXY
            ungroupButton.isHidden = false
            enterMultiFromGroupButton.isHidden = false
            deleteButton.isHidden = false
            deleteButton.isEnabled = count > 0
            dismissButton.isHidden = false

        case .singleMemberInGroup(let groupCount):
            statusLabel.text = LocalizationHelper.localizedString(forKey: "In Group · %d", groupCount)
            statusLabel.isHidden = false
            selectGroupButton.isHidden = false
            ungroupButton.isHidden = false

        case .multiSelect(let count, let canGroup, let isRegroup, let canUngroup, let canArrange, let canSwapABXY):
            if count == 0 {
                statusLabel.text = LocalizationHelper.localizedString(forKey: "Tap or drag to select")
            } else {
                statusLabel.text = LocalizationHelper.localizedString(forKey: "%d selected", count)
            }
            statusLabel.isHidden = false

            let groupTitle = LocalizationHelper.localizedString(forKey: isRegroup ? "Regroup" : "Group")
            if #available(iOS 13.0, *) {
                groupButton.setTitle(" \(groupTitle)", for: .normal)
            } else {
                groupButton.setTitle(groupTitle, for: .normal)
            }
            groupButton.accessibilityLabel = groupTitle
            groupButton.isHidden = false
            groupButton.isEnabled = canGroup
            groupButton.alpha = canGroup ? 1.0 : 0.4

            ungroupButton.isHidden = !canUngroup
            ungroupButton.isEnabled = canUngroup

            arrangeButton.isHidden = false
            arrangeButton.isEnabled = canArrange
            arrangeButton.alpha = canArrange ? 1.0 : 0.4

            swapABXYButton.isHidden = !canSwapABXY

            deleteButton.isHidden = false
            deleteButton.isEnabled = count > 0
            deleteButton.alpha = count > 0 ? 1.0 : 0.4

            doneButton.isHidden = false
        }

        isHidden = false
        reposition(in: containerView, avoidingSelectionRect: avoidingSelectionRect, toolbarBottomY: toolbarBottomY)
    }

    func reposition(
        in containerView: UIView,
        avoidingSelectionRect: CGRect? = nil,
        toolbarBottomY: CGFloat = 0
    ) {
        guard !isHidden, containerView.bounds.width > 0, containerView.bounds.height > 0 else { return }
        stackView.setNeedsLayout()
        stackView.layoutIfNeeded()

        let safe = containerView.safeAreaInsets
        let maxAvailableWidth = max(120, containerView.bounds.width - safe.left - safe.right - Self.edgePadding * 2)
        let fittingWidth = stackView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + Self.contentHorizontalPadding * 2
        let width = min(maxAvailableWidth, max(88, ceil(fittingWidth)))
        let height = Self.barHeight

        let x = floor(containerView.bounds.minX + safe.left + (containerView.bounds.width - safe.left - safe.right - width) * 0.5)
        let bottomY = containerView.bounds.maxY - safe.bottom - height - Self.edgePadding
        let topFallbackY = max(containerView.bounds.minY + safe.top + Self.edgePadding, toolbarBottomY + 8)

        var y = bottomY
        if case .idlePill = currentMode {
            // Keep idle Multi-Select entry consistently anchored near bottom-center.
            y = bottomY
        } else if let selectionRect = avoidingSelectionRect, !selectionRect.isNull, !selectionRect.isEmpty {
            let bottomFrame = CGRect(x: x, y: bottomY, width: width, height: height)
            let topFrame = CGRect(x: x, y: topFallbackY, width: width, height: height)
            if bottomFrame.intersects(selectionRect), !topFrame.intersects(selectionRect), topFallbackY + height < bottomY {
                y = topFallbackY
            }
        }

        frame = CGRect(x: x, y: y, width: width, height: height)
        scrollView.isScrollEnabled = fittingWidth > maxAvailableWidth + 1
        scrollView.contentOffset = .zero
    }

    // MARK: - Button Actions

    @objc private func enterMultiSelectTapped() {
        delegate?.groupActionBarDidTapEnterMultiSelect(self)
    }

    @objc private func doneTapped() {
        delegate?.groupActionBarDidTapExitMultiSelect(self)
    }

    @objc private func groupTapped() {
        delegate?.groupActionBarDidTapGroup(self)
    }

    @objc private func ungroupTapped() {
        delegate?.groupActionBarDidTapUngroup(self)
    }

    @objc private func arrangeTapped() {
        delegate?.groupActionBarDidTapArrange(self)
    }

    @objc private func swapABXYTapped() {
        delegate?.groupActionBarDidTapSwapABXY(self)
    }

    @objc private func editOneTapped() {
        delegate?.groupActionBarDidTapEditSingleMember(self)
    }

    @objc private func selectGroupTapped() {
        delegate?.groupActionBarDidTapSelectGroup(self)
    }

    @objc private func deleteTapped() {
        delegate?.groupActionBarDidTapDeleteSelection(self)
    }

    @objc private func dismissTapped() {
        delegate?.groupActionBarDidTapDismissGroup(self)
    }
}

#endif
