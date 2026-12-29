//
//  WidgetQuickActionBar.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

#if !os(tvOS)

protocol WidgetQuickActionBarDelegate: AnyObject {
    func quickActionBarDidTapUndo(_ bar: WidgetQuickActionBar)
    func quickActionBarDidTapDelete(_ bar: WidgetQuickActionBar)
    func quickActionBarDidTapDetailConfig(_ bar: WidgetQuickActionBar)
    func quickActionBarDidTapMultiSelect(_ bar: WidgetQuickActionBar)
    func quickActionBarDidBeginAlphaChange(_ bar: WidgetQuickActionBar)
    func quickActionBar(_ bar: WidgetQuickActionBar, didChangeAlpha alpha: CGFloat)
    func quickActionBarDidEndAlphaChange(_ bar: WidgetQuickActionBar, finalAlpha: CGFloat)
    func quickActionBarDidDismiss(_ bar: WidgetQuickActionBar)
}

extension WidgetQuickActionBarDelegate {
    func quickActionBarDidTapMultiSelect(_ bar: WidgetQuickActionBar) {}
}

/// Compact floating quick action bar triggered by long-pressing a component in the layout editor.
/// Provides Undo, Delete, Open Detail Config, and Background Opacity slider without occluding the component.
final class WidgetQuickActionBar: UIView {
    nonisolated static let preferredBarSize = CGSize(width: 244, height: 84)
    nonisolated static let componentMargin: CGFloat = 10
    nonisolated static let edgePadding: CGFloat = 8

    weak var delegate: WidgetQuickActionBarDelegate?

    private let blurView: UIVisualEffectView
    private let rootStack = UIStackView()
    private let actionsRow = UIStackView()
    private let sliderRow = UIStackView()

    private let undoButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let detailButton = UIButton(type: .system)
    private let multiSelectButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private let alphaIconView = UIImageView()
    private let alphaSlider = UISlider()
    private let alphaValueLabel = UILabel()

    private var isAdjustingAlpha = false

    override init(frame: CGRect) {
        if #available(iOS 13.0, *) {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        } else {
            blurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        }
        super.init(frame: CGRect(origin: frame.origin, size: Self.preferredBarSize))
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
        blurView.layer.cornerRadius = 14
        blurView.layer.masksToBounds = true
        if #available(iOS 13.0, *) {
            blurView.layer.borderColor = UIColor.separator.cgColor
        } else {
            blurView.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        }
        blurView.layer.borderWidth = 0.75
        addSubview(blurView)

        rootStack.axis = .vertical
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 8),
            rootStack.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -8),
            rootStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 10),
            rootStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -10),
        ])

        actionsRow.axis = .horizontal
        actionsRow.distribution = .fillEqually
        actionsRow.alignment = .center
        actionsRow.spacing = 6

        configureButton(
            undoButton,
            symbol: "arrow.uturn.backward",
            fallbackTitle: LocalizationHelper.localizedString(forKey: "Undo"),
            tint: nil,
            accessibility: LocalizationHelper.localizedString(forKey: "Undo"),
            action: #selector(undoTapped)
        )
        configureButton(
            deleteButton,
            symbol: "trash",
            fallbackTitle: LocalizationHelper.localizedString(forKey: "Delete"),
            tint: .systemRed,
            accessibility: LocalizationHelper.localizedString(forKey: "Delete"),
            action: #selector(deleteTapped)
        )
        configureButton(
            detailButton,
            symbol: "slider.horizontal.3",
            fallbackTitle: LocalizationHelper.localizedString(forKey: "Configure"),
            tint: .systemTeal,
            accessibility: LocalizationHelper.localizedString(forKey: "Detail Configuration"),
            action: #selector(detailTapped)
        )
        configureButton(
            multiSelectButton,
            symbol: "square.on.square",
            fallbackTitle: LocalizationHelper.localizedString(forKey: "Select"),
            tint: .systemOrange,
            accessibility: LocalizationHelper.localizedString(forKey: "Multi-Select"),
            action: #selector(multiSelectTapped)
        )
        configureButton(
            closeButton,
            symbol: "xmark.circle.fill",
            fallbackTitle: "×",
            tint: .secondaryLabelIfAvailable,
            accessibility: LocalizationHelper.localizedString(forKey: "Close"),
            action: #selector(closeTapped)
        )

        actionsRow.addArrangedSubview(undoButton)
        actionsRow.addArrangedSubview(deleteButton)
        actionsRow.addArrangedSubview(detailButton)
        actionsRow.addArrangedSubview(multiSelectButton)
        actionsRow.addArrangedSubview(closeButton)

        sliderRow.axis = .horizontal
        sliderRow.alignment = .center
        sliderRow.spacing = 6

        if #available(iOS 13.0, *) {
            alphaIconView.image = UIImage(systemName: "circle.lefthalf.filled")
            alphaIconView.tintColor = .secondaryLabel
        }
        alphaIconView.contentMode = .scaleAspectFit
        alphaIconView.widthAnchor.constraint(equalToConstant: 16).isActive = true
        alphaIconView.heightAnchor.constraint(equalToConstant: 16).isActive = true

        alphaSlider.minimumValue = -1.0
        alphaSlider.maximumValue = 1.0
        alphaSlider.isContinuous = true
        alphaSlider.addTarget(self, action: #selector(alphaSliderTouchDown), for: .touchDown)
        alphaSlider.addTarget(self, action: #selector(alphaSliderChanged), for: .valueChanged)
        alphaSlider.addTarget(self, action: #selector(alphaSliderTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        alphaValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        if #available(iOS 13.0, *) {
            alphaValueLabel.textColor = .label
        } else {
            alphaValueLabel.textColor = .white
        }
        alphaValueLabel.textAlignment = .right
        alphaValueLabel.widthAnchor.constraint(equalToConstant: 38).isActive = true

        sliderRow.addArrangedSubview(alphaIconView)
        sliderRow.addArrangedSubview(alphaSlider)
        sliderRow.addArrangedSubview(alphaValueLabel)

        rootStack.addArrangedSubview(actionsRow)
        rootStack.addArrangedSubview(sliderRow)
    }

    private func configureButton(
        _ button: UIButton,
        symbol: String,
        fallbackTitle: String,
        tint: UIColor?,
        accessibility: String,
        action: Selector
    ) {
        if #available(iOS 13.0, *) {
            let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
            button.tintColor = tint ?? .label
        } else {
            button.setTitle(fallbackTitle, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            button.tintColor = tint ?? .white
        }
        button.accessibilityLabel = accessibility
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            blurView.layer.borderColor = UIColor.separator.cgColor
        }
    }

    // Consume all touches on the bar so underlying components never receive them.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}

    func configure(
        canUndo: Bool,
        currentAlpha: CGFloat,
        minAlpha: Float = -1.0,
        maxAlpha: Float = 1.0
    ) {
        undoButton.isEnabled = canUndo
        undoButton.alpha = canUndo ? 1.0 : 0.35
        alphaSlider.minimumValue = minAlpha
        alphaSlider.maximumValue = maxAlpha
        alphaSlider.value = Float(min(max(currentAlpha, CGFloat(minAlpha)), CGFloat(maxAlpha)))
        updateAlphaReadout(alphaSlider.value)
    }

    func show(near targetFrame: CGRect, in containerView: UIView, animated: Bool = true) {
        let computed = Self.computeFrame(
            targetFrame: targetFrame,
            barSize: Self.preferredBarSize,
            containerBounds: containerView.bounds,
            safeAreaInsets: containerView.safeAreaInsets
        )
        frame = computed
        containerView.bringSubviewToFront(self)
        if isHidden {
            isHidden = false
            if animated {
                alpha = 0
                transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
                UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    self.alpha = 1
                    self.transform = .identity
                }
            } else {
                alpha = 1
                transform = .identity
            }
        }
    }

    func reposition(near targetFrame: CGRect, in containerView: UIView) {
        guard !isHidden else { return }
        frame = Self.computeFrame(
            targetFrame: targetFrame,
            barSize: Self.preferredBarSize,
            containerBounds: containerView.bounds,
            safeAreaInsets: containerView.safeAreaInsets
        )
    }

    func hide(animated: Bool = true) {
        guard !isHidden else { return }
        isAdjustingAlpha = false
        if animated {
            UIView.animate(withDuration: 0.12, animations: {
                self.alpha = 0
            }, completion: { _ in
                self.isHidden = true
                self.alpha = 1
                self.transform = .identity
            })
        } else {
            isHidden = true
            alpha = 1
            transform = .identity
        }
    }

    /// Pure placement algorithm that keeps the bar inside safe bounds and avoids occluding `targetFrame`.
    nonisolated static func computeFrame(
        targetFrame: CGRect,
        barSize: CGSize = preferredBarSize,
        containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets
    ) -> CGRect {
        let safeRect = CGRect(
            x: containerBounds.minX + safeAreaInsets.left + edgePadding,
            y: containerBounds.minY + safeAreaInsets.top + edgePadding,
            width: max(barSize.width, containerBounds.width - safeAreaInsets.left - safeAreaInsets.right - edgePadding * 2),
            height: max(barSize.height, containerBounds.height - safeAreaInsets.top - safeAreaInsets.bottom - edgePadding * 2)
        )

        func clampX(_ x: CGFloat) -> CGFloat {
            min(max(x, safeRect.minX), max(safeRect.minX, safeRect.maxX - barSize.width))
        }
        func clampY(_ y: CGFloat) -> CGFloat {
            min(max(y, safeRect.minY), max(safeRect.minY, safeRect.maxY - barSize.height))
        }

        let centeredX = clampX(targetFrame.midX - barSize.width * 0.5)
        let centeredY = clampY(targetFrame.midY - barSize.height * 0.5)

        let candidates: [CGRect] = [
            // 1. Above target
            CGRect(x: centeredX, y: targetFrame.minY - componentMargin - barSize.height, width: barSize.width, height: barSize.height),
            // 2. Below target
            CGRect(x: centeredX, y: targetFrame.maxY + componentMargin, width: barSize.width, height: barSize.height),
            // 3. Right of target
            CGRect(x: targetFrame.maxX + componentMargin, y: centeredY, width: barSize.width, height: barSize.height),
            // 4. Left of target
            CGRect(x: targetFrame.minX - componentMargin - barSize.width, y: centeredY, width: barSize.width, height: barSize.height),
        ]

        // Prefer the first candidate that fits completely inside safeRect without overlapping targetFrame
        for candidate in candidates {
            if safeRect.contains(candidate) && !candidate.intersects(targetFrame) {
                return candidate
            }
        }

        // Fallback: clamp each candidate into safeRect and pick the one with minimum intersection area with targetFrame
        var bestRect = CGRect(x: centeredX, y: safeRect.minY, width: barSize.width, height: barSize.height)
        var bestOverlap = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let clamped = CGRect(x: clampX(candidate.minX), y: clampY(candidate.minY), width: barSize.width, height: barSize.height)
            let inter = clamped.intersection(targetFrame)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area < bestOverlap {
                bestOverlap = area
                bestRect = clamped
                if area <= 0 { break }
            }
        }
        return bestRect
    }

    private func updateAlphaReadout(_ value: Float) {
        let percent = Int((abs(value) * 100).rounded())
        alphaValueLabel.text = "\(percent)%"
    }

    @objc private func undoTapped() {
        delegate?.quickActionBarDidTapUndo(self)
    }

    @objc private func deleteTapped() {
        delegate?.quickActionBarDidTapDelete(self)
    }

    @objc private func detailTapped() {
        delegate?.quickActionBarDidTapDetailConfig(self)
    }

    @objc private func multiSelectTapped() {
        delegate?.quickActionBarDidTapMultiSelect(self)
    }

    @objc private func closeTapped() {
        hide(animated: true)
        delegate?.quickActionBarDidDismiss(self)
    }

    @objc private func alphaSliderTouchDown() {
        isAdjustingAlpha = true
        delegate?.quickActionBarDidBeginAlphaChange(self)
    }

    @objc private func alphaSliderChanged() {
        updateAlphaReadout(alphaSlider.value)
        delegate?.quickActionBar(self, didChangeAlpha: CGFloat(alphaSlider.value))
    }

    @objc private func alphaSliderTouchUp() {
        guard isAdjustingAlpha else { return }
        isAdjustingAlpha = false
        updateAlphaReadout(alphaSlider.value)
        delegate?.quickActionBarDidEndAlphaChange(self, finalAlpha: CGFloat(alphaSlider.value))
    }
}

private extension UIColor {
    static var secondaryLabelIfAvailable: UIColor {
        if #available(iOS 13.0, *) {
            return .secondaryLabel
        }
        return UIColor.white.withAlphaComponent(0.75)
    }
}

#endif
