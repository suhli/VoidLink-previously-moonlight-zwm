//
//  LayoutOnScreenControlsViewController.m -> LayoutOnScreenControlsViewController.swift
//  Moonlight
//
//  Created by Long Le on 9/27/22.
//  Copyright © 2022 Moonlight Game Streaming Project. All rights reserved.
//
//  Modified by True砖家 since 2024.6.24
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-14:
//  respect global automatic interactive guides toggle while preserving manual guide restart. Licensed under GPL-3.0 (see LICENSE.txt).
//

import UIKit

struct LayoutSaveConfirmationState: Equatable {
    let targetProfileName: String
    let originalEmbedWithDefaultLayout: Bool
    var pendingEmbedWithDefaultLayout: Bool
    let saveSucceeded: Bool
    let generation: UInt64

    mutating func toggleEmbedding() {
        guard saveSucceeded else { return }
        pendingEmbedWithDefaultLayout.toggle()
    }

    func shouldPersistEmbedding(currentSelectedProfileName: String?, currentPersistedEmbedding: Bool) -> Bool {
        guard saveSucceeded,
              let currentSelectedProfileName,
              currentSelectedProfileName == targetProfileName,
              currentSelectedProfileName != "Default" else {
            return false
        }
        return currentPersistedEmbedding != pendingEmbedWithDefaultLayout
    }
}

struct LayoutEditorToolbarLayout: Equatable {
    let spacing: CGFloat
    let contentWidth: CGFloat
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let isScrollable: Bool

    static let defaultButtonWidth: CGFloat = 46
    static let defaultButtonHeight: CGFloat = 44
    static let defaultExitButtonWidth: CGFloat = 44
    static let minSpacing: CGFloat = 10
    static let maxSpacing: CGFloat = 56
    static let scrollableLeadingInset: CGFloat = 4
    static let scrollableTrailingInset: CGFloat = 12

    static func compute(
        availableWidth: CGFloat,
        visibleButtonCount: Int,
        buttonWidth: CGFloat = defaultButtonWidth,
        minSpacing: CGFloat = minSpacing,
        maxSpacing: CGFloat = maxSpacing
    ) -> LayoutEditorToolbarLayout {
        guard visibleButtonCount > 0 else {
            return LayoutEditorToolbarLayout(
                spacing: minSpacing,
                contentWidth: 0,
                leadingInset: 0,
                trailingInset: 0,
                isScrollable: false
            )
        }

        let gaps = CGFloat(max(0, visibleButtonCount - 1))
        let buttonsTotalWidth = CGFloat(visibleButtonCount) * buttonWidth
        let minContentWidth = buttonsTotalWidth + gaps * minSpacing

        if availableWidth <= 0 || availableWidth < minContentWidth {
            return LayoutEditorToolbarLayout(
                spacing: minSpacing,
                contentWidth: minContentWidth + scrollableLeadingInset + scrollableTrailingInset,
                leadingInset: scrollableLeadingInset,
                trailingInset: scrollableTrailingInset,
                isScrollable: true
            )
        }

        let spacing: CGFloat
        if gaps > 0 {
            let idealSpacing = floor((availableWidth - buttonsTotalWidth) / gaps)
            spacing = min(maxSpacing, max(minSpacing, idealSpacing))
        } else {
            spacing = minSpacing
        }
        let fittedWidth = buttonsTotalWidth + gaps * spacing
        let sideInset = max(0, floor((availableWidth - fittedWidth) / 2))
        return LayoutEditorToolbarLayout(
            spacing: spacing,
            contentWidth: fittedWidth + sideInset * 2,
            leadingInset: sideInset,
            trailingInset: sideInset,
            isScrollable: false
        )
    }
}

private final class ToolbarButtonScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UIControl {
            return true
        }
        return super.touchesShouldCancel(in: view)
    }
}

@objc enum LayoutEditorPresentationMode: Int {
    case editor = 0
    case quickProfileSwitch = 1
    case pickProfile = 2
    case mainFrameProfileSelector = 3

    var allowsEditingChrome: Bool {
        self == .editor
    }

    var allowsGridOverlay: Bool {
        self == .editor
    }

    var allowsFloatingJoystickDivider: Bool {
        self == .editor
    }

    var allowsEditingGesturesAndSnapping: Bool {
        self == .editor
    }

    var isQuickSwitchFlow: Bool {
        self != .editor
    }
}

@objcMembers
final class LayoutOnScreenControlsViewController: UIViewController, OnScreenWidgetView.OnScreenWidgetLayoutUpdateDelegate, UITextFieldDelegate {
    private enum AlphaSliderMode: Int {
        case widgetAlpha
        case labelAlpha
        case borderAlpha
        case highlightAlpha
    }

    private enum BorderWidthSliderMode: Int {
        case widgetBorderWidth
        case highlightSize
    }

    private enum DecelerationRateSliderMode: Int {
        case decelerationRateX
        case decelerationRateY
    }

    private var editorWidgetLayoutBounds: CGRect? {
        didSet {
            refreshGridOverlay()
        }
    }
    private var editorWidgetLayoutOrientation: OSCLayoutOrientation?
    private var editorWidgetProfileName: String?
    private var layoutDirectionChangeGeneration = 0
    private weak var layoutDirectionAlert: UIAlertController?

    let gridOverlayView = GridOverlayView(frame: .zero)
    let floatingJoystickDividerView = FloatingJoystickEditorDividerView(frame: .zero)
    private let selectionController = WidgetSelectionController()
    let selectionOverlayView = EditorSelectionOverlayView(frame: .zero)
    let quickActionBar = WidgetQuickActionBar()
    let groupActionBar = LayoutGroupActionBar()
    private let layoutUndoManager = LayoutUndoManager(maxHistoryCount: 50)
    private var detailPanelExplicitlyOpen = false
    private var editorPinchRecognizer: UIPinchGestureRecognizer?
    private var editorLongPressRecognizer: UILongPressGestureRecognizer?
    private var blankTapStartLocation: CGPoint?
    private var blankTapMoved = false
    private var slidersUndoWired = false

    private struct ArrangementTargetBaseline {
        let target: EditorSelectionTarget
        let initialGeometry: LayoutItemGeometry
        let widgetWidthFactor: CGFloat
        let widgetHeightFactor: CGFloat
        let widgetComponentFactor: CGFloat
        let legacySizeFactor: CGFloat
    }

    private struct ActiveArrangementSession {
        let panel: LayoutArrangementPanel
        let baselines: [ArrangementTargetBaseline]
        let preSnapshot: LayoutEditorSnapshot
    }

    private struct ActiveGroupDragSession {
        let anchorTarget: EditorSelectionTarget
        let initialAnchorCenter: CGPoint
        let initialTouchLocation: CGPoint
        let memberInitialCenters: [(target: EditorSelectionTarget, center: CGPoint)]
        let initialGroupBounds: CGRect
        var didMove: Bool
    }

    private struct MultiPinchMemberBaseline {
        let target: EditorSelectionTarget
        let initialCenter: CGPoint
        let initialSize: CGSize
        let initialAspectRatio: CGFloat
        let initialComponentFactor: CGFloat
        let initialLegacySizeFactor: CGFloat
        let minScale: CGFloat
        let maxScale: CGFloat
    }

    private struct ActiveMultiPinchSession {
        let centroid: CGPoint
        let members: [MultiPinchMemberBaseline]
        let minScale: CGFloat
        let maxScale: CGFloat
    }

    private var activeArrangementSession: ActiveArrangementSession?
    private var activeGroupDragSession: ActiveGroupDragSession?
    private var activeMultiPinchSession: ActiveMultiPinchSession?
    private var marqueeStartPoint: CGPoint?
    private var marqueeCurrentRect: CGRect?
    private var marqueeBaseSelection: [EditorSelectionTarget] = []

    // Phase 3: Long-press lock & continuous auto-tap detail panel controls
    private var activationConfigStack: UIStackView?
    private let longPressLockSwitch = UISwitch()
    private let continuousAutoTapSwitch = UISwitch()
    private let holdTargetToTriggerSwitch = UISwitch()
    private let longPressDurationLabel = UILabel()
    private let longPressDurationSlider = UISlider()
    private let continuousIntervalLabel = UILabel()
    private let continuousIntervalSlider = UISlider()
    private let continuousHoldLabel = UILabel()
    private let continuousHoldSlider = UISlider()
    private let continuousRepeatsField = UITextField()

    private struct PinchResizeSession {
        let initialSize: CGSize
        let initialCenter: CGPoint
        let initialAspectRatio: CGFloat
        let initialComponentFactor: CGFloat
        let initialLegacySizeFactor: CGFloat
        let minSize: CGSize
        let maxSize: CGSize
    }
    private var activePinchSession: PinchResizeSession?

    let toolbarScrollContainerView: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = .clear
        container.clipsToBounds = true
        return container
    }()

    let toolbarScrollView: UIScrollView = {
        let scrollView = ToolbarButtonScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        return scrollView
    }()

    private let toolbarExitDividerView: UIView = {
        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 13.0, *) {
            divider.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        } else {
            divider.backgroundColor = UIColor.black.withAlphaComponent(0.15)
        }
        divider.isUserInteractionEnabled = false
        return divider
    }()

    private let toolbarScrollMaskLayer: CAGradientLayer = {
        let layer = CAGradientLayer()
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        return layer
    }()

    private var adaptiveToolbarConfigured = false
    private var toolbarStackLeadingConstraint: NSLayoutConstraint?
    private var toolbarStackTrailingConstraint: NSLayoutConstraint?
    private var lastAppliedToolbarLayout: LayoutEditorToolbarLayout?

    lazy var gridSettingsButton: UIButton = {
        let btn = UIButton(type: .system)
        if #available(iOS 13.0, *) {
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            btn.setImage(UIImage(systemName: "square.grid.3x3", withConfiguration: symbolConfig), for: .normal)
        } else {
            btn.setTitle(LocalizationHelper.localizedString(forKey: "Grid"), for: .normal)
        }
        btn.tintColor = .systemTeal
        btn.accessibilityLabel = LocalizationHelper.localizedString(forKey: "Grid & Snapping")
        btn.addTarget(self, action: #selector(gridSettingsTapped(_:)), for: .touchUpInside)
        return btn
    }()

    lazy var floatingJoystickButton: UIButton = {
        let btn = UIButton(type: .system)
        if #available(iOS 13.0, *) {
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            btn.setImage(UIImage(systemName: "gamecontroller", withConfiguration: symbolConfig), for: .normal)
        } else {
            btn.setTitle(LocalizationHelper.localizedString(forKey: "Stick"), for: .normal)
        }
        btn.tintColor = .systemTeal
        btn.accessibilityLabel = LocalizationHelper.localizedString(forKey: "Floating Joystick Mode")
        btn.addTarget(self, action: #selector(floatingJoystickSettingsTapped(_:)), for: .touchUpInside)
        return btn
    }()

    lazy var gestureMappingButton: UIButton = {
        let btn = UIButton(type: .system)
        if #available(iOS 13.0, *) {
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
            btn.setImage(UIImage(systemName: "hand.draw", withConfiguration: symbolConfig), for: .normal)
        } else {
            btn.setTitle(LocalizationHelper.localizedString(forKey: "Gestures"), for: .normal)
        }
        btn.tintColor = .systemTeal
        btn.accessibilityLabel = LocalizationHelper.localizedString(forKey: "Gesture Mapping")
        btn.addTarget(self, action: #selector(gestureMappingSettingsTapped(_:)), for: .touchUpInside)
        return btn
    }()

    var layoutOSC: LayoutOnScreenControls!
    var onScreenWidgetViews = NSMutableSet()
    var OSCSegmentSelected: Int = 0
    private var isSyncingPresentationMode = false
    @objc var preferredCanvasBackgroundColor: UIColor?
    @objc var presentationMode: LayoutEditorPresentationMode = .editor {
        didSet {
            guard !isSyncingPresentationMode else { return }
            isSyncingPresentationMode = true
            quickSwitchEnabled = presentationMode.isQuickSwitchFlow
            isSyncingPresentationMode = false
            applyPresentationModeIfLoaded()
        }
    }
    dynamic var quickSwitchEnabled = false {
        didSet {
            guard !isSyncingPresentationMode else { return }
            isSyncingPresentationMode = true
            if quickSwitchEnabled {
                if presentationMode == .editor {
                    presentationMode = (profileSelectorLoadingMode == .pickProfile)
                        ? .pickProfile
                        : (profileSelectorLoadingMode == .selectProfileFromMainFrame ? .mainFrameProfileSelector : .quickProfileSwitch)
                }
            } else if presentationMode != .editor {
                presentationMode = .editor
            }
            isSyncingPresentationMode = false
            applyPresentationModeIfLoaded()
        }
    }

    @objc(configureForPresentationMode:loadingMode:)
    func configure(for mode: LayoutEditorPresentationMode, loadingMode: ProfileSelectorLoadingMode) {
        isSyncingPresentationMode = true
        presentationMode = mode
        profileSelectorLoadingMode = loadingMode
        quickSwitchEnabled = mode.isQuickSwitchFlow
        isSyncingPresentationMode = false
        if mode.isQuickSwitchFlow {
            modalPresentationStyle = .overCurrentContext
        }
        AppLogger.shared.debug(
            .layoutEditor,
            event: "layout.editor.mode_configured",
            "Configured LayoutOnScreenControlsViewController presentation mode",
            fields: [
                "mode": .int(Int64(mode.rawValue)),
                "loading_mode": .int(Int64(loadingMode.rawValue)),
                "allows_editing_chrome": .bool(mode.allowsEditingChrome),
                "view_loaded": .bool(isViewLoaded),
            ]
        )
        applyPresentationModeIfLoaded()
    }

    private func applyPresentationModeIfLoaded() {
        guard isViewLoaded else { return }
        let editing = presentationMode.allowsEditingChrome
        toolbarRootView?.isHidden = !editing
        toolbarStackView?.isHidden = !editing
        if !editing {
            resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
            widgetPanelStack?.isHidden = true
            quickActionBar.hide(animated: false)
            groupActionBar.isHidden = true
            selectionOverlayView.isHidden = true
            selectionController.clearSelection(exitMultiSelect: true)
            layoutOSC?.hideGuidelines()
        } else {
            selectionOverlayView.isHidden = false
            refreshGroupActionBar()
        }
        editorPinchRecognizer?.isEnabled = presentationMode.allowsEditingGesturesAndSnapping
        editorLongPressRecognizer?.isEnabled = presentationMode.allowsEditingGesturesAndSnapping
        refreshGridOverlay()
        refreshFloatingJoystickDivider()
        refreshSelectionOverlay()
        repositionGroupActionBar()
        if let panel = activeArrangementSession?.panel {
            panel.frame = view.bounds
        }
    }

    @IBOutlet weak var trashCanButton: UIButton!
    @IBOutlet weak var undoButton: UIButton!

    @IBOutlet weak var toolbarRootView: ToolBarContainerView!
    @IBOutlet weak var chevronView: UIView!
    @IBOutlet weak var chevronImageView: UIImageView!
    @IBOutlet weak var toolbarStackView: UIStackView!

    @IBOutlet weak var currentProfileLabel: UILabel!
    @IBOutlet weak var widgetSizeLabel: UILabel!
    @IBOutlet weak var widgetSizeSlider: UISlider!
    @IBOutlet weak var widgetSizeStack: UIStackView!
    @IBOutlet weak var widgetHeightLabel: UILabel!
    @IBOutlet weak var widgetHeightSlider: UISlider!
    @IBOutlet weak var widgetHeightStack: UIStackView!
    @IBOutlet weak var widgetBorderWidthLabel: UILabel!
    @IBOutlet weak var widgetBorderWidthSlider: UISlider!
    @IBOutlet weak var widgetAlphaLabel: UILabel!
    @IBOutlet weak var widgetAlphaSlider: UISlider!
    @IBOutlet weak var borderWidthAlphaStack: UIStackView!
    @IBOutlet weak var saveButton: UIButton!
    @IBOutlet weak var exitButton: UIButton!
    @IBOutlet weak var loadButton: UIButton!
    @IBOutlet weak var helpButton: UIButton!
    @IBOutlet weak var addButton: UIButton!
    @IBOutlet weak var editButton: UIButton!

    @IBOutlet weak var stickIndicatorOffsetLabel: UILabel!
    @IBOutlet weak var stickIndicatorOffsetSlider: UISlider!
    @IBOutlet weak var stickIndicatorOffsetStack: UIStackView!
    
    @IBOutlet weak var anchorModeStack: UIStackView!
    @IBOutlet weak var anchorModeSelector: UISegmentedControl!

    @IBOutlet weak var sensitivityXLabel: UILabel!
    @IBOutlet weak var sensitivityXSlider: UISlider!
    @IBOutlet weak var sensitivityXStack: UIStackView!
    @IBOutlet weak var sensitivityYLabel: UILabel!
    @IBOutlet weak var sensitivityYSlider: UISlider!
    @IBOutlet weak var sensitivityYStack: UIStackView!

    @IBOutlet weak var yawFactorLabel: UILabel!
    @IBOutlet weak var yawFactorSlider: UISlider!
    @IBOutlet weak var yawFactorStack: UIStackView!
    @IBOutlet weak var pitchFactorLabel: UILabel!
    @IBOutlet weak var pitchFactorSlider: UISlider!
    @IBOutlet weak var pitchFactorStack: UIStackView!
    @IBOutlet weak var rollFactorLabel: UILabel!
    @IBOutlet weak var rollFactorSlider: UISlider!
    @IBOutlet weak var rollFactorStack: UIStackView!

    @IBOutlet weak var decelerationRateStack: UIStackView!
    @IBOutlet weak var decelerationRateLabel: UILabel!
    @IBOutlet weak var decelerationRateSlider: UISlider!

    @IBOutlet weak var vibrationStyleSelector: UISegmentedControl!
    @IBOutlet weak var vibrationStyleStack: UIStackView!
    @IBOutlet weak var tipContentLabel: UILabel!
    @IBOutlet weak var tipTitleLabel: UILabel!
    @IBOutlet weak var mouseDownButtonStack: UIStackView!
    @IBOutlet weak var mouseButtonDownSelector: UISegmentedControl!
    @IBOutlet weak var buttonModeStack: UIStackView!
    @IBOutlet weak var buttonModeSelector: UISegmentedControl!
    
    @IBOutlet weak var autoTapStack: UIStackView!
    @IBOutlet weak var autoTapLabel: UILabel!
    @IBOutlet weak var autoTapField: UITextField!
    @IBOutlet weak var autoTapRepeatsField: UITextField!
    
    @IBOutlet weak var slideThresholdStack: UIStackView!
    @IBOutlet weak var slideThresholdLabel: UILabel!
    @IBOutlet weak var slideThresholdSlider: UISlider!
    @IBOutlet weak var minStickOffsetStack: UIStackView!
    @IBOutlet weak var minStickOffsetLabel: UILabel!
    @IBOutlet weak var minStickOffsetSlider: UISlider!
    @IBOutlet weak var componentSizeStack: UIStackView!
    @IBOutlet weak var componentSizeLabel: UILabel!
    @IBOutlet weak var componentSizeSlider: UISlider!
    @IBOutlet weak var walkModeThresholdStack: UIStackView!
    @IBOutlet weak var walkModeThresholdLabel: UILabel!
    @IBOutlet weak var walkModeThresholdSlider: UISlider!
    @IBOutlet weak var collectedWidgetsStack: UIStackView!
    @IBOutlet weak var collectedWidgetsSelector: UISegmentedControl!
    @IBOutlet weak var revealModeSelector: UISegmentedControl!
    @IBOutlet weak var bulkMoveStack: UIStackView!
    @IBOutlet weak var bulkMoveSelector: UISegmentedControl!
    @IBOutlet weak var importFromOtherButton: UIButton!
    @IBOutlet weak var clearFolderButton: UIButton!
    @IBOutlet weak var bulkEditButton: UIButton!
    @IBOutlet weak var placeHolderLabel1: UILabel!
    
    
    @IBOutlet weak var bulkEditStack: UIStackView!
    private var bulkEditStacks: [UIStackView]? = []
    private var preBulkEditStacks: [UIStackView] = []

    @IBOutlet weak var bulkWidthStack: UIStackView!
    @IBOutlet weak var bulkWidthLabel: UILabel!
    @IBOutlet weak var bulkWidthSlider: UISlider!
    
    @IBOutlet weak var bulkHeightStack: UIStackView!
    @IBOutlet weak var bulkHeightLabel: UILabel!
    @IBOutlet weak var bulkHeightSlider: UISlider!
    
    @IBOutlet weak var bulkAlphaStack: UIStackView!
    @IBOutlet weak var bulkAlphaLabel: UILabel!
    @IBOutlet weak var bulkAlphaSlider: UISlider!
    
    @IBOutlet weak var bulkBorderWidthStack: UIStackView!
    @IBOutlet weak var bulkBorderWidthSlider: UISlider!
    @IBOutlet weak var bulkBorderWidthLabel: UILabel!
    
    @IBOutlet weak var bulkLabelAlphaStack: UIStackView!
    @IBOutlet weak var bulkLabelAlphaLabel: UILabel!
    @IBOutlet weak var bulkLabelAlphaSlider: UISlider!
    
    @IBOutlet weak var bulkBorderAlphaStack: UIStackView!
    @IBOutlet weak var bulkBorderAlphaLabel: UILabel!
    @IBOutlet weak var bulkBorderAlphaSlider: UISlider!
    
    @IBOutlet weak var bulkHighlightAlphaStack: UIStackView!
    @IBOutlet weak var bulkHighlightAlphaLabel: UILabel!
    @IBOutlet weak var bulkHighlightAlphaSlider: UISlider!
    
    @IBOutlet weak var bulkHighlightSizeStack: UIStackView!
    @IBOutlet weak var bulkHighlightSizeLabel: UILabel!
    @IBOutlet weak var bulkHighlightSizeSlider: UISlider!
    
    @IBOutlet weak var autoDockTimerStack: UIStackView!
    @IBOutlet weak var autoDockTimerLabel: UILabel!
    @IBOutlet weak var autoDockTimerSlider: UISlider!
    
    @IBOutlet weak var dockedAlphaStack: UIStackView!
    @IBOutlet weak var dockedAlphaLabel: UILabel!
    @IBOutlet weak var dockedAlphaSlider: UISlider!
    
    @IBOutlet weak var sprintKeyStack: UIStackView!
    @IBOutlet weak var sprintKeySelector: UISegmentedControl!
    @IBOutlet weak var sprintKeyThresholdLabel: UILabel!
    @IBOutlet weak var sprintKeyThresholdSlider: UISlider!
    
    @IBOutlet weak var walkKeyStack: UIStackView!
    @IBOutlet weak var walkKeySelector: UISegmentedControl!
    @IBOutlet weak var walkKeyThresholdLabel: UILabel!
    @IBOutlet weak var walkKeyThresholdSlider: UISlider!
    
    @IBOutlet weak var animatedStack: UIStackView!
    @IBOutlet weak var animatedSelector: UISegmentedControl!
    
    @IBOutlet weak var widgetPanelStack: UIStackView!

    @IBOutlet private weak var toolbarTopConstraintiPhone: NSLayoutConstraint!
    @IBOutlet private weak var toolbarTopConstraintiPad: NSLayoutConstraint!

    var profileSelectorViewController: ProfileSelectorViewController?

    // MARK: - Widget panel label appearance

    private let widgetAlphaOutline = CAShapeLayer()
    private let widgetAlphaOutlineLeftPadding: CGFloat = 3
    private var widgetAlphaOutlineBounds: CGRect {
        guard let label = widgetAlphaLabel else { return .zero }
        return CGRect(x: label.bounds.minX - widgetAlphaOutlineLeftPadding, y: label.bounds.minY,
                      width: label.bounds.width + widgetAlphaOutlineLeftPadding, height: label.bounds.height)
    }

    private func updateWidgetAlphaOutline() {
        guard let label = widgetAlphaLabel else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        widgetAlphaOutline.frame = label.bounds
        widgetAlphaOutline.path = UIBezierPath(roundedRect: widgetAlphaOutlineBounds, cornerRadius: 6).cgPath
        CATransaction.commit()
    }

    // MARK: - BEGIN Layout editor onboarding support

    // MARK: - Layout editor onboarding: state and UI references

    private var layoutEditorOnboarding: LayoutEditorOnboarding?
    private var layoutEditorOnboardingActive = false
    private var widgetPanelBackgroundColor: UIColor {
        UIColor.black.withAlphaComponent(layoutEditorOnboardingActive ? 0.77 : 0.5)
    }
    private weak var onboardingSaveAlert: UIAlertController?
    private var saveConfirmationGeneration: UInt64 = 0
    private weak var onboardingWidgetPicker: WidgetPickerViewController?
    private weak var onboardingCreatedWidget: OnScreenWidgetView?
    // MARK: - Layout editor onboarding: size limits and gesture probes

    private struct OnboardingResizeLimits {
        let minimum: Float
        let maximum: Float
        let initialSize: Float
    }
    private var onboardingResizeLimits: OnboardingResizeLimits?
    private var onboardingResizeChanged = false

    private var resizingCreatedWidgetForOnboarding: Bool {
        layoutEditorOnboarding?.layoutEditorOnboardingResizeLessonActive == true
            && selectedWidget === onboardingCreatedWidget && onboardingResizeLimits != nil
    }

    private func restoreOnboardingResizeLimits() {
        guard let limits = onboardingResizeLimits else { return }
        onboardingResizeLimits = nil
        onboardingResizeChanged = false
        let value = widgetSizeSlider.value
        widgetSizeSlider.minimumValue = limits.minimum
        widgetSizeSlider.maximumValue = limits.maximum
        widgetSizeSlider.value = value
    }

    @objc private func onboardingSizeTouchReset(_ sender: UISlider) {
        onboardingResizeChanged = false
    }

    // MARK: - Layout onboarding: native drag validation and rollback

    private struct OnboardingDragSnapshot {
        let center: CGPoint
        let storedCenter: CGPoint
        let history: [CGPoint]
        let parentSequence: Int16
        let hidden: Bool
    }
    private struct OnboardingDragSession {
        let touch: UITouch
        let stage: LayoutEditorOnboardingDragStage
        let snapshot: OnboardingDragSnapshot
    }
    private var onboardingDragSession: OnboardingDragSession?
    private var onboardingPlacementOrigin = CGPoint.zero
    private var onboardingStorageOrigin = CGPoint.zero

    private var onboardingStorageFolder: OnScreenWidgetView? {
        // The complete layout is imported into =virtualGamepad itself in lesson 3.
        // It does not create an additional child folder named =vGamepad.
        onboardingImportFolderWidget
    }

    private var onboardingPlacementRect: CGRect? {
        guard let widget = onboardingCreatedWidget else { return nil }
        let liveWidgets = onScreenWidgetViews.allObjects.compactMap { $0 as? OnScreenWidgetView }.filter {
            $0 !== widget && OnScreenWidgetView.mapping[$0.sequence] === $0 && $0.isDescendant(of: view)
        }
        let center: CGPoint
        if PublicUtils.isIPhone && !PublicUtils.isFoldableRAMCached {
            func button(_ command: String) -> OnScreenWidgetView? {
                let exact = liveWidgets.filter { $0.cmdString == command }
                return exact.first(where: { $0.parentSequence == onboardingStorageFolder?.sequence }) ?? exact.first
            }
            guard let root = onboardingFolderWidget, let rt = button("RT"), let rb = button("RB") else { return nil }
            center = CGPoint(x: root.storedCenter.x, y: (rt.storedCenter.y + rb.storedCenter.y) / 2)
        } else {
            let matches = liveWidgets.filter { $0.widgetLabel.lowercased() == "rspad" || $0.touchPadString == "RSPAD" }
            guard let reference = matches.first(where: { $0.parentSequence == onboardingStorageFolder?.sequence }) ?? matches.first else { return nil }
            center = CGPoint(x: view.bounds.midX, y: reference.storedCenter.y)
        }
        return onboardingWidgetRect(center: center, size: widget.frame.size)
    }

    private func onboardingWidgetRect(center: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private func beginOnboardingWidgetDrag(_ touches: Set<UITouch>) {
        guard onboardingDragSession == nil, let stage = layoutEditorOnboarding?.layoutEditorOnboardingDragStage,
              let widget = onboardingCreatedWidget,
              let touch = touches.first(where: { $0.view === widget || $0.view?.isDescendant(of: widget) == true }) else { return }
        let snapshot = OnboardingDragSnapshot(center: widget.center, storedCenter: widget.storedCenter,
                                             history: widget.layoutChanges, parentSequence: widget.parentSequence, hidden: widget.isHidden)
        onboardingDragSession = OnboardingDragSession(touch: touch, stage: stage == .store ? .store : .place, snapshot: snapshot)
        if stage == .hold { layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.dragBegan) }
    }

    private func endOnboardingWidgetDrag(_ touches: Set<UITouch>) {
        guard let session = onboardingDragSession, touches.contains(session.touch), let widget = onboardingCreatedWidget else { return }
        let cancelled = session.touch.phase == .cancelled
        let moved = widget.firstTouchMoved && hypot(widget.center.x - session.snapshot.center.x, widget.center.y - session.snapshot.center.y) > 2
        // The widget forwards its release before native folder collection and
        // snapping. Validate on the next main-loop turn, after both have finished.
        DispatchQueue.main.async { [weak self, weak widget] in
            guard let self, let widget, self.onboardingDragSession?.touch === session.touch else { return }
            self.onboardingDragSession = nil
            let success: Bool
            if session.stage == .place {
                success = !cancelled && moved && self.onboardingPlacementRect?.contains(widget.center) == true
                    && widget.parentSequence == session.snapshot.parentSequence
                if success { self.onboardingStorageOrigin = widget.center }
            } else {
                success = !cancelled && moved && self.onboardingStorageFolder.map {
                    widget.parentSequence == $0.sequence && $0.sequenceSet.contains(widget.sequence)
                } == true
            }
            if !success { self.restoreOnboardingDrag(widget, snapshot: session.snapshot) }
            self.layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(session.stage == .place
                ? (success ? .widgetPlaced : .placementFailed) : (success ? .widgetStored : .storageFailed))
        }
    }

    private func restoreOnboardingDrag(_ widget: OnScreenWidgetView, snapshot: OnboardingDragSnapshot) {
        UIView.performWithoutAnimation {
            widget.layer.removeAllAnimations()
            OnScreenWidgetView.mapping[widget.parentSequence]?.sequenceSet.remove(widget.sequence)
            widget.parentSequence = snapshot.parentSequence
            OnScreenWidgetView.mapping[snapshot.parentSequence]?.sequenceSet.insert(widget.sequence)
            widget.isHidden = snapshot.hidden
            widget.storedCenter = snapshot.storedCenter
            widget.layoutChanges = snapshot.history
            widget.center = snapshot.center
            if let parent = widget.superview {
                for constraint in parent.constraints where constraint.firstItem as? UIView === widget && constraint.secondItem as? UIView === parent {
                    switch (constraint.firstAttribute, constraint.secondAttribute) {
                    case (.leading, .leading), (.left, .left): constraint.constant = widget.frame.minX
                    case (.top, .top): constraint.constant = widget.frame.minY
                    default: break
                    }
                }
                parent.layoutIfNeeded()
            }
            widget.center = snapshot.center
            widget.isOverlappingWithTrashcan = false
            layoutOSC.updateGuidelinesFor(onScreenWidget: widget)
            refreshPanelForSelectedWidget(widget)
        }
    }

    // MARK: - Layout editor onboarding: folder state and target lookup

    private var preparingOnboardingFolderLesson = false
    private var onboardingBulkAlphaChanged = false

    private var onboardingFolderWidget: OnScreenWidgetView? {
        onScreenWidgetViews.allObjects.compactMap { $0 as? OnScreenWidgetView }.first {
            $0.widgetLabel == "=widgets" && $0.isFolder && $0.parentSequence == -1
                && OnScreenWidgetView.mapping[$0.sequence] === $0 && $0.isDescendant(of: view)
        }
    }

    // MARK: - END Layout editor onboarding support

    // MARK: - Editor profile manager

    // Shared profile storage used by normal editing and the onboarding adapter.
    private var profilesManager: OSCProfilesManager!
    // MARK: - BEGIN Layout editor onboarding imported-folder target

    private var onboardingImportFolderWidget: OnScreenWidgetView? {
        guard let root = onboardingFolderWidget else { return nil }
        return onScreenWidgetViews.allObjects.compactMap { $0 as? OnScreenWidgetView }.first {
            $0.widgetLabel == "=virtualGamepad" && $0.isFolder && $0.parentSequence == root.sequence
                && OnScreenWidgetView.mapping[$0.sequence] === $0 && $0.isDescendant(of: view)
        }
    }

    // MARK: - END Layout editor onboarding imported-folder target

    // MARK: - Editor selection and widget panel state

    private var bulkEditEnabled: Bool = false
    private var selectedWidget: OnScreenWidgetView?
    private var alphaSliderMode: AlphaSliderMode = .widgetAlpha
    private var borderWidthSliderMode: BorderWidthSliderMode = .widgetBorderWidth
    private var decelerationRateSliderMode: DecelerationRateSliderMode = .decelerationRateX
    private var selectedControllerLayer: CALayer?
    private var controllerLoadedBounds: CGRect = .zero
    private var widgetViewSelected = false
    private var controllerLayerSelected = false
    private var viewWillBeResized = false
    private var originalTrackPointEnabled = false
    private var isToolbarHidden = false
    private var trashCanStoryBoardColor: UIColor?
    private var widgetPanelMovedByTouch = false
    private var widgetPanelStoredCenter: CGPoint = .zero
    private var latestTouchLocation: CGPoint = .zero
    private var vibrationGenerator = UIImpactFeedbackGenerator(style: .medium)
    private var widgetSizeTransition: WidgetSizeTransition = .keepWidgetSize
    private var hasSavedSinceLastWidgetReload = false

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        let dataMan = DataManager()
        let currentSettings = dataMan.retrieveSettings()
        if currentSettings?.unlockDisplayOrientation == true {
            return .all
        } else {
            return PublicUtils.isIPhone ? .landscape : getCurrentOrientation()
        }
    }

    private func getCurrentOrientation() -> UIInterfaceOrientationMask {
        let bounds = PublicUtils.screen(for: viewIfLoaded).bounds
        return bounds.width > bounds.height ? .landscape : [.portrait, .portraitUpsideDown]
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        if let preferredCanvasBackgroundColor {
            view.backgroundColor = preferredCanvasBackgroundColor
        }
        profilesManager = OSCProfilesManager.sharedManager(view.bounds)
        onScreenWidgetViews = NSMutableSet()
        OSCProfilesManager.setOnScreenWidgetViewsSet(onScreenWidgetViews)
        viewWillBeResized = false

        // Keep all editing overlays hidden by default until presentation mode explicitly enables them.
        gridOverlayView.isHidden = true
        floatingJoystickDividerView.isHidden = true
        floatingJoystickDividerView.isUserInteractionEnabled = false
        selectionOverlayView.isHidden = !presentationMode.allowsEditingChrome
        quickActionBar.hide(animated: false)
        groupActionBar.isHidden = true

        let maskPath = UIBezierPath(
            roundedRect: chevronView.bounds,
            byRoundingCorners: [.bottomLeft, .bottomRight],
            cornerRadii: CGSize(width: 10, height: 10)
        )
        let maskLayer = CAShapeLayer()
        maskLayer.frame = view.bounds
        maskLayer.path = maskPath.cgPath
        chevronView.layer.mask = maskLayer

        let swipeUp = UISwipeGestureRecognizer(target: self, action: #selector(moveToolbar(_:)))
        swipeUp.direction = .up
        toolbarRootView.addGestureRecognizer(swipeUp)

        let tap = UITapGestureRecognizer(target: self, action: #selector(moveToolbar(_:)))
        chevronView.addGestureRecognizer(tap)

        layoutOSC = LayoutOnScreenControls(view: view, controllerSup: nil, streamConfig: nil, oscLevel: Int32(OSCSegmentSelected))
        layoutOSC._level = .custom
        layoutOSC.layoutToolVC = self
        view.isMultipleTouchEnabled = true
        addInnerAnalogSticksToOuterAnalogLayers()

        setupGridOverlayAndToolbarButton()
        setupPhase2EditorInteractions()

        undoButton.alpha = 0.3
        trashCanStoryBoardColor = trashCanButton.tintColor
        trashCanButton.isHidden = true
        setupAdaptiveToolbarLayout()
        toolbarRootView.layer.shadowColor = UIColor.black.cgColor
        toolbarRootView.layer.shadowOffset = .zero
        toolbarRootView.layer.shadowOpacity = 0.5
        toolbarRootView.layer.shadowRadius = 7
        vibrationGenerator = UIImpactFeedbackGenerator(style: .medium)
        widgetSizeTransition = .keepWidgetSize
        applyPresentationModeIfLoaded()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.presentationMode.allowsEditingChrome else { return }
            UIView.animate(
                withDuration: 0.2,
                delay: 0.25,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0.5,
                options: .curveEaseInOut
            ) {
                self.toolbarRootView.frame = CGRect(
                    x: self.toolbarRootView.frame.origin.x,
                    y: self.toolbarRootView.frame.origin.y,
                    width: self.toolbarRootView.frame.width,
                    height: self.toolbarRootView.frame.height
                )
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        NotificationCenter.default.addObserver(self, selector: #selector(legacyOscLayerTapped(_:)), name: Notification.Name("LegacyOscCALayerSelectedNotification"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleProfileSelectorDismiss), name: Notification.Name("ProfileSelectorCloseNotification"), object: nil)
        // NotificationCenter.default.addObserver(self, selector: #selector(dummytest), name: Notification.Name("GameProfileSelectedNotification"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(widgetViewTapped(_:)), name: Notification.Name("OnScreenWidgetViewSelected"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(OSCLayoutChanged), name: Notification.Name("OSCLayoutChanged"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleReturnToForeground), name: UIApplication.didBecomeActiveNotification, object: nil)
        // NotificationCenter.default.addObserver(self, selector: #selector(handleEnterBackground), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(deviceOrientationDidChange), name: UIDevice.orientationDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshGridOverlay), name: GridSnapPreferences.didChangeNotification, object: nil)
        OnScreenWidgetView.editMode = true
        handleMissingToolBarIcon(toolbarRootView)
        widgetPanelStack.isHidden = true
        applyPresentationModeIfLoaded()
        updateAdaptiveToolbarLayout()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateAdaptiveToolbarLayout()
        refreshGridOverlay()
        refreshFloatingJoystickDivider()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateAdaptiveToolbarLayout()
        updateWidgetAlphaOutline()
        refreshGridOverlay()
        refreshFloatingJoystickDivider()
        refreshSelectionOverlay()
        repositionGroupActionBar()
        if let panel = activeArrangementSession?.panel {
            panel.frame = view.bounds
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if layoutEditorOnboarding?.layoutEditorOnboardingTerminationLessonActive == true {
            OnScreenWidgetView.editMode = true
            return
        }
        if (layoutEditorOnboarding?.layoutEditorOnboardingEditingLessonActive == true
            || layoutEditorOnboarding?.layoutEditorOnboardingDragLessonActive == true), onboardingCreatedWidget != nil {
            // Returning from the picker must preserve this unsaved, newly created
            // widget rather than rebuilding the profile before lesson 5 can select it.
            OnScreenWidgetView.editMode = true
            if let selectedWidget, selectedWidget === onboardingCreatedWidget {
                widgetPanelStack.isHidden = false
                refreshPanelForSelectedWidget(selectedWidget)
            }
            return
        }
        bulkEditStacks = [bulkWidthStack, bulkHeightStack, bulkAlphaStack, bulkBorderAlphaStack, bulkLabelAlphaStack, bulkBorderWidthStack, bulkHighlightAlphaStack, bulkHighlightSizeStack]
        bulkEditEnabled = false
        OnScreenWidgetView.editMode = true
        selectedWidget = nil
        widgetPanelStoredCenter = widgetPanelStack.center
        setupWidgetPanel()
        // print("loadingMode \(profileSelectorLoadingMode)")
        profileRefresh()
        if profileSelectorLoadingMode == .selectProfileFromLayoutTool, layoutEditorOnboarding == nil {
            layoutEditorOnboarding = LayoutEditorOnboarding.install(using: self)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
            layoutEditorOnboarding?.dismiss()
            layoutEditorOnboarding = nil
        }
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        saveConfirmationGeneration &+= 1
        onboardingSaveAlert = nil
        resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
        if !presentationMode.allowsEditingChrome {
            gridOverlayView.isHidden = true
            floatingJoystickDividerView.isHidden = true
            selectionOverlayView.isHidden = true
            quickActionBar.hide(animated: false)
            groupActionBar.isHidden = true
        }
        OnScreenWidgetView.editMode = false
        OnScreenWidgetView.isTweakingHighlight = false
        for case let widget as OnScreenWidgetView in onScreenWidgetViews {
            widget.updateMovementThresholdPreview()
        }
        super.viewWillDisappear(animated)
        NotificationCenter.default.post(name: Notification.Name("GameProfileSelectorCloseNotification"), object: self)
    }

    @objc func dummytest() {}

    private func denormalizeWidgetPosition(_ position: CGPoint) -> CGPoint {
        guard abs(position.x) < 2.01, abs(position.y) < 2.01 else { return position }
        let bounds = editorWidgetLayoutBounds ?? view.bounds
        return CGPoint(x: bounds.minX + position.x * bounds.width, y: bounds.minY + position.y * bounds.height)
    }

    private func getCurrentWidgetSizeReference() -> WidgetSizeReference {
        if widgetSizeTransition == .keepWidgetSize { return .longSide }
        if widgetSizeTransition == .transitionWithOrientation {
            let bounds = editorWidgetLayoutBounds ?? view.bounds
            return bounds.width > bounds.height ? .longSide : .shortSide
        }
        return .longSide
    }

    private func clearOnScreenWidgets() {
        OnScreenWidgetView.clearMappings()
        for subview in view.subviews where subview is OnScreenWidgetView {
            subview.removeFromSuperview()
        }
        onScreenWidgetViews.removeAllObjects()
    }

    private func reloadLegacyOnScreenControls(_ profile: OSCProfile) {
        layoutOSC.updateLegacyWidgets(with: profile)
        addInnerAnalogSticksToOuterAnalogLayers()
        layoutOSC.layoutChanges.removeAllObjects()
        OSCLayoutChanged()
    }

    @objc func reloadOnScreenWidgetViews() {
        
        // if self.profileSelectorLoadingMode == .selectProfileFromMainFrame { return }
        guard self.profileSelectorLoadingMode == .selectProfileFromLayoutTool || self.profileSelectorLoadingMode == .selectProfileFromStreamView else { return }
        guard isViewLoaded, view.window != nil, !isBeingDismissed else { return }
                
        OnScreenWidgetView.isTweakingHighlight = false
        OnScreenWidgetView.editMode = true

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isViewLoaded, self.view.window != nil, !self.isBeingDismissed else { return }
            self.resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
            self.hideStickIndicators()
            self.clearOnScreenWidgets()

            var oscProfile: OSCProfile?
            
            if let profileSelector = self.profileSelectorViewController, profileSelector.profiles.count > 0 {
                oscProfile = profileSelector.profiles[profileSelector.selectedProfileIndex] as? OSCProfile
            }
            else {
                oscProfile = self.profilesManager?.getSelectedProfile()
            }
            
            guard let oscProfile = oscProfile else { return }
            if self.editorWidgetProfileName != oscProfile.name {
                self.editorWidgetProfileName = oscProfile.name
                self.layoutDirectionChangeGeneration += 1
                self.layoutDirectionAlert?.dismiss(animated: false)
                self.layoutDirectionAlert = nil
                self.editorWidgetLayoutBounds = nil
                self.editorWidgetLayoutOrientation = nil
            }
            
            if self.profileSelectorLoadingMode == .selectProfileFromStreamView, oscProfile.name == "Default" {
                OnScreenWidgetView.disableFolderAnimation(for: 1)
            }
            
            if self.profileSelectorLoadingMode == .selectProfileFromStreamView || self.profileSelectorLoadingMode == .pickProfile {
                NotificationCenter.default.post(name: Notification.Name("GameProfileSelectedNotification"), object: oscProfile)
            }
            
            self.saveConfirmationGeneration &+= 1
            self.onboardingSaveAlert = nil
            self.loadWidgets(from: oscProfile)
            self.cleanupOrphanGroups()
            self.hasSavedSinceLastWidgetReload = false
            self.layoutUndoManager.clear()
            self.selectionController.clearSelection(exitMultiSelect: true)
            self.selectedWidget = nil
            self.selectedControllerLayer = nil
            self.widgetViewSelected = false
            self.controllerLayerSelected = false
            self.detailPanelExplicitlyOpen = false
            self.quickActionBar.hide(animated: false)
            self.widgetPanelStack.isHidden = true
            self.updateUndoButtonState()
            self.refreshGridOverlay()
            self.refreshSelectionOverlay()
            self.refreshGroupActionBar()
            self.refreshFloatingJoystickDivider()

            if !self.quickSwitchEnabled {
                self.originalTrackPointEnabled = OnScreenWidgetView.trackPointEnabled
                OnScreenWidgetView.trackPointEnabled = true
            }
        }
    }

    private func loadWidgets(from oscProfile: OSCProfile, to folder: OnScreenWidgetView? = nil) {
        let interactiveEditing = presentationMode.allowsEditingGesturesAndSnapping
        let hasLegacyWidget = OnScreenWidgetView.loadWidgets(from: oscProfile, to: folder) { widgetView, buttonState in
            widgetView.layoutUpdateDelegate = interactiveEditing ? self : nil
            widgetView.editorLayoutBounds = self.editorWidgetLayoutBounds
            self.view.insertSubview(widgetView, belowSubview: self.widgetPanelStack)
            widgetView.setLocation(position: self.denormalizeWidgetPosition(buttonState.position))
            widgetView.sizeReference = self.getCurrentWidgetSizeReference().rawValue
            if !interactiveEditing {
                widgetView.isUserInteractionEnabled = false
            }
            self.onScreenWidgetViews.add(widgetView)
        }

        if hasLegacyWidget {
            self.reloadLegacyOnScreenControls(oscProfile)
        } else {
            for case let layer as CALayer in self.layoutOSC.oscButtonLayerPool {
                layer.removeFromSuperlayer()
            }
            self.layoutOSC.oscButtonLayerPool.removeAllObjects()
        }
        
        // OnScreenWidgetView.deepestButton = nil;
        // _ = OnScreenWidgetView.getDeepestButton()
        var motionControlButtons = Set<OnScreenWidgetView>()
        if let deepestButton = OnScreenWidgetView.deepestButton {
            for widget in OnScreenWidgetView.mapping.values {
                if widget.widgetType == .touchPad {
                    self.view.insertSubview(widget, belowSubview: deepestButton)
                }
                if widget.isMotionControlButton {motionControlButtons.insert(widget)}
            }
            for button in motionControlButtons {self.view.insertSubview(button, belowSubview: deepestButton)}
        }
        
        view.bringSubviewToFront(toolbarRootView)
    }
    
    @objc func profileRefresh() {
        profileSelectorViewController = ProfileSelectorViewController()
        profileSelectorViewController?.layoutViewBounds = view.bounds
        profileSelectorViewController?.needToUpdateOscLayoutTVC = { [weak self] in
            guard let self else { return }
            // if !loadJustTapped {
                self.reloadOnScreenWidgetViews()
            // }
            loadJustTapped = false
            self.profileSelectorViewController?.currentOSCButtonLayers = self.layoutOSC.oscButtonLayerPool
        }
        if profileSelectorLoadingMode == .selectProfileFromLayoutTool {
            reloadOnScreenWidgetViews()
        }
    }

    @objc var profileSelectorLoadingMode: ProfileSelectorLoadingMode = .selectProfileFromLayoutTool {
        didSet {
            guard !isSyncingPresentationMode else { return }
            isSyncingPresentationMode = true
            switch profileSelectorLoadingMode {
            case .selectProfileFromStreamView:
                presentationMode = .quickProfileSwitch
                quickSwitchEnabled = true
            case .pickProfile:
                presentationMode = .pickProfile
                quickSwitchEnabled = true
            case .selectProfileFromMainFrame:
                presentationMode = .mainFrameProfileSelector
                quickSwitchEnabled = true
            case .selectProfileFromLayoutTool, .pickProfileData:
                break
            }
            isSyncingPresentationMode = false
            applyPresentationModeIfLoaded()
        }
    }

    @objc(presentProfileSelectorWithLoadingMode:)
    func presentProfileSelector(with loadingModeRawValue: Int) {
        guard let loadingMode = ProfileSelectorLoadingMode(rawValue: loadingModeRawValue) else {
            return
        }
        presentProfileSelector(with: loadingMode)
    }

    @objc func presentProfileSelector(with loadingMode: ProfileSelectorLoadingMode, animated: Bool = false) {
        profileSelectorLoadingMode = loadingMode
        presentProfileSelector(with: loadingMode, pickedProfileDataHandler: nil, animated:animated)
    }

    private func presentProfileSelector(
        with loadingMode: ProfileSelectorLoadingMode,
        pickedProfileDataHandler: ((OSCProfile) -> Void)? = nil,
        animated: Bool = false
    ) {
        hideStickIndicators()
        if loadingMode != .pickProfileData {selectedWidget = nil}
        let controller = ProfileSelectorViewController()
        controller.layoutViewBounds = view.bounds
        controller.currentOSCButtonLayers = layoutOSC.oscButtonLayerPool
        controller.modalPresentationStyle = .overCurrentContext
        controller.loadingMode = loadingMode
        controller.pickedProfileDataHandler = pickedProfileDataHandler
        if loadingMode == .selectProfileFromLayoutTool, layoutEditorOnboarding?.superview != nil {
            controller.layoutEditorOnboardingProbe = layoutEditorOnboarding
        }
        if loadingMode == .pickProfileData, layoutEditorOnboarding?.superview != nil,
           layoutEditorOnboarding?.layoutEditorOnboardingImportProfileName != nil {
            controller.layoutEditorImportOnboardingProbe = layoutEditorOnboarding
        }
        widgetPanelStack.isHidden = true
        profileSelectorViewController = controller
        controller.needToUpdateOscLayoutTVC = { [weak self] in
            guard let self else { return }
            if loadingMode == .selectProfileFromLayoutTool || loadingMode == .selectProfileFromStreamView {
                self.reloadOnScreenWidgetViews()
            }
        }
        present(controller, animated: animated) { [weak controller] in
            controller?.layoutEditorOnboardingProbe?.layoutEditorOnboardingDidPerform(.fileManagerOpened)
            controller?.layoutEditorImportOnboardingProbe?.layoutEditorOnboardingDidPerform(.importProfilesOpened)
        }
    }

    private var loadJustTapped:Bool = false
    // MARK: - Editor help menu and onboarding restart

    @IBAction func helpTapped(_ sender: Any?) {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Restart the Layout Editor Guide".localized, style: .default) { [weak self, weak sheet] _ in
            AlertControllerUtil.afterActionDismissal(of: sheet) { [weak self] in
                self?.restartLayoutEditorOnboarding()
            }
        })
        sheet.addAction(UIAlertAction(title: "View Online Documentation".localized, style: .default) { [weak sheet] _ in
            AlertControllerUtil.afterActionDismissal(of: sheet) {
                PublicUtils.openUrl("layoutEditorDocLink".localized)
            }
        })
        sheet.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    // MARK: - BEGIN Layout editor onboarding restart adapter

    private func restartLayoutEditorOnboarding() {
        resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
        layoutEditorOnboarding?.dismiss()
        layoutEditorOnboarding = nil
        onboardingDragSession = nil
        onboardingCreatedWidget = nil
        onboardingWidgetPicker = nil
        onboardingSaveAlert = nil
        selectedWidget = nil
        widgetViewSelected = false
        controllerLayerSelected = false
        bulkEditEnabled = false
        layoutEditorOnboarding = LayoutEditorOnboarding.install(using: self, restarting: true)
    }

    // MARK: - END Layout editor onboarding restart adapter

    // MARK: - Layout profile actions

    @IBAction func loadTapped(_ sender: Any?) {
        // saveTapped(nil)
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        loadJustTapped = true
        presentProfileSelector(with: .selectProfileFromLayoutTool)
    }

    @IBAction func importFromOtherButtonTapped(_ sender: Any?) {
        // importFromOtherButton.setTitle(LocalizationHelper.localizedString(forKey: "Import"), for: .normal)
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        presentProfileSelector(with: .pickProfileData) { [weak self] profile in
            guard let self, profile.name != self.profilesManager.getSelectedProfile().name else { return }
            self.layoutUndoManager.recordBeforeChange(self.captureLayoutSnapshot(actionName: "importFolder"))
            let destination = self.selectedWidget
            self.loadWidgets(from: profile, to: destination)
            self.cleanupOrphanGroups()
            self.updateUndoButtonState()
            self.refreshSelectionOverlay()
            self.refreshGroupActionBar()
            self.refreshFloatingJoystickDivider()
            if let destination, destination === self.onboardingImportFolderWidget,
               profile.name == self.layoutEditorOnboarding?.layoutEditorOnboardingImportProfileName,
               !destination.sequenceSet.isEmpty {
                self.layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.layoutImported)
            }
        }
    }

    @IBAction func clearFolderButtonTapped(_ sender: Any?) {
        if let selectedWidget = selectedWidget {
            cancelActiveArrangementPanelIfNeeded()
            layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "clearFolder"))
            OnScreenWidgetView.clearSubWidgets(for: selectedWidget, recursive: true)
            cleanupOrphanGroups()
            updateUndoButtonState()
            refreshSelectionOverlay()
            refreshGroupActionBar()
            if selectedWidget === onboardingImportFolderWidget, selectedWidget.sequenceSet.isEmpty {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.importFolderCleared)
            }
        }
    }
    
    private func setBulkEditStackHidden(_ hidden:Bool) {
        // bulkEditStack.isHidden = hidden
        let bulkEditStacks = bulkEditStacks ?? []
       
        if !hidden {
            for stack in widgetPanelStack.arrangedSubviews where stack is UIStackView {
                if !stack.isHidden {
                    preBulkEditStacks.append(stack as! UIStackView)
                    if stack == bulkMoveStack {continue}
                    stack.isHidden = true
                }
            }
        }
        else {
            for stack in preBulkEditStacks {
                stack.isHidden = false
            }
            preBulkEditStacks = []
        }
       
        for stack in bulkEditStacks {
            stack.isHidden = hidden
        }
        
        buttonModeStack.isHidden = !hidden || (selectedWidget?.widgetType != .button)
        collectedWidgetsStack.isHidden = selectedWidget?.isFolder != true
        
        if PublicUtils.isIPhone {
            vibrationStyleStack.isHidden = false
        }
        
        autoFitStack(widgetPanelStack)
    }
    
    @IBAction func bulkEditButtonTapped(_ sender: Any?) {
        guard let selectedWidgetView = selectedWidget else {return}
        if !bulkEditEnabled {applyTitle("Batch updated", for: sender as! UIButton)}
        else {applyTitle("Batch edit", for: sender as! UIButton)}
        bulkEditEnabled = !bulkEditEnabled
        
        setBulkEditStackHidden(!bulkEditEnabled)
        if selectedWidgetView.parentSequence != -1 || !bulkEditEnabled { refreshPanelForSelectedWidget(selectedWidgetView)
        }
        if selectedWidgetView === onboardingFolderWidget {
            layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(bulkEditEnabled ? .folderBulkEditStarted : .folderBulkEditFinished)
        }
    }

    /*
    @objc private func handleEnterBackground() {
    }
    */

    @objc private func handleReturnToForeground() {
        if (self.profileSelectorLoadingMode != .selectProfileFromMainFrame
            && self.profileSelectorLoadingMode != .selectProfileFromMainFrame)
        {setupWidgetPanel()}
        updateViewBounds()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        viewWillBeResized = true
        hideStickIndicators()
        if self.profileSelectorLoadingMode == .selectProfileFromLayoutTool {
            
            let oldSize = view.bounds.size
            guard oldSize.width > 0, oldSize.height > 0, size.width > 0, size.height > 0 else { return }
            let directionChanged = (oldSize.width >= oldSize.height) != (size.width >= size.height)
            let previousLayoutBounds = editorWidgetLayoutBounds ?? CGRect(origin: .zero, size: oldSize)
            let previousDirection = editorWidgetLayoutOrientation ?? (oldSize.width >= oldSize.height ? OSCLayoutOrientation.landscape : .portrait)
            layoutDirectionChangeGeneration += 1
            let generation = layoutDirectionChangeGeneration
            layoutDirectionAlert?.dismiss(animated: false)
            layoutDirectionAlert = nil
            let scaleX = size.width / oldSize.width
            let scaleY = size.height / oldSize.height

            // Preserve the normal resize path; the optional direction choice remaps its result.
            if editorWidgetLayoutBounds == nil {
                OnScreenWidgetView.transitionWidgets(in: view, to: size, coordinator: coordinator)
            }

            let legacyHistory = layoutOSC.layoutChanges.compactMap { $0 as? OnScreenButtonState }
                .map { ($0, $0.position) }
            for (state, position) in legacyHistory {
                state.position = CGPoint(x: position.x * scaleX, y: position.y * scaleY)
            }
            
            for buttonLayer in self.layoutOSC.oscButtonLayerPool {
                if let layer = buttonLayer as? CALayer {
                    let oldPosition = layer.position
                    coordinator.animate(alongsideTransition: { _ in
                        if layer == self.layoutOSC._leftStick
                           || layer == self.layoutOSC._rightStick {return}
                        layer.position = CGPoint(
                            x: oldPosition.x * scaleX,
                            y: oldPosition.y * scaleY
                        )
                    }, completion: { context in
                        if context.isCancelled { layer.position = oldPosition }
                    })
                }
            }

            coordinator.animate(alongsideTransition: nil, completion: { [weak self] context in
                guard let self else { return }
                if context.isCancelled {
                    for (state, position) in legacyHistory { state.position = position }
                }
                self.setupWidgetPanel()
                self.updateViewBounds()
                guard !context.isCancelled, self.layoutDirectionChangeGeneration == generation else { return }
                if directionChanged {
                    if self.editorWidgetLayoutBounds != nil {
                        OnScreenWidgetView.reflowEditorWidgets(in: self.view, from: previousLayoutBounds, to: self.view.bounds)
                        self.editorWidgetLayoutBounds = nil
                        self.editorWidgetLayoutOrientation = nil
                        for widget in OnScreenWidgetView.mapping.values where widget.superview === self.view {
                            widget.editorLayoutBounds = nil
                        }
                    }
                    self.offerLayoutDirectionChoice(from: self.view.bounds, direction: previousDirection, generation: generation)
                } else if self.editorWidgetLayoutBounds != nil {
                    self.keepWidgetLayoutDirection(from: previousLayoutBounds, direction: previousDirection)
                }
            })
        }
    }

    // MARK: - Layout direction choice (no additional canvas view)

    private func offerLayoutDirectionChoice(from source: CGRect, direction: OSCLayoutOrientation, generation: Int) {
        guard generation == layoutDirectionChangeGeneration, !isBeingDismissed else { return }
        // A picker may still be closing after the size transition.
        guard view.window != nil else { return }
        guard presentedViewController == nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.offerLayoutDirectionChoice(from: source, direction: direction, generation: generation)
            }
            return
        }
        let alert = UIAlertController(title: "Keep the original layout orientation?".localized,
                                      message: "Rearrange and resize widgets to keep the original landscape or portrait layout?".localized,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Yes".localized, style: .default) { [weak self] _ in
            guard let self, self.layoutDirectionChangeGeneration == generation else { return }
            self.keepWidgetLayoutDirection(from: source, direction: direction)
        })
        // The original window-based resize has already completed. No keeps that result.
        alert.addAction(UIAlertAction(title: "No".localized, style: .cancel))
        layoutDirectionAlert = alert
        present(alert, animated: true)
    }

    private func keepWidgetLayoutDirection(from source: CGRect, direction: OSCLayoutOrientation) {
        let target = WidgetCanvasView.canvasFrame(in: view.bounds, orientation: direction)
        OnScreenWidgetView.reflowEditorWidgets(in: view, from: source, to: target)
        editorWidgetLayoutBounds = target
        editorWidgetLayoutOrientation = direction
        hasSavedSinceLastWidgetReload = false
        if let selectedWidget { refreshPanelForSelectedWidget(selectedWidget) }
    }

    @objc private func deviceOrientationDidChange() {
        perform(#selector(handleOrientationChangeForOnScreenWidgets), with: self, afterDelay: 0)
    }

    @objc private func handleOrientationChangeForOnScreenWidgets() {
    
        if !viewWillBeResized { return }
        setupWidgetPanel()
        updateViewBounds()
    }

    private func updateViewBounds() {
        viewWillBeResized = false
        selectedWidget = nil
        selectedControllerLayer = nil
        profileSelectorViewController?.layoutViewBounds = view.bounds
        OSCProfilesManager.setLayoutViewBounds(view.bounds)
        OSCProfilesManager.setOnScreenWidgetViewsSet(onScreenWidgetViews)
        // reloadOnScreenWidgetViews()
    }

    @objc func OSCLayoutChanged() {
        updateUndoButtonState()
    }

    private func enableCommonWidgetTools() {
        tipTitleLabel.isHidden = true
        tipContentLabel.isHidden = true
        widgetSizeStack.isHidden = false
        widgetHeightStack.isHidden = false
        borderWidthAlphaStack.isHidden = false
        if isIPhone() { vibrationStyleStack.isHidden = false }
    }

    private func autoFitLabel(_ label: UILabel) {
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.3
        label.numberOfLines = 1
    }

    private func autoFitStack(_ stack: UIStackView) {
        let fittingSize = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        var newFrame = stack.frame
        newFrame.size = fittingSize
        stack.frame = newFrame
        updateClippedMask(for: stack)
        if #available(iOS 14, *) {
        } else {
            applyShadowForiOS13(stack)
        }
    }

    private func hideStickIndicators() {
        for case let widget as OnScreenWidgetView in view.subviews {
            widget.hideStickAnchor()
            widget.anchorBall.isHidden = true
        }
    }

    @objc private func switchAlphaSlider(_ sender: UITapGestureRecognizer) {
        guard widgetViewSelected else { return }
        alphaSliderMode = AlphaSliderMode(rawValue: (alphaSliderMode.rawValue + 1) % 4) ?? .widgetAlpha
        OnScreenWidgetView.isTweakingHighlight = alphaSliderMode == .highlightAlpha || borderWidthSliderMode == .highlightSize
        loadWidgetAlphas()
        layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.opacityLabelTapped)
    }

    @objc private func switchBorderWidthSlider(_ sender: UITapGestureRecognizer) {
        guard widgetViewSelected else { return }
        borderWidthSliderMode = BorderWidthSliderMode(rawValue: (borderWidthSliderMode.rawValue + 1) % 2) ?? .widgetBorderWidth
        OnScreenWidgetView.isTweakingHighlight = alphaSliderMode == .highlightAlpha || borderWidthSliderMode == .highlightSize
        loadWidgetWidths()
    }

    @objc private func switchDecelerationRateSlider(_ sender: UITapGestureRecognizer) {
        guard widgetViewSelected else { return }
        decelerationRateSliderMode = DecelerationRateSliderMode(rawValue: (decelerationRateSliderMode.rawValue + 1) % 2) ?? .decelerationRateX
        loadDecelerationRates()
    }

    private func setHiddenForWidgetHighlights(_ widget:OnScreenWidgetView) {
        widget.buttonDownVisualEffectLayer.isHidden = !OnScreenWidgetView.isTweakingHighlight
        widget.l3r3Indicator.isHidden = !widget.hasL3R3Indicator || !OnScreenWidgetView.isTweakingHighlight
        let hidden = !widget.isDirectionPad && !OnScreenWidgetView.isTweakingHighlight
        widget.anchorBall.isHidden = hidden
        widget.upIndicator.isHidden = hidden
        widget.downIndicator.isHidden = hidden
        widget.leftIndicator.isHidden = hidden
        widget.rightIndicator.isHidden = hidden
    }

    private func loadWidgetAlphas() {
        guard let selectedWidget, widgetViewSelected else { return }
        setHiddenForWidgetHighlights(selectedWidget)
        self.widgetAlphaSlider.isEnabled = selectedWidget.folded || !selectedWidget.isFolder
        switch alphaSliderMode {
        case .widgetAlpha:
            widgetAlphaSlider.maximumValue = 1
            widgetAlphaSlider.minimumValue = -1
            widgetAlphaSlider.value = Float(selectedWidget.originalBackgroundAlpha)
            widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity: %.2f", widgetAlphaSlider.value)
        case .labelAlpha:
            widgetAlphaSlider.maximumValue = 1
            widgetAlphaSlider.minimumValue = -1
            widgetAlphaSlider.value = Float(selectedWidget.originalLabelAlpha)
            widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Label opacity: %.2f", widgetAlphaSlider.value)
        case .borderAlpha:
            widgetAlphaSlider.maximumValue = 1
            widgetAlphaSlider.minimumValue = -1
            widgetAlphaSlider.value = Float(selectedWidget.borderAlpha)
            widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Border opacity: %.2f", widgetAlphaSlider.value)
        case .highlightAlpha:
            widgetAlphaSlider.maximumValue = 1
            widgetAlphaSlider.minimumValue = 0
            widgetAlphaSlider.value = Float(selectedWidget.highlightAlpha)
            widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Highlight opacity: %.2f", widgetAlphaSlider.value)
        }
    }

    private func loadWidgetWidths() {
        guard let selectedWidget, widgetViewSelected else { return }
        setHiddenForWidgetHighlights(selectedWidget)
        switch borderWidthSliderMode {
        case .widgetBorderWidth:
            widgetBorderWidthSlider.minimumValue = 0
            widgetBorderWidthSlider.maximumValue = 8
            widgetBorderWidthSlider.setValue(Float(selectedWidget.borderWidth), animated: false)
            widgetBorderWidthLabel.text = LocalizationHelper.localizedString(forKey: "Border width: %.2f", widgetBorderWidthSlider.value)
        case .highlightSize:
            widgetBorderWidthSlider.minimumValue = 0.01
            widgetBorderWidthSlider.maximumValue = 2
            widgetBorderWidthSlider.setValue(Float(selectedWidget.highlightSizeFactor), animated: false)
            widgetBorderWidthLabel.text = LocalizationHelper.localizedString(forKey: "Highlight size: %.2f", widgetBorderWidthSlider.value)
        }
    }

    private func loadDecelerationRates() {
        guard let selectedWidget else { return }
        let value = decelerationRateSliderMode == .decelerationRateX ? selectedWidget.decelerationRateX : selectedWidget.decelerationRateY
        decelerationRateSlider.value = Float(value)
        let key = decelerationRateSliderMode == .decelerationRateX ? "DecelerationRateX: %.3f  " : "DecelerationRateY: %.3f  "
        decelerationRateLabel.text = LocalizationHelper.localizedString(forKey: key, decelerationRateSlider.value)
    }
    
    private func refreshPanelForSelectedWidget(_ widgetView: OnScreenWidgetView) {
        // hideStickIndicators()
        if ControllerUtil.gamepadArrivalReported {clearSickInput()}
        enableCommonWidgetTools()
        widgetViewSelected = true
        controllerLayerSelected = false

        if widgetView !== selectedWidget {
            selectedWidget?.setAutoTapIntervalByText(str: autoTapField.text ?? "")
        }
        
        widgetView.hideAllHighlightLayersOfAllWidgets(selfIncluded: true)

        autoFitLabel(currentProfileLabel)
        currentProfileLabel.textAlignment = .left
        currentProfileLabel.text = LocalizationHelper.localizedString(forKey: "  Profile: %@    Alias: %@    Cmd: %@    Parent: %@", profilesManager.getSelectedProfile().name.localizedProfileName, widgetView.widgetLabel, widgetView.cmdString,  (OnScreenWidgetView.mapping[widgetView.parentSequence]?.widgetLabel ?? "null").localized)
        if selectedWidget?.hasWalkSprintKeys == true {
            let cmdCounts = widgetView.comboButtonStrings.count
            currentProfileLabel.text = LocalizationHelper.localizedString(forKey: "  Cmd: %@    Sprint: %@    Walk: %@    Parent: %@",
                widgetView.cmdString, cmdCounts>0 ? widgetView.comboButtonStrings[0] : LocalizationHelper.localizedString(forKey: "null"),
                                                                          cmdCounts>1 ? widgetView.comboButtonStrings[1] : LocalizationHelper.localizedString(forKey: "null"), (OnScreenWidgetView.mapping[widgetView.parentSequence]?.widgetLabel ?? "null").localized)
        }
        
        undoButton.alpha = widgetView.layoutChanges.count > 1 ? 1.0 : 0.3

        widgetView.accessWidgetAttributes()

        sensitivityXStack.isHidden = !widgetView.hasSensitivityX
        if widgetView.hasSensitivityX {
            sensitivityXSlider.minimumValue = Float(widgetView.sensitivityXMin)
            sensitivityXSlider.maximumValue = Float(widgetView.sensitivityXMax)
            sensitivityXSlider.value = Float(widgetView.sensitivityFactorX)
            let key = widgetView.hasSensitivityY ? "SensitivityX: %.2f" : "Sensitivity: %.2f"
            sensitivityXLabel.text = LocalizationHelper.localizedString(forKey: key, widgetView.sensitivityFactorX)
            autoFitLabel(sensitivityXLabel)
        }

        sensitivityYStack.isHidden = !widgetView.hasSensitivityY
        if widgetView.hasSensitivityY {
            sensitivityYSlider.minimumValue = Float(widgetView.sensitivityYMin)
            sensitivityYSlider.maximumValue = Float(widgetView.sensitivityYMax)
            sensitivityYSlider.value = Float(widgetView.sensitivityFactorY)
            sensitivityYLabel.text = LocalizationHelper.localizedString(forKey: "SensitivityY: %.2f", widgetView.sensitivityFactorY)
            autoFitLabel(sensitivityYLabel)
        }

        minStickOffsetStack.isHidden = !widgetView.hasMinStickOffset
        if widgetView.hasMinStickOffset {
            minStickOffsetSlider.value = Float(widgetView.minStickOffset)
            minStickOffsetLabel.text = LocalizationHelper.localizedString(forKey: "Minimum offset: %.0f", widgetView.minStickOffset)
            autoFitLabel(minStickOffsetLabel)
        }

        walkModeThresholdStack.isHidden = !widgetView.isStickWheel
        if widgetView.isStickWheel {
            walkModeThresholdSlider.value = Float(widgetView.dWheelWalkModeThreshold)
            walkModeThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Walkmode threshold: %.0f   ", widgetView.dWheelWalkModeThreshold)
            autoFitLabel(walkModeThresholdLabel)
        }

        
        sprintKeyStack.isHidden = !(widgetView.hasWalkSprintKeys && !widgetView.comboButtonStrings.isEmpty)
        walkKeyStack.isHidden = !(widgetView.hasWalkSprintKeys && widgetView.comboButtonStrings.count > 1)
        if widgetView.hasWalkSprintKeys {
            let clampedWalkThreshold = min(widgetView.walkKeyThreshold, widgetView.sprintKeyThreshold)
            if clampedWalkThreshold != widgetView.walkKeyThreshold {
                widgetView.walkKeyThreshold = clampedWalkThreshold
            }
            
            sprintKeyThresholdSlider.value = Float(widgetView.sprintKeyThreshold)
            sprintKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: " Slide threshold: %0.2f  ", sprintKeyThresholdSlider.value)
            autoFitLabel(sprintKeyThresholdLabel)
            sprintKeySelector.selectedSegmentIndex = Int(widgetView.sprintKeyActionType.rawValue)

            walkKeyThresholdSlider.value = Float(widgetView.walkKeyThreshold)
            walkKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: " Slide threshold: %0.2f  ", walkKeyThresholdSlider.value)
            walkKeySelector.selectedSegmentIndex = Int(widgetView.walkKeyActionType.rawValue)
            autoFitLabel(walkKeyThresholdLabel)

            widgetView.updateMovementThresholdPreview()
        } else {
            widgetView.updateMovementThresholdPreview()
        }

        
        slideThresholdStack.isHidden = !widgetView.hasSlideThreshold
        if widgetView.hasSlideThreshold {
            slideThresholdSlider.minimumValue = Float(widgetView.slideThresholdMin)
            slideThresholdSlider.maximumValue = Float(widgetView.slideThresholdMax)
            slideThresholdSlider.value = Float(widgetView.slideThreshold)
            slideThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Slide threshold: %.1f   ", widgetView.slideThreshold)
            autoFitLabel(slideThresholdLabel)
        }

        yawFactorStack.isHidden = !widgetView.hasYawFactor
        if widgetView.hasYawFactor {
            yawFactorSlider.minimumValue = Float(widgetView.yawFactorMin)
            yawFactorSlider.maximumValue = Float(widgetView.yawFactorMax)
            yawFactorSlider.value = Float(widgetView.yawFactor)
            yawFactorLabel.text = LocalizationHelper.localizedString(forKey: "Yaw factor: %.2f", widgetView.yawFactor)
            autoFitLabel(yawFactorLabel)
        }

        pitchFactorStack.isHidden = !widgetView.hasPitchFactor
        if widgetView.hasPitchFactor {
            pitchFactorSlider.minimumValue = Float(widgetView.pitchFactorMin)
            pitchFactorSlider.maximumValue = Float(widgetView.pitchFactorMax)
            pitchFactorSlider.value = Float(widgetView.pitchFactor)
            pitchFactorLabel.text = LocalizationHelper.localizedString(forKey: "Pitch factor: %.2f", widgetView.pitchFactor)
            autoFitLabel(pitchFactorLabel)
        }

        rollFactorStack.isHidden = !widgetView.hasRollFactor
        if widgetView.hasRollFactor {
            rollFactorSlider.minimumValue = Float(widgetView.rollFactorMin)
            rollFactorSlider.maximumValue = Float(widgetView.rollFactorMax)
            rollFactorSlider.value = Float(widgetView.rollFactor)
            rollFactorLabel.text = LocalizationHelper.localizedString(forKey: "Roll factor: %.2f", widgetView.rollFactor)
            autoFitLabel(rollFactorLabel)
        }

        stickIndicatorOffsetStack.isHidden = !widgetView.hasStickIndicatorOffset
        if widgetView.hasStickIndicatorOffset {
            hideStickIndicators()
            widgetView.touchBeganLocation = CGPoint(x: widgetView.bounds.midX, y: widgetView.bounds.height / 4)
            widgetView.showStickIndicator()
            stickIndicatorOffsetSlider.value = Float(widgetView.stickIndicatorOffset)
            stickIndicatorOffsetSliderMoved(stickIndicatorOffsetSlider)
            autoFitLabel(stickIndicatorOffsetLabel)
        }

        anchorModeStack.isHidden = !widgetView.hasAnchorMode
        if !anchorModeStack.isHidden {
            anchorModeSelector.selectedSegmentIndex = widgetView.touchPointAnchored ? 1 : 0
            autoFitLabel(stickIndicatorOffsetLabel)
        }

        widgetSizeSlider.value = Float(widgetView.denormalizedWidthFactor)
        widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", widgetView.denormalizedWidthFactor)
        autoFitLabel(widgetSizeLabel)

        widgetHeightSlider.value = Float(widgetView.denormalizedHeightFactor)
        widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", widgetView.denormalizedHeightFactor)
        autoFitLabel(widgetHeightLabel)

        componentSizeStack.isHidden = !widgetView.hasComponent
        componentSizeSlider.value = Float(widgetView.denormalizedComponentSizeFactor)
        componentSizeLabel.text = LocalizationHelper.localizedString(forKey: "Component size: %.2f   ", widgetView.denormalizedComponentSizeFactor)
        autoFitLabel(componentSizeLabel)

        loadWidgetAlphas()
        loadWidgetWidths()
        autoTapStack.isHidden = !widgetView.hasAutoTap
        setupActivationConfigStackIfNeeded()
        refreshActivationConfigSection(for: widgetView)
        autoTapField.text = widgetView.getAutoTapIntervalStr()
        autoTapField.textColor = .white
        autoTapField.keyboardType = .numbersAndPunctuation
        autoTapField.attributedPlaceholder = NSAttributedString(
            string: LocalizationHelper.localizedString(forKey: "autoTapTimerTip"),
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.77), .font: UIFont.systemFont(ofSize: 10)]
        )
        
        autoTapRepeatsField.text = widgetView.autoTapRepeats == 0 ? "∞" : "\(widgetView.autoTapRepeats)"
        autoTapRepeatsField.textColor = .white
        autoTapRepeatsField.keyboardType = .numbersAndPunctuation
        autoTapRepeatsField.attributedPlaceholder = NSAttributedString(
            string: LocalizationHelper.localizedString(forKey: "0 - infinite"),
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.77), .font: UIFont.systemFont(ofSize: 10)]
        )
        
        autoFitLabel(autoTapLabel)

        decelerationRateStack.isHidden = !widgetView.hasInertia
        decelerationRateSlider.value = Float(widgetView.decelerationRateX)
        loadDecelerationRates()
        autoFitLabel(decelerationRateLabel)

        mouseDownButtonStack.isHidden = !widgetView.isMousePadWithButtonActions
        mouseButtonDownSelector.selectedSegmentIndex = Int(widgetView.mouseButtonAction.rawValue)
        
        animatedStack.isHidden = !(widgetView.isMagnifier || widgetView.isFolder)
        animatedSelector.selectedSegmentIndex = widgetView.animatesTransition ? 1 : 0

        autoDockTimerStack.isHidden = !(widgetView.isFolder && widgetView.parentSequence == -1);
        autoDockTimerSlider.value = Float(widgetView.autoDockIdleDuration)
        autoDockTimerSliderMoved(autoDockTimerSlider)
        
        dockedAlphaStack.isHidden = !(widgetView.isFolder && widgetView.parentSequence == -1);
        dockedAlphaSlider.value = Float(widgetView.autoDockSettledAlpha)
        dockedAlphaSliderMoved(dockedAlphaSlider)

        buttonModeStack.isHidden = widgetView.widgetType != .button
        buttonModeSelector.selectedSegmentIndex = Int(widgetView.buttonMode.rawValue)
        
        collectedWidgetsStack.isHidden = !widgetView.isFolder
        collectedWidgetsSelector.selectedSegmentIndex = widgetView.folded ? 1 : 0
        revealModeSelector.selectedSegmentIndex = Int(widgetView.revealMode.rawValue)
        OnScreenWidgetView.set(folded: widgetView.folded, for: widgetView)
        
        self.bulkEditButton.isEnabled = collectedWidgetsSelector.selectedSegmentIndex == 0
        self.importFromOtherButton.isEnabled = collectedWidgetsSelector.selectedSegmentIndex == 0
        self.clearFolderButton.isEnabled = collectedWidgetsSelector.selectedSegmentIndex  == 0
        // self.placeHolderLabel1.isHidden = collectedWidgetsSelector.selectedSegmentIndex == 0
        
        // bulkMoveStack.isHidden = !widgetView.isFolder
        bulkMoveStack.isHidden = !(widgetView.isFolder || widgetView.parentSequence == -1)
        bulkMoveSelector.isEnabled = widgetView.isFolder
        clearFolderButton.isEnabled = widgetView.isFolder && !widgetView.folded
        importFromOtherButton.isEnabled = widgetView.isFolder && !widgetView.folded
        bulkMoveSelector.selectedSegmentIndex = widgetView.bulkMoveEnabled ? 1 : 0
        if !widgetView.isFolder {
            bulkMoveSelector.selectedSegmentIndex = 0
        }

        setBulkEditStackHidden(!(bulkEditEnabled && widgetView.isFolder && !widgetView.folded))
                
        if isIPhone() {
            vibrationStyleStack.isHidden = !widgetView.hasHapticFeedback
            vibrationStyleSelector.selectedSegmentIndex = widgetView.vibrationStyle
        }
        autoFitStack(widgetPanelStack)
    }

    @objc private func widgetViewTapped(_ notification: Notification) {
        guard activeArrangementSession == nil,
              activeGroupDragSession == nil,
              !selectionController.isMultiSelectMode else { return }
        guard let widgetView = notification.object as? OnScreenWidgetView else { return }
        let groupID = EditorSelectionTarget.widget(widgetView).layoutGroupID
        if let groupID, visibleGroupMembers(forGroupID: groupID).count >= 2,
           selectionController.focusedSingleMemberGroupID != groupID,
           !layoutEditorOnboardingActive {
            selectGroup(withID: groupID)
            return
        }
        applySelectionTarget(.widget(widgetView), openDetailPanel: detailPanelExplicitlyOpen || layoutEditorOnboardingActive)
    }

    @objc private func legacyOscLayerTapped(_ notification: Notification) {
        guard activeArrangementSession == nil,
              activeGroupDragSession == nil,
              !selectionController.isMultiSelectMode else { return }
        guard let controllerLayer = notification.object as? CALayer else { return }
        let groupID = EditorSelectionTarget.legacyLayer(controllerLayer).layoutGroupID
        if let groupID, visibleGroupMembers(forGroupID: groupID).count >= 2,
           selectionController.focusedSingleMemberGroupID != groupID,
           !layoutEditorOnboardingActive {
            selectGroup(withID: groupID)
            return
        }
        applySelectionTarget(.legacyLayer(controllerLayer), openDetailPanel: detailPanelExplicitlyOpen)
    }

    private func populateDetailPanelForLegacyLayer(_ controllerLayer: CALayer) {
        enableCommonWidgetTools()
        hideStickIndicators()
        widgetViewSelected = false
        selectedWidget = nil
        autoTapStack.isHidden = true
        activationConfigStack?.isHidden = true
        stickIndicatorOffsetStack.isHidden = true
        sensitivityXStack.isHidden = true
        sensitivityYStack.isHidden = true
        sprintKeyStack.isHidden = true
        walkKeyStack.isHidden = true
        mouseDownButtonStack.isHidden = true
        decelerationRateStack.isHidden = true

        controllerLayerSelected = true
        selectedControllerLayer = controllerLayer
        controllerLoadedBounds = controllerLayer.bounds

        autoFitLabel(currentProfileLabel)
        currentProfileLabel.textAlignment = .left
        currentProfileLabel.text = LocalizationHelper.localizedString(forKey: "  Profile: %@    Widget: %@", profilesManager.getSelectedProfile().name.localizedProfileName, selectedControllerLayer?.name ?? "")

        let sizeFactor = OnScreenControls.getControllerLayerSizeFactor(controllerLayer)
        widgetSizeSlider.value = Float(sizeFactor)
        widgetHeightSlider.value = Float(sizeFactor)
        let alpha = layoutOSC.getControllerLayerOpacity(controllerLayer)
        widgetAlphaSlider.value = Float(alpha)
        widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", sizeFactor)
        widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", sizeFactor)
        widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity: %.2f", alpha)
        if isIPhone() {
            vibrationStyleStack.isHidden = false
            if let style = OnScreenControls.layerVibrationStyleDic()?.object(forKey: controllerLayer.name ?? "") as? NSNumber {
                vibrationStyleSelector.selectedSegmentIndex = style.intValue
            }
        }
        autoFitStack(widgetPanelStack)
    }

    @IBAction func closeTapped(_ sender: Any?) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        guard profilesManager.getSelectedProfile().name != "Default",
              !hasSavedSinceLastWidgetReload else {
            dismissLayoutEditor()
            return
        }

        AlertControllerUtil.cancelButtonString = "Exit Directly".localized
        AlertControllerUtil.showAlert(
            in: self,
            title: "Save Changes".localized,
            message: "Save changes before closing?".localized,
            withCancel: true,
            buttonTitle: "Save".localized,
            countdown: 0,
            completion: { [weak self] in
                guard let self else { return }
                if !AlertControllerUtil.actionCancelled {
                    self.saveTapped(nil)
                }
                self.dismissLayoutEditor()
            }
        )
    }

    private func dismissLayoutEditor() {
        resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
        layoutUndoManager.clear()
        selectionController.clearSelection(exitMultiSelect: true)
        quickActionBar.hide(animated: false)
        groupActionBar.isHidden = true
        clearSickInput()
        dismiss(animated: true) {
            OnScreenWidgetView.trackPointEnabled = self.originalTrackPointEnabled
        }
    }

    @IBAction func trashCanTapped(_ sender: Any?) {
        // Legacy storyboard action retained for nib compatibility; deletion is now handled via Quick Action Bar.
    }

    @IBAction func undoTapped(_ sender: Any?) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        guard layoutUndoManager.canUndo else {
            let alert = UIAlertController(
                title: LocalizationHelper.localizedString(forKey: "Nothing to Undo"),
                message: LocalizationHelper.localizedString(forKey: "There are no changes to undo"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Ok"), style: .default))
            present(alert, animated: true)
            return
        }

        layoutUndoManager.performUndo { snapshot in
            self.restoreLayoutSnapshot(snapshot)
        }
        updateUndoButtonState()
        refreshSelectionOverlay()
        refreshQuickActionBarIfVisible()
        refreshGroupActionBar()
    }

    private func presentInvalidWidgetCommandAlert() {
        let alert = UIAlertController(
            title: LocalizationHelper.localizedString(forKey: "Invalid Input"),
            message: LocalizationHelper.localizedString(forKey: "Check the command and parameter."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Read Widget Instruction"), style: .default) { _ in
            guard let url = URL(string: LocalizationHelper.localizedString(forKey: "onScreenWidgetStackDoc")),
                  UIApplication.shared.canOpenURL(url) else { return }
            UIApplication.shared.open(url)
        })
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "OK"), style: .default))
        present(alert, animated: true)
    }

    private func isWidgetParamsValid(_ params: NSMutableDictionary) -> Bool {
        validateAndNormalizeWidgetParams(params, showAlertOnFailure: true)
    }

    private func validateAndNormalizeWidgetParams(_ params: NSMutableDictionary, showAlertOnFailure: Bool) -> Bool {
        let cmdString = (params["cmdString"] as? String ?? "").uppercased()
        let buttonLabel = params["buttonLabel"] as? String ?? ""
        var widgetShape = (params["shape"] as? String ?? "").lowercased()

        params["cmdString"] = cmdString
        let noValidKeyboardString = CommandManager.shared.extractAutoReleaseButtonStrings(from: cmdString) == nil
        let noValidSuperCombo = CommandManager.shared.extractCmdStrings(from: cmdString) == nil
        let noValidMouse = !CommandManager.mouseButtonMappings.keys.contains(cmdString)
        let noValidTouchPad = !CommandManager.touchPadCmds.contains(cmdString)
        let noValidOsc = !CommandManager.oscButtonMappings.keys.contains(cmdString)
        let noValidFunctional = !CommandManager.functionalButtonCmds.contains(cmdString)
        let noValidMotion = !CommandManager.motionControlButtonCmds.contains(cmdString)
        var invalid = noValidKeyboardString && noValidMouse && noValidTouchPad && noValidOsc && noValidFunctional && noValidSuperCombo && noValidMotion

        if buttonLabel.isEmpty {
            params["buttonLabel"] = cmdString.lowercased().capitalized
        }

        let validShapes: Set<String> = ["round", "square", "largesquare"]
        if widgetShape == "r" { widgetShape = "round" }
        else if widgetShape == "s" { widgetShape = "square" }
        else if widgetShape.isEmpty { widgetShape = "default" }
        else if !validShapes.contains(widgetShape) { invalid = true }
        params["shape"] = widgetShape

        if invalid && showAlertOnFailure { presentInvalidWidgetCommandAlert() }
        return !invalid
    }

    private func updateWidget(_ widget: OnScreenWidgetView, params: NSMutableDictionary, createNew: Bool) {
        guard isWidgetParamsValid(params) else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: createNew ? "duplicateWidget" : "editWidget"))
        let profile = OSCProfilesManager.sharedManager(.zero).getSelectedProfile()
        let newWidget = OnScreenWidgetView.widget(
            cmdString: params["cmdString"] as? String ?? "",
            buttonLabel: params["buttonLabel"] as? String ?? "",
            shape: params["shape"] as? String ?? "",
            profile: profile
        )
        
        guard let newWidget = newWidget else {return}

        newWidget.sequence = widget.sequence
        newWidget.autoDockIdleDuration = widget.autoDockIdleDuration
        newWidget.autoDockSettledAlpha = widget.autoDockSettledAlpha
        newWidget.revealMode = widget.revealMode
        newWidget.bulkMoveEnabled = widget.bulkMoveEnabled
        newWidget.editorLayoutBounds = editorWidgetLayoutBounds
        newWidget.layoutUpdateDelegate = self
        newWidget.translatesAutoresizingMaskIntoConstraints = false
        newWidget.widthFactor = widget.widthFactor
        newWidget.heightFactor = widget.heightFactor
        newWidget.borderWidth = widget.borderWidth
        newWidget.highlightSizeFactor = widget.highlightSizeFactor
        newWidget.autoTapInterval = widget.autoTapInterval
        newWidget.autoTapRepeats = widget.autoTapRepeats
        newWidget.sensitivityFactorY = widget.sensitivityFactorY
        newWidget.slideThreshold = widget.slideThreshold
        newWidget.yawFactor = widget.yawFactor
        newWidget.pitchFactor = widget.pitchFactor
        newWidget.rollFactor = widget.rollFactor
        newWidget.decelerationRateX = widget.decelerationRateX
        newWidget.decelerationRateY = widget.decelerationRateY
        newWidget.dWheelWalkModeThreshold = widget.dWheelWalkModeThreshold
        newWidget.minStickOffset = widget.minStickOffset
        newWidget.setVibration(style: Int(widget.vibrationStyle))
        newWidget.mouseButtonAction = widget.mouseButtonAction
        newWidget.animatesTransition = widget.animatesTransition
        newWidget.sprintKeyActionType = widget.sprintKeyActionType
        newWidget.sprintKeyThreshold = widget.sprintKeyThreshold
        newWidget.walkKeyActionType = widget.walkKeyActionType
        newWidget.walkKeyThreshold = widget.walkKeyThreshold
        newWidget.longPressLockEnabled = widget.longPressLockEnabled
        newWidget.continuousAutoTapEnabled = widget.continuousAutoTapEnabled
        newWidget.holdTargetToTrigger = widget.holdTargetToTrigger
        newWidget.longPressTriggerDurationMs = widget.longPressTriggerDurationMs
        newWidget.continuousAutoTapIntervalMs = widget.continuousAutoTapIntervalMs
        newWidget.continuousAutoTapHoldDurationMs = widget.continuousAutoTapHoldDurationMs
        newWidget.continuousAutoTapRepeatCount = widget.continuousAutoTapRepeatCount

        guard newWidget.widgetType == widget.widgetType else { return }
        view.insertSubview(newWidget, belowSubview: widgetPanelStack)
        newWidget.accessWidgetAttributes()
        newWidget.folded = newWidget.isFolder && widget.folded
        newWidget.buttonMode = (newWidget.widgetType == .button && newWidget.touchPadString != "") ? .regular : widget.buttonMode
        newWidget.gamingWidgetStyle = WidgetAdditionalPayload(dictionary: params[WidgetAdditionalPayload.payloadKey] as? NSDictionary).gamingWidgetStyle ?? widget.gamingWidgetStyle
        let styleChanged = newWidget.gamingWidgetStyle != widget.gamingWidgetStyle
        let directionPadHasSizeDefaults = newWidget.isDirectionPad && newWidget.gamingWidgetStyle.directionPadDefaults.widthFactor != nil
        let appliesDirectionPadTemplate = directionPadHasSizeDefaults && styleChanged
        let appliesFullDirectionPadTemplate = appliesDirectionPadTemplate && newWidget.gamingWidgetStyle == .recessedDpad
        let preservesGamingWidgetSettings = !newWidget.isDisplacementBasedStickPad || !styleChanged
        if !styleChanged && (directionPadHasSizeDefaults
            || (newWidget.isDisplacementBasedStickPad && newWidget.gamingWidgetStyle.defaultJoystickSizeFactors != nil)) {
            newWidget.widthFactor = widget.widthFactor
            newWidget.heightFactor = widget.heightFactor
        }
        if preservesGamingWidgetSettings {
            newWidget.sensitivityFactorX = widget.sensitivityFactorX
            newWidget.sensitivityFactorY = widget.sensitivityFactorY
            if !appliesDirectionPadTemplate { newWidget.componentSizeFactor = widget.componentSizeFactor }
        }
        newWidget.touchPointAnchored = widget.touchPointAnchored
        newWidget.stickIndicatorOffset = widget.stickIndicatorOffset

        if createNew {
            newWidget.setLocation(position: CGPoint(x: 90, y: 130))
            newWidget.sequence = newWidget.getAvailableSequence()
            newWidget.layoutGroupID = nil
        } else {
            newWidget.setLocation(position: widget.center)
            newWidget.sequenceSet = widget.sequenceSet
            newWidget.parentSequence = widget.parentSequence
            newWidget.layoutGroupID = widget.layoutGroupID
        }
        newWidget.layoutRotationDegrees = widget.layoutRotationDegrees

        OnScreenWidgetView.set(widget: newWidget, for: newWidget.sequence)
        newWidget.sizeReference = widget.sizeReference
        newWidget.resizeWidgetView()
        syncWidgetPositionConstraints(newWidget, center: newWidget.storedCenter)
        
        if preservesGamingWidgetSettings && !appliesFullDirectionPadTemplate {
            newWidget.adjustTransparency(alpha: widget.originalBackgroundAlpha, tweakBorderAlpha: false)
        }
        newWidget.tweakLabelAlpha(alpha: widget.originalLabelAlpha)
        if newWidget.isFolder {newWidget.reverseColorPhase(reversed: !newWidget.folded)}

        newWidget.tweakBorderAlpha(alpha: widget.borderAlpha)
        if !appliesFullDirectionPadTemplate { newWidget.tweakHighlightAlpha(alpha: widget.highlightAlpha) }
        newWidget.adjustBorder(width: widget.borderWidth)
        onScreenWidgetViews.add(newWidget)
        selectedWidget = newWidget
        if !createNew {
            onScreenWidgetViews.remove(widget)
            widget.removeFromSuperview()
        }
        applySelectionTarget(.widget(newWidget), openDetailPanel: detailPanelExplicitlyOpen || layoutEditorOnboardingActive)
        updateUndoButtonState()
    }

    private func createWidgetFromParams(_ params: NSMutableDictionary) {
        guard isWidgetParamsValid(params) else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "addWidget"))
        let profile = OSCProfilesManager.sharedManager(.zero).getSelectedProfile()
        let widgetView = OnScreenWidgetView.widget(
            cmdString: params["cmdString"] as? String ?? "",
            buttonLabel: params["buttonLabel"] as? String ?? "",
            shape: params["shape"] as? String ?? "",
            profile: profile
        )
        
        guard let widgetView = widgetView else {return}
        if let style = WidgetAdditionalPayload(dictionary: params[WidgetAdditionalPayload.payloadKey] as? NSDictionary).gamingWidgetStyle {
            widgetView.gamingWidgetStyle = style
        }
        
        view.insertSubview(widgetView, belowSubview: widgetPanelStack)
        widgetView.isHidden = true
        widgetView.sequence = widgetView.getAvailableSequence()
        OnScreenWidgetView.set(widget: widgetView, for: widgetView.sequence)
        widgetView.editorLayoutBounds = editorWidgetLayoutBounds
        widgetView.layoutUpdateDelegate = self
        widgetView.translatesAutoresizingMaskIntoConstraints = false
        onScreenWidgetViews.add(widgetView)
        widgetView.setLocation(position: CGPoint(x: 90, y: 130))
        widgetView.isHidden = false
        widgetView.resizeWidgetView()
        let componentSizeFactor = widgetView.componentSizeFactor
        widgetView.componentSizeFactor = componentSizeFactor
        widgetView.setVibration(style: Int(UIImpactFeedbackGenerator.FeedbackStyle.light.rawValue))
        updateUndoButtonState()
        refreshSelectionOverlay()
        if layoutEditorOnboarding?.layoutEditorOnboardingPickerLessonActive == true {
            onboardingCreatedWidget = widgetView
        }
        layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.compositeCreated)
    }

    private func configureWidgetAlertTextField(
        _ textField: UITextField,
        labelText: String,
        placeholder: String,
        keyboardType: UIKeyboardType,
        text: String? = nil,
        isEnabled: Bool = true
    ) {
        let label = UILabel()
        label.text = LocalizationHelper.localizedString(forKey: labelText)
        label.font = .systemFont(ofSize: 15)
        label.sizeToFit()
        textField.leftView = label
        textField.leftViewMode = .always
        textField.attributedPlaceholder = GenericUtils.getAtrributedPlaceHolder(text: LocalizationHelper.localizedString(forKey: placeholder))
        textField.font = .systemFont(ofSize: 15)
        textField.keyboardType = keyboardType
        textField.autocorrectionType = .no
        textField.spellCheckingType = .no
        textField.delegate = self
        textField.text = text
        textField.isEnabled = isEnabled
    }

    private func presentLegacyAddWidgetAlert() {
        let params = NSMutableDictionary()
        let alertController = UIAlertController(
            title: LocalizationHelper.localizedString(forKey: ""),
            message: LocalizationHelper.localizedString(forKey: "New On-Screen Widget"),
            preferredStyle: .alert
        )

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Command: ",
                placeholder: "e.g. ctrl, lswheel, wasdpad...",
                keyboardType: .asciiCapable
            )
        }

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Label: ",
                placeholder: "optional",
                keyboardType: .default
            )
        }

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Shape: ",
                placeholder: "r - round/circle, s - square/rect",
                keyboardType: .asciiCapable
            )
        }

        let readInstruction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Read Widget Instruction"), style: .default) { _ in
            if let url = URL(string: LocalizationHelper.localizedString(forKey: "onScreenWidgetStackDoc")),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }

        let cancelAction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .cancel)
        let okAction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "OK"), style: .default) { [weak self, weak alertController] _ in
            guard let self, let fields = alertController?.textFields, fields.count >= 3 else { return }
            params["cmdString"] = fields[0].text ?? ""
            params["buttonLabel"] = fields[1].text ?? ""
            params["shape"] = fields[2].text ?? ""
            self.createWidgetFromParams(params)
        }

        alertController.addAction(readInstruction)
        alertController.addAction(cancelAction)
        alertController.addAction(okAction)
        present(alertController, animated: true)
    }

    private func presentLegacyEditWidgetAlert(for widget: OnScreenWidgetView) {
        let params = NSMutableDictionary()
        let alertController = UIAlertController(
            title: LocalizationHelper.localizedString(forKey: ""),
            message: LocalizationHelper.localizedString(forKey: "Edit Selected Widget"),
            preferredStyle: .alert
        )

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Command: ",
                placeholder: "e.g. ctrl, lswheel, wasdpad...",
                keyboardType: .asciiCapable,
                text: widget.cmdString.lowercased()
            )
        }

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Label: ",
                placeholder: "optional",
                keyboardType: .default,
                text: widget.widgetLabel
            )
        }

        alertController.addTextField { [weak self] textField in
            self?.configureWidgetAlertTextField(
                textField,
                labelText: "Shape: ",
                placeholder: "r - round/circle, s - square/rect",
                keyboardType: .asciiCapable,
                text: widget.shape,
                isEnabled: widget.shape != "largeSquare"
            )
        }

        let createNewAction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Create New"), style: .default) { [weak self, weak alertController] _ in
            guard let self, let fields = alertController?.textFields, fields.count >= 3 else { return }
            params["cmdString"] = fields[0].text ?? ""
            params["buttonLabel"] = fields[1].text ?? ""
            params["shape"] = fields[2].text ?? ""
            self.updateWidget(widget, params: params, createNew: true)
        }

        let modifyAction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Modify"), style: .default) { [weak self, weak alertController] _ in
            guard let self, let fields = alertController?.textFields, fields.count >= 3 else { return }
            params["cmdString"] = fields[0].text ?? ""
            params["buttonLabel"] = fields[1].text ?? ""
            params["shape"] = fields[2].text ?? ""
            self.updateWidget(widget, params: params, createNew: false)
        }

        let cancelAction = UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Cancel"), style: .default)

        alertController.addAction(createNewAction)
        alertController.addAction(modifyAction)
        alertController.addAction(cancelAction)
        present(alertController, animated: true)
    }

    @IBAction func addTapped(_ sender: Any?) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        GenericUtils.autoPopSoftKeyboard = false
        if #available(iOS 13.0, *) {
            let pickerViewController = WidgetPickerViewController()
            pickerViewController.delegate = self
            pickerViewController.allowsBatchCreation = true
            pickerViewController.tabIdentifiers = ["gamepad", "keyboard", "functional","shortcuts"]
            pickerViewController.initialTabIdentifier = "gamepad"
            if let tour = layoutEditorOnboarding, tour.layoutEditorOnboardingPickerLessonActive {
                let bridge = WidgetPickerOnboardingBridge()
                bridge.onOpened = { [weak tour] in tour?.layoutEditorOnboardingDidPerform(.pickerOpened) }
                bridge.onClosed = { [weak tour] in tour?.layoutEditorOnboardingDidPerform(.pickerClosed) }
                bridge.onSelectionChanged = { [weak tour] in tour?.layoutEditorOnboardingPickerSelectionChanged($0) }
                bridge.onSheetChanged = { [weak tour] visible in
                    tour?.layoutEditorOnboardingDidPerform(visible ? .createSheetOpened : .createSheetClosed)
                }
                pickerViewController.onboardingBridge = bridge
                onboardingWidgetPicker = pickerViewController
            }
            pickerViewController.presentOverFullScreen(from: self)
            return
        }

        presentLegacyAddWidgetAlert()
    }

    @available(iOS 13.0, *)
    func widgetPickerViewController(_ controller: WidgetPickerViewController, didCreateWidget payload: NSDictionary) {
        let pickerAction = ((payload["pickerAction"] as? String) ?? "").lowercased()
        if pickerAction == "batch" {
            createBatchWidgets(from: payload)
            return
        }
        let params = payload.mutableCopy() as? NSMutableDictionary ?? NSMutableDictionary()
        params.removeObject(forKey: "pickerAction")
        if pickerAction == "modify", let selectedWidget {
            updateWidget(selectedWidget, params: params, createNew: false)
            return
        }
        if pickerAction == "create", controller.isEditMode, let selectedWidget {
            updateWidget(selectedWidget, params: params, createNew: true)
            return
        }
        createWidgetFromParams(params)
    }

    @IBAction func editTapped(_ sender: Any?) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        GenericUtils.autoPopSoftKeyboard = false
        guard let selectedWidget else {
            AlertControllerUtil.autoCompletion = true
            AlertControllerUtil.showAlert(in: self, title: "", message: LocalizationHelper.localizedString(forKey: "No widget selected"), withCancel: false, buttonTitle: "", countdown: 1, action: {}, completion: {})
            return
        }
        if #available(iOS 13.0, *) {
            let pickerViewController = WidgetPickerViewController()
            pickerViewController.delegate = self
            pickerViewController.tabIdentifiers = ["gamepad", "keyboard", "functional", "shortcuts"]
            pickerViewController.initialTabIdentifier = "gamepad"
            pickerViewController.isEditMode = true
            pickerViewController.initialCmdString = selectedWidget.cmdString
            pickerViewController.initialButtonLabel = selectedWidget.widgetLabel
            pickerViewController.initialShape = selectedWidget.shape
            pickerViewController.initialAdditionalPayload = WidgetAdditionalPayload(gamingWidgetStyle: selectedWidget.gamingWidgetStyle)
            if let tour = layoutEditorOnboarding, tour.layoutEditorOnboardingEditingLessonActive,
               selectedWidget === onboardingCreatedWidget {
                let bridge = WidgetPickerOnboardingBridge()
                bridge.stage = .editCombination
                bridge.onOpened = { [weak tour] in tour?.layoutEditorOnboardingDidPerform(.pickerOpened) }
                bridge.onClosed = { [weak tour] in tour?.layoutEditorOnboardingDidPerform(.pickerClosed) }
                pickerViewController.onboardingBridge = bridge
                onboardingWidgetPicker = pickerViewController
            }
            pickerViewController.presentOverFullScreen(from: self)
            return
        }

        presentLegacyEditWidgetAlert(for: selectedWidget)
    }

    @IBAction func saveTapped(_ sender: Any?) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        cleanupOrphanGroups()
        
        if false {
            let targetProfile = profilesManager.getAllProfiles()[0]
            let currentProfile = profilesManager.getSelectedProfile()
            // currentProfile.name = "RPG游戏示例 / RPG example (ZZZ in Genshin style)"
            currentProfile.name = "Default"
            // currentProfile.name = "Editable default";
            profilesManager.replace(targetProfile as! OSCProfile, with: currentProfile)
        }
         
        clearSickInput()
        OSCProfilesManager.setLayoutViewBounds(view.bounds)
        let success = profilesManager.updateSelectedProfile(layoutOSC.oscButtonLayerPool,
                                                            layoutOrientation: editorWidgetLayoutOrientation ?? (view.bounds.width >= view.bounds.height ? .landscape : .portrait))
        hasSavedSinceLastWidgetReload = success
        guard sender != nil else { return }
        guard !isBeingDismissed, view.window != nil, presentedViewController == nil else { return }
        saveConfirmationGeneration &+= 1
        let selectedProfile = profilesManager.getSelectedProfile()
        let confirmationState = LayoutSaveConfirmationState(
            targetProfileName: selectedProfile.name,
            originalEmbedWithDefaultLayout: selectedProfile.embedWithDefaultLayout,
            pendingEmbedWithDefaultLayout: selectedProfile.embedWithDefaultLayout,
            saveSucceeded: success,
            generation: saveConfirmationGeneration
        )
        presentLayoutSaveConfirmation(state: confirmationState)
    }

    private func presentLayoutSaveConfirmation(state: LayoutSaveConfirmationState) {
        let success = state.saveSucceeded
        let message = success
            ? LocalizationHelper.localizedString(forKey: "profileSaveTip")
            : LocalizationHelper.localizedString(forKey: "Profile Default can not be overwritten")
        let alert = UIAlertController(title: success ? LocalizationHelper.localizedString(forKey: "Profile updated successfully") : "", message: message, preferredStyle: .alert)
        if success {
            let embeddingTitle = state.pendingEmbedWithDefaultLayout ? "Cancel embedding".localized : "Embed with default layout".localized
            alert.addAction(UIAlertAction(title: embeddingTitle, style: .default) { [weak self, weak alert] _ in
                guard let self else { return }
                var nextState = state
                nextState.toggleEmbedding()
                AppLogger.shared.debug(
                    .layoutEditor,
                    event: "layout.save.embedding_toggled_pending",
                    "Toggled pending default-layout embedding option in save dialog",
                    fields: [
                        "profile": .string(nextState.targetProfileName),
                        "pending_embed": .bool(nextState.pendingEmbedWithDefaultLayout),
                    ]
                )
                self.onboardingSaveAlert = nil
                let presentNext = { [weak self] in
                    guard let self,
                          self.saveConfirmationGeneration == nextState.generation,
                          !self.isBeingDismissed,
                          self.view.window != nil,
                          self.presentedViewController == nil else {
                        return
                    }
                    self.presentLayoutSaveConfirmation(state: nextState)
                }
                // UIAlertAction dismisses its alert. Rebuild after dismissal with
                // the pending choice; persist only when the user confirms.
                if let alert, alert.presentingViewController != nil {
                    alert.dismiss(animated: false, completion: presentNext)
                } else {
                    DispatchQueue.main.async(execute: presentNext)
                }
            })
        }
        alert.addAction(UIAlertAction(title: LocalizationHelper.localizedString(forKey: "Ok"), style: .default) { [weak self] _ in
            guard let self else { return }
            if self.saveConfirmationGeneration == state.generation && success {
                let profile = self.profilesManager.getSelectedProfile()
                if state.shouldPersistEmbedding(currentSelectedProfileName: profile.name,
                                                currentPersistedEmbedding: profile.embedWithDefaultLayout) {
                    profile.embedWithDefaultLayout = state.pendingEmbedWithDefaultLayout
                    self.profilesManager.replaceSelectedProfile(with: profile, overwriteDefault: false)
                    AppLogger.shared.info(
                        .layoutPersistence,
                        event: "layout.save.embedding_persisted",
                        "Persisted default-layout embedding option after save confirmation",
                        fields: [
                            "profile": .string(profile.name),
                            "embed_default": .bool(profile.embedWithDefaultLayout),
                        ]
                    )
                }
            }
            self.onboardingSaveAlert = nil
            if success { self.layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.layoutSaveConfirmed) }
        })
        if success { onboardingSaveAlert = alert }
        present(alert, animated: true) { [weak self] in
            if success { self?.layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.saveDialogOpened) }
        }
    }

    var effectiveEditorCanvasBounds: CGRect {
        if let bounds = editorWidgetLayoutBounds, bounds.width > 0, bounds.height > 0 {
            return bounds
        }
        return view.bounds
    }

    private func setupGridOverlayAndToolbarButton() {
        gridOverlayView.frame = view.bounds
        gridOverlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(gridOverlayView, at: 0)
        for dynamicButton in [gridSettingsButton, floatingJoystickButton, gestureMappingButton] {
            if !toolbarStackView.arrangedSubviews.contains(dynamicButton) {
                toolbarStackView.addArrangedSubview(dynamicButton)
            }
        }
        floatingJoystickDividerView.frame = view.bounds
        floatingJoystickDividerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        floatingJoystickDividerView.onSplitRatioChanged = { [weak self] ratio in
            guard let self else { return }
            let profile = self.profilesManager.getSelectedProfile()
            profile.floatingJoystickSplitRatio = ratio
        }
        floatingJoystickDividerView.onSplitRatioDragEnded = { [weak self] ratio in
            guard let self else { return }
            let profile = self.profilesManager.getSelectedProfile()
            profile.floatingJoystickSplitRatio = ratio
            self.profilesManager.replaceSelectedProfile(with: profile, overwriteDefault: true)
            self.refreshFloatingJoystickDivider()
        }
        view.insertSubview(floatingJoystickDividerView, aboveSubview: gridOverlayView)
        refreshGridOverlay()
        refreshFloatingJoystickDivider()
    }

    private func normalizeToolbarButton(_ button: UIButton, width: CGFloat, height: CGFloat) {
        let sizeConstraints = button.constraints.filter { constraint in
            constraint.firstItem === button
                && constraint.secondItem == nil
                && (constraint.firstAttribute == .width || constraint.firstAttribute == .height)
        }
        NSLayoutConstraint.deactivate(sizeConstraints)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.contentHorizontalAlignment = .center
        button.contentVerticalAlignment = .center
        button.imageView?.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: height),
        ])
    }

    private func setupAdaptiveToolbarLayout() {
        guard !adaptiveToolbarConfigured else {
            updateAdaptiveToolbarLayout()
            return
        }
        adaptiveToolbarConfigured = true

        if toolbarStackView.arrangedSubviews.contains(exitButton) {
            toolbarStackView.removeArrangedSubview(exitButton)
        }
        if exitButton.superview !== toolbarRootView {
            exitButton.removeFromSuperview()
            toolbarRootView.addSubview(exitButton)
        }
        if toolbarExitDividerView.superview !== toolbarRootView {
            toolbarRootView.addSubview(toolbarExitDividerView)
        }
        if toolbarScrollContainerView.superview !== toolbarRootView {
            toolbarRootView.addSubview(toolbarScrollContainerView)
        }
        if toolbarScrollView.superview !== toolbarScrollContainerView {
            toolbarScrollContainerView.addSubview(toolbarScrollView)
        }
        if toolbarStackView.superview !== toolbarScrollView {
            toolbarStackView.removeFromSuperview()
            toolbarScrollView.addSubview(toolbarStackView)
        }

        toolbarScrollView.delegate = self
        toolbarStackView.translatesAutoresizingMaskIntoConstraints = false
        toolbarStackView.axis = .horizontal
        toolbarStackView.alignment = .center
        toolbarStackView.distribution = .fill
        toolbarStackView.spacing = LayoutEditorToolbarLayout.minSpacing

        normalizeToolbarButton(
            exitButton,
            width: LayoutEditorToolbarLayout.defaultExitButtonWidth,
            height: LayoutEditorToolbarLayout.defaultButtonHeight
        )
        for subview in toolbarStackView.arrangedSubviews {
            if let button = subview as? UIButton {
                normalizeToolbarButton(
                    button,
                    width: LayoutEditorToolbarLayout.defaultButtonWidth,
                    height: LayoutEditorToolbarLayout.defaultButtonHeight
                )
            }
        }

        let leadingConstraint = toolbarStackView.leadingAnchor.constraint(equalTo: toolbarScrollView.contentLayoutGuide.leadingAnchor)
        let trailingConstraint = toolbarStackView.trailingAnchor.constraint(equalTo: toolbarScrollView.contentLayoutGuide.trailingAnchor)
        toolbarStackLeadingConstraint = leadingConstraint
        toolbarStackTrailingConstraint = trailingConstraint

        NSLayoutConstraint.activate([
            exitButton.leadingAnchor.constraint(equalTo: toolbarRootView.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            exitButton.centerYAnchor.constraint(equalTo: toolbarRootView.centerYAnchor),

            toolbarExitDividerView.leadingAnchor.constraint(equalTo: exitButton.trailingAnchor, constant: 6),
            toolbarExitDividerView.centerYAnchor.constraint(equalTo: toolbarRootView.centerYAnchor),
            toolbarExitDividerView.widthAnchor.constraint(equalToConstant: 1),
            toolbarExitDividerView.heightAnchor.constraint(equalToConstant: 22),

            toolbarScrollContainerView.leadingAnchor.constraint(equalTo: toolbarExitDividerView.trailingAnchor, constant: 6),
            toolbarScrollContainerView.trailingAnchor.constraint(equalTo: toolbarRootView.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            toolbarScrollContainerView.topAnchor.constraint(equalTo: toolbarRootView.topAnchor),
            toolbarScrollContainerView.bottomAnchor.constraint(equalTo: toolbarRootView.bottomAnchor),

            toolbarScrollView.leadingAnchor.constraint(equalTo: toolbarScrollContainerView.leadingAnchor),
            toolbarScrollView.trailingAnchor.constraint(equalTo: toolbarScrollContainerView.trailingAnchor),
            toolbarScrollView.topAnchor.constraint(equalTo: toolbarScrollContainerView.topAnchor),
            toolbarScrollView.bottomAnchor.constraint(equalTo: toolbarScrollContainerView.bottomAnchor),

            leadingConstraint,
            trailingConstraint,
            toolbarStackView.topAnchor.constraint(equalTo: toolbarScrollView.contentLayoutGuide.topAnchor),
            toolbarStackView.bottomAnchor.constraint(equalTo: toolbarScrollView.contentLayoutGuide.bottomAnchor),
            toolbarStackView.heightAnchor.constraint(equalTo: toolbarScrollView.frameLayoutGuide.heightAnchor),
        ])

        toolbarRootView.bringSubviewToFront(chevronView)
        updateAdaptiveToolbarLayout()
    }

    func updateAdaptiveToolbarLayout() {
        guard adaptiveToolbarConfigured, isViewLoaded else { return }
        toolbarRootView.layoutIfNeeded()
        let availableWidth = toolbarScrollContainerView.bounds.width
        guard availableWidth > 0 else { return }

        let visibleButtonCount = toolbarStackView.arrangedSubviews.filter { !$0.isHidden }.count
        let layout = LayoutEditorToolbarLayout.compute(
            availableWidth: availableWidth,
            visibleButtonCount: visibleButtonCount
        )

        var constraintsChanged = false
        if toolbarStackView.spacing != layout.spacing {
            toolbarStackView.spacing = layout.spacing
            constraintsChanged = true
        }
        if toolbarStackLeadingConstraint?.constant != layout.leadingInset {
            toolbarStackLeadingConstraint?.constant = layout.leadingInset
            constraintsChanged = true
        }
        let trailingConstant = -layout.trailingInset
        if toolbarStackTrailingConstraint?.constant != trailingConstant {
            toolbarStackTrailingConstraint?.constant = trailingConstant
            constraintsChanged = true
        }

        toolbarScrollView.isScrollEnabled = layout.isScrollable
        toolbarScrollView.alwaysBounceHorizontal = layout.isScrollable
        toolbarScrollView.showsHorizontalScrollIndicator = layout.isScrollable
        toolbarScrollView.scrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: 1, right: 0)

        if constraintsChanged {
            toolbarScrollView.layoutIfNeeded()
        }

        if !layout.isScrollable {
            if toolbarScrollView.contentOffset != .zero {
                toolbarScrollView.setContentOffset(.zero, animated: false)
            }
        } else {
            let maxOffsetX = max(0, layout.contentWidth - availableWidth)
            let clampedX = min(max(0, toolbarScrollView.contentOffset.x), maxOffsetX)
            if abs(clampedX - toolbarScrollView.contentOffset.x) > 0.5 {
                toolbarScrollView.setContentOffset(CGPoint(x: clampedX, y: 0), animated: false)
            }
        }

        if lastAppliedToolbarLayout != layout {
            lastAppliedToolbarLayout = layout
            AppLogger.shared.debug(
                .layoutEditor,
                event: "layout.toolbar.adaptive_updated",
                "Updated layout editor top toolbar adaptive layout",
                fields: [
                    "available_width": .double(Double(availableWidth)),
                    "visible_buttons": .int(Int64(visibleButtonCount)),
                    "scrollable": .bool(layout.isScrollable),
                    "spacing": .double(Double(layout.spacing)),
                    "content_width": .double(Double(layout.contentWidth)),
                ]
            )
        }

        updateToolbarScrollEdgeFade()
    }

    private func updateToolbarScrollEdgeFade() {
        let containerBounds = toolbarScrollContainerView.bounds
        guard toolbarScrollView.isScrollEnabled, containerBounds.width > 0, containerBounds.height > 0 else {
            toolbarScrollContainerView.layer.mask = nil
            return
        }

        let effectiveContentWidth = max(toolbarScrollView.contentSize.width, lastAppliedToolbarLayout?.contentWidth ?? 0)
        let maxOffsetX = max(0, effectiveContentWidth - toolbarScrollView.bounds.width)
        let canScrollLeft = toolbarScrollView.contentOffset.x > 1
        let canScrollRight = toolbarScrollView.contentOffset.x < maxOffsetX - 1

        guard canScrollLeft || canScrollRight else {
            toolbarScrollContainerView.layer.mask = nil
            return
        }

        let fadeFraction = min(0.12, 18.0 / containerBounds.width)
        let leadingColor = (canScrollLeft ? UIColor.clear : UIColor.black).cgColor
        let trailingColor = (canScrollRight ? UIColor.clear : UIColor.black).cgColor
        let opaqueColor = UIColor.black.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        toolbarScrollMaskLayer.frame = containerBounds
        toolbarScrollMaskLayer.colors = [leadingColor, opaqueColor, opaqueColor, trailingColor]
        toolbarScrollMaskLayer.locations = [
            0.0,
            NSNumber(value: Double(fadeFraction)),
            NSNumber(value: Double(1.0 - fadeFraction)),
            1.0,
        ]
        toolbarScrollContainerView.layer.mask = toolbarScrollMaskLayer
        CATransaction.commit()
    }

    private func ensureToolbarButtonVisible(_ button: UIButton) {
        guard toolbarScrollView.isScrollEnabled, button.isDescendant(of: toolbarScrollView) else { return }
        toolbarScrollView.layoutIfNeeded()
        let buttonRectInScroll = button.convert(button.bounds, to: toolbarScrollView)
        let targetRect = buttonRectInScroll.insetBy(dx: -8, dy: 0)
        toolbarScrollView.scrollRectToVisible(targetRect, animated: false)
        updateToolbarScrollEdgeFade()
    }

    @objc func refreshFloatingJoystickDivider() {
        guard isViewLoaded else { return }
        guard presentationMode.allowsFloatingJoystickDivider, let profilesManager else {
            floatingJoystickDividerView.isHidden = true
            floatingJoystickDividerView.isUserInteractionEnabled = false
            return
        }
        let profile = profilesManager.getSelectedProfile()
        let config = FloatingJoystickConfig.from(profile: profile)
        floatingJoystickDividerView.isUserInteractionEnabled = config.enabled
        floatingJoystickDividerView.frame = view.bounds
        floatingJoystickDividerView.update(config: config, canvasRect: effectiveEditorCanvasBounds)
        floatingJoystickButton.tintColor = config.enabled ? .systemYellow : .systemTeal
        let gestureConfig = GestureMappingConfiguration.from(profile: profile)
        gestureMappingButton.tintColor = gestureConfig.hasAnyBinding ? .systemYellow : .systemTeal
    }

    @objc private func gestureMappingSettingsTapped(_ sender: UIButton) {
        ensureToolbarButtonVisible(sender)
        let profile = profilesManager.getSelectedProfile()
        let currentConfig = GestureMappingConfiguration.from(profile: profile)
        let dataMan = DataManager()
        let kbFingers = dataMan.getSettings()?.keyboardToggleFingers?.intValue ?? 3
        let vc = GestureMappingSettingsViewController(config: currentConfig, keyboardToggleFingers: kbFingers) { [weak self] updated in
            guard let self else { return }
            let activeProfile = self.profilesManager.getSelectedProfile()
            updated.apply(to: activeProfile)
            self.profilesManager.replaceSelectedProfile(with: activeProfile, overwriteDefault: true)
            self.refreshFloatingJoystickDivider()
        }
        if let popover = vc.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = self
        }
        present(vc, animated: true)
    }

    @objc private func floatingJoystickSettingsTapped(_ sender: UIButton) {
        ensureToolbarButtonVisible(sender)
        let profile = profilesManager.getSelectedProfile()
        let currentConfig = FloatingJoystickConfig.from(profile: profile)
        let vc = FloatingJoystickSettingsViewController(config: currentConfig) { [weak self] updated in
            guard let self else { return }
            let activeProfile = self.profilesManager.getSelectedProfile()
            updated.apply(to: activeProfile)
            self.profilesManager.replaceSelectedProfile(with: activeProfile, overwriteDefault: true)
            self.refreshFloatingJoystickDivider()
        }
        if let popover = vc.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = self
        }
        present(vc, animated: true)
    }

    @objc func refreshGridOverlay() {
        guard isViewLoaded else { return }
        let canvas = effectiveEditorCanvasBounds
        gridOverlayView.frame = view.bounds
        view.sendSubviewToBack(gridOverlayView)
        let config = GridSnapPreferences.shared.configuration
        let allowed = presentationMode.allowsGridOverlay
        gridOverlayView.applyPreferences(config, canvasRect: canvas, allowed: allowed)
        layoutOSC?.canvasBounds = canvas
        gridSettingsButton.tintColor = (config.showGrid || config.snapToGridEnabled) ? .systemYellow : .systemTeal
    }

    @objc private func gridSettingsTapped(_ sender: UIButton) {
        ensureToolbarButtonVisible(sender)
        let vc = GridSettingsViewController(preferences: .shared) { [weak self] in
            self?.refreshGridOverlay()
        }
        if let popover = vc.popoverPresentationController {
            popover.sourceView = sender
            popover.sourceRect = sender.bounds
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = self
        }
        present(vc, animated: true)
    }

    @objc func snapProposedCenter(_ proposedCenter: CGPoint, forWidget widget: OnScreenWidgetView) -> CGPoint {
        guard presentationMode.allowsEditingGesturesAndSnapping else {
            return proposedCenter
        }
        let canvas = effectiveEditorCanvasBounds
        layoutOSC.canvasBounds = canvas
        if let session = activeGroupDragSession, session.anchorTarget == .widget(widget) {
            let groupMembers = Set(session.memberInitialCenters.map(\.target))
            let peers = snapPeerRects(excluding: groupMembers)
            let initialGroupCenter = CGPoint(x: session.initialGroupBounds.midX, y: session.initialGroupBounds.midY)
            let proposedGroupCenter = CGPoint(
                x: initialGroupCenter.x + (proposedCenter.x - session.initialAnchorCenter.x),
                y: initialGroupCenter.y + (proposedCenter.y - session.initialAnchorCenter.y)
            )
            let snappedGroupCenter = GridSnapRuntimeCoordinator.shared.snapDraggedWidget(
                proposedCenter: proposedGroupCenter,
                widgetSize: session.initialGroupBounds.size,
                canvasBounds: canvas,
                peerRects: peers
            )
            return CGPoint(
                x: session.initialAnchorCenter.x + (snappedGroupCenter.x - initialGroupCenter.x),
                y: session.initialAnchorCenter.y + (snappedGroupCenter.y - initialGroupCenter.y)
            )
        }
        let peers = layoutOSC.snapPeerRects(excludingWidget: widget, excludingLayer: nil)
        return GridSnapRuntimeCoordinator.shared.snapDraggedWidget(
            proposedCenter: proposedCenter,
            widgetSize: widget.bounds.size,
            canvasBounds: canvas,
            peerRects: peers
        )
    }

    @objc func updateGuidelinesForOnScreenWidget(_ sender: Any) {
        guard presentationMode.allowsEditingGesturesAndSnapping else {
            layoutOSC?.hideGuidelines()
            return
        }
        guard let widget = sender as? OnScreenWidgetView else { return }
        if var session = activeGroupDragSession, session.anchorTarget == .widget(widget) {
            // Never allow folder capture to swallow one member of a dragged group.
            OnScreenWidgetView.capturer = nil
            let rawDelta = CGVector(
                dx: widget.center.x - session.initialAnchorCenter.x,
                dy: widget.center.y - session.initialAnchorCenter.y
            )
            let delta = clampedGroupDragDelta(rawDelta, for: session)
            let adjustedAnchorCenter = CGPoint(
                x: session.initialAnchorCenter.x + delta.dx,
                y: session.initialAnchorCenter.y + delta.dy
            )
            if abs(adjustedAnchorCenter.x - widget.center.x) > 0.01 || abs(adjustedAnchorCenter.y - widget.center.y) > 0.01 {
                widget.center = adjustedAnchorCenter
                widget.storedCenter = adjustedAnchorCenter
            }
            applyGroupDragDelta(delta, session: session, skipAnchor: true)
            session.didMove = true
            activeGroupDragSession = session

            let groupCenter = CGPoint(
                x: session.initialGroupBounds.midX + delta.dx,
                y: session.initialGroupBounds.midY + delta.dy
            )
            let coordinator = GridSnapRuntimeCoordinator.shared
            layoutOSC.showGuidelines(
                atCenter: groupCenter,
                verticalGuideX: coordinator.lastVerticalGuideX,
                horizontalGuideY: coordinator.lastHorizontalGuideY,
                verticalIsSmart: coordinator.lastVerticalIsSmart,
                horizontalIsSmart: coordinator.lastHorizontalIsSmart
            )
            refreshSelectionOverlay()
            repositionGroupActionBar()
            updateUndoButtonState()
            return
        }
        layoutOSC.updateGuidelinesFor(onScreenWidget: widget)
        refreshSelectionOverlay()
        updateUndoButtonState()
    }

    private func isIPhone() -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    private func clearSickInput() {
        if selectedWidget != nil && widgetViewSelected && ControllerUtil.gamepadArrivalReported {
            OnScreenControls.shared()?.clearLeftStickTouchPadFlag()
            OnScreenControls.shared()?.clearRightStickTouchPadFlag()
        }
    }

    private func updateClippedMask(for view: UIView) {
        if isIPhone() {
            let maskLayer = CAShapeLayer()
            view.layer.mask = nil
            let visibleRect = view.bounds.insetBy(dx: 40, dy: 0)
            maskLayer.path = UIBezierPath(roundedRect: visibleRect, cornerRadius: 12).cgPath
            view.layer.mask = maskLayer
        }
    }

    private func applyShadowForiOS13(_ stack: UIStackView) {
        stack.backgroundColor = .clear
        for view in stack.arrangedSubviews {
            if let subStack = view as? UIStackView {
                for subview in subStack.arrangedSubviews {
                    if let label = subview as? UILabel {
                        label.backgroundColor = (label === widgetAlphaLabel || label === decelerationRateLabel)
                            ? .clear : UIColor.black.withAlphaComponent(0.5)
                        label.layer.cornerRadius = 6
                        label.clipsToBounds = label !== widgetAlphaLabel
                        label.textAlignment = .center
                    } else {
                        subview.tintColor = .systemTeal
                        subview.layer.shadowColor = UIColor.black.withAlphaComponent(0.9).cgColor
                        subview.layer.shadowOffset = CGSize(width: 1, height: 1)
                        subview.layer.shadowOpacity = 1
                        subview.layer.shadowRadius = 5
                    }
                }
            } else {
                view.layer.cornerRadius = 10
                view.clipsToBounds = true
                view.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            }
        }
    }

    @objc private func handleProfileSelectorDismiss() {
        
        switch profileSelectorLoadingMode {
        case .selectProfileFromLayoutTool:
            if profileSelectorViewController?.loadingMode != .pickProfileData {
                setupWidgetPanel()
            }
            else {
                widgetPanelStack.isHidden = false
            }
        case .selectProfileFromMainFrame, .selectProfileFromStreamView:
            clearOnScreenWidgets()
            dismiss(animated: false)
        case .pickProfile:
            clearOnScreenWidgets()
            dismiss(animated: false)
        case .pickProfileData:
            widgetPanelStack.isHidden = false
        }
    }

    private func addInnerAnalogSticksToOuterAnalogLayers() {
        if let rightBg = layoutOSC?._rightStickBackground, let rightStick = layoutOSC?._rightStick {
            rightBg.addSublayer(rightStick)
            rightStick.position = CGPoint(x: rightBg.bounds.midX, y: rightBg.bounds.midY)
        }
        if let leftBg = layoutOSC?._leftStickBackground, let leftStick = layoutOSC?._leftStick {
            leftBg.addSublayer(leftStick)
            leftStick.position = CGPoint(x: leftBg.bounds.midX, y: leftBg.bounds.midY)
        }
    }

    
    @objc private func moveToolbar(_ sender: UIGestureRecognizer) {
        guard let toolbarTopConstraint = toolbarTopConstraintiPad ?? toolbarTopConstraintiPhone else { return }
        if !isToolbarHidden {
            UIView.animate(withDuration: 0.2, animations: {
                toolbarTopConstraint.constant -= self.toolbarRootView.frame.height
                self.view.layoutIfNeeded()
            }, completion: { finished in
                if finished {
                    self.isToolbarHidden = true
                    self.chevronImageView.image = UIImage(named: "ChevronCompactDown")
                }
            })
        } else {
            UIView.animate(withDuration: 0.2, animations: {
                toolbarTopConstraint.constant += self.toolbarRootView.frame.height
                self.view.layoutIfNeeded()
            }, completion: { finished in
                if finished {
                    self.isToolbarHidden = false
                    self.chevronImageView.image = UIImage(named: "ChevronCompactUp")
                }
            })
        }
    }

    private func handleMissingToolBarIcon(_ view: UIView) {
        for subview in view.subviews {
            if let button = subview as? UIButton {
                button.imageView?.image = button.imageView?.image?.withRenderingMode(.alwaysTemplate)
                button.tintColor = .systemTeal
                if #available(iOS 13.0, *) {
                } else {
                    button.titleLabel?.font = UIFont.systemFont(ofSize: 18, weight: .medium)
                    button.setImage(nil, for: .normal)

                    if button === exitButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Exit"), for: .normal)
                    }
                    if button === trashCanButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Del"), for: .normal)
                    }
                    if button === undoButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Undo"), for: .normal)
                    }
                    if button === saveButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Save"), for: .normal)
                    }
                    if button === loadButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Load"), for: .normal)
                    }
                    if button === addButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Add"), for: .normal)
                    }
                    if button === editButton {
                        button.setTitle(LocalizationHelper.localizedString(forKey: "Edit"), for: .normal)
                    }
                }
            }
            handleMissingToolBarIcon(subview)
        }
    }

    private func setupWidgetPanel() {
        widgetPanelStack.isHidden = !(detailPanelExplicitlyOpen || layoutEditorOnboardingActive)
        wirePanelSliderUndoHandlersIfNeeded()
        tipTitleLabel.textAlignment = .left
        tipTitleLabel.contentMode = .top
        tipTitleLabel.lineBreakMode = .byWordWrapping
        tipTitleLabel.numberOfLines = 0
        tipTitleLabel.font = .systemFont(ofSize: 23, weight: .bold)
        tipTitleLabel.text = LocalizationHelper.localizedString(forKey: "Important Tips")
        tipTitleLabel.isHidden = isIPhone()

        tipContentLabel.textAlignment = .left
        tipContentLabel.lineBreakMode = .byWordWrapping
        tipContentLabel.contentMode = .top
        tipContentLabel.numberOfLines = 0
        tipContentLabel.accessibilityIdentifier = "tipContent"
        tipContentLabel.font = .systemFont(ofSize: 15)
        tipContentLabel.text = LocalizationHelper.localizedString(forKey: "loadOswConfigTip")
        tipContentLabel.isHidden = false

        widgetPanelStack.layoutMargins = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        widgetPanelStack.isLayoutMarginsRelativeArrangement = true
        widgetPanelStack.layer.cornerRadius = 16
        widgetPanelStack.clipsToBounds = true
        widgetPanelStack.backgroundColor = widgetPanelBackgroundColor

        currentProfileLabel.text = LocalizationHelper.localizedString(forKey: "Profile: %@", profilesManager.getSelectedProfile().name.localizedProfileName)
        currentProfileLabel.layer.cornerRadius = isIPhone() ? 9 : 12
        currentProfileLabel.clipsToBounds = true
        currentProfileLabel.textAlignment = .center

        widgetSizeStack.isUserInteractionEnabled = true
        for view in widgetPanelStack.subviews {
            view.isUserInteractionEnabled = true
            if let label = view as? UILabel, view.accessibilityIdentifier == nil {
                label.font = .systemFont(ofSize: 18)
                label.textColor = .white
            }
        }

        widgetSizeSlider.addTarget(self, action: #selector(widgetSizeSliderMoved(_:)), for: .valueChanged)
        widgetSizeSlider.addTarget(self, action: #selector(onboardingSizeTouchReset(_:)), for: [.touchDown, .touchCancel])
        widgetSizeSlider.addTarget(self, action: #selector(widgetSizeSliderTouchUp(_:)), for: [.touchUpInside, .touchUpOutside])
        widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size")
        widgetSizeStack.isHidden = true
        
        widgetHeightSlider.addTarget(self, action: #selector(widgetHeightSliderMoved(_:)), for: .valueChanged)
        widgetHeightSlider.addTarget(self, action: #selector(widgetSizeSliderTouchUp(_:)), for: [.touchUpInside, .touchUpOutside])
        widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height")
        widgetHeightStack.isHidden = true
        
        componentSizeSlider.addTarget(self, action: #selector(componentSizeSliderMoved(_:)), for: .valueChanged)
        componentSizeLabel.text = LocalizationHelper.localizedString(forKey: "Component size")
        componentSizeStack.isHidden = true
        alphaSliderMode = .widgetAlpha
        widgetAlphaSlider.addTarget(self, action: #selector(widgetAlphaSliderMoved(_:)), for: .valueChanged)
        widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity")
        widgetAlphaLabel.isUserInteractionEnabled = true
        widgetAlphaLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(switchAlphaSlider(_:))))
        borderWidthSliderMode = .widgetBorderWidth
        widgetBorderWidthSlider.addTarget(self, action: #selector(widgetBorderWidthSliderMoved(_:)), for: .valueChanged)
        widgetBorderWidthLabel.text = LocalizationHelper.localizedString(forKey: "Border width")
        widgetBorderWidthLabel.isUserInteractionEnabled = true
        widgetBorderWidthLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(switchBorderWidthSlider(_:))))
        borderWidthAlphaStack.isHidden = true
        
        autoTapLabel.text = LocalizationHelper.localizedString(forKey: "Autotap timer   ")
        autoTapField.delegate = self
        autoTapRepeatsField.delegate = self
        autoTapStack.isHidden = true
        activationConfigStack?.isHidden = true
        
        sensitivityXSlider.addTarget(self, action: #selector(sensitivityXSliderMoved(_:)), for: .valueChanged)
        sensitivityXLabel.text = LocalizationHelper.localizedString(forKey: "SensitivityX")
        sensitivityXStack.isHidden = true
        sensitivityYSlider.addTarget(self, action: #selector(sensitivityYSliderMoved(_:)), for: .valueChanged)
        sensitivityYLabel.text = LocalizationHelper.localizedString(forKey: "SensitivityY")
        sensitivityYStack.isHidden = true
        
        walkModeThresholdSlider.addTarget(self, action: #selector(walkModeThresholdSliderMoved(_:)), for: .valueChanged)
        walkModeThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Walkmode threshold")
        walkModeThresholdStack.isHidden = true
        
        let whiteAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: UIColor.white]
        
        sprintKeyThresholdSlider.addTarget(self, action: #selector(sprintKeyThresholdSliderMoved(_:)), for: .valueChanged)
        sprintKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Slide threshold")
        sprintKeySelector.addTarget(self, action: #selector(sprintKeyActionChanged(_:)), for: .valueChanged)
        sprintKeySelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        sprintKeyStack.isHidden = true
        
        walkKeyThresholdSlider.addTarget(self, action: #selector(walkKeyThresholdSliderMoved(_:)), for: .valueChanged)
        walkKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Slide threshold")
        walkKeySelector.addTarget(self, action: #selector(walkKeyActionChanged(_:)), for: .valueChanged)
        walkKeySelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        walkKeyStack.isHidden = true
        
        minStickOffsetSlider.addTarget(self, action: #selector(minStickOffsetSliderMoved(_:)), for: .valueChanged)
        minStickOffsetLabel.text = LocalizationHelper.localizedString(forKey: "Minimum offset")
        minStickOffsetStack.isHidden = true
        slideThresholdSlider.addTarget(self, action: #selector(slideThresholdSliderMoved(_:)), for: .valueChanged)
        slideThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Slide threshold")
        slideThresholdStack.isHidden = true
        yawFactorSlider.addTarget(self, action: #selector(yawFactorSliderMoved(_:)), for: .valueChanged)
        yawFactorLabel.text = LocalizationHelper.localizedString(forKey: "Yaw Factor")
        yawFactorStack.isHidden = true
        pitchFactorSlider.addTarget(self, action: #selector(pitchFactorSliderMoved(_:)), for: .valueChanged)
        pitchFactorLabel.text = LocalizationHelper.localizedString(forKey: "Pitch Factor")
        pitchFactorStack.isHidden = true
        rollFactorSlider.addTarget(self, action: #selector(rollFactorSliderMoved(_:)), for: .valueChanged)
        rollFactorLabel.text = LocalizationHelper.localizedString(forKey: "Roll Factor")
        rollFactorStack.isHidden = true
        decelerationRateLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(switchDecelerationRateSlider(_:))))
        decelerationRateLabel.isUserInteractionEnabled = true
        decelerationRateSlider.addTarget(self, action: #selector(decelerationRateSliderMoved(_:)), for: .valueChanged)
        decelerationRateLabel.text = LocalizationHelper.localizedString(forKey: "Deceleration Rate")
        decelerationRateStack.isHidden = true

        // Keep the storyboard labels and their tap gestures; outline only their bounds.
        for label in [widgetAlphaLabel!, decelerationRateLabel!] {
            label.backgroundColor = .clear
            label.layer.cornerRadius = 6
            label.layer.cornerCurve = .continuous
            label.layer.borderWidth = 1
            label.layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        }
        // Expand only the outline; keep the label's text and storyboard layout unchanged.
        widgetAlphaLabel.layer.borderWidth = 0
        widgetAlphaLabel.clipsToBounds = false
        widgetAlphaOutline.fillColor = UIColor.clear.cgColor
        widgetAlphaOutline.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
        widgetAlphaOutline.lineWidth = 1
        if widgetAlphaOutline.superlayer == nil { widgetAlphaLabel.layer.addSublayer(widgetAlphaOutline) }
        updateWidgetAlphaOutline()
        
        stickIndicatorOffsetSlider.addTarget(self, action: #selector(stickIndicatorOffsetSliderMoved(_:)), for: .valueChanged)
        stickIndicatorOffsetLabel.text = LocalizationHelper.localizedString(forKey: "Indicator offset")
        stickIndicatorOffsetStack.isHidden = true
        
        autoDockTimerSlider.addTarget(self, action: #selector(autoDockTimerSliderMoved(_:)), for: .valueChanged)
        autoDockTimerLabel.text = LocalizationHelper.localizedString(forKey: "Auto dock")
        autoDockTimerStack.isHidden = true;
        
        dockedAlphaSlider.addTarget(self, action: #selector(dockedAlphaSliderMoved(_:)), for: .valueChanged)
        dockedAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Docked opacity")
        dockedAlphaStack.isHidden = true;
        
        anchorModeSelector.addTarget(self, action: #selector(anchorModeChanged(_:)), for: .valueChanged)
        anchorModeSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        anchorModeStack.isHidden = true
        
        mouseButtonDownSelector.addTarget(self, action: #selector(mouseDownButtonChanged(_:)), for: .valueChanged)
        mouseButtonDownSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        mouseDownButtonStack.isHidden = true
        
        animatedSelector.addTarget(self, action: #selector(animationChanged(_:)), for: .valueChanged)
        animatedSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        animatedStack.isHidden = true
        
        buttonModeSelector.addTarget(self, action: #selector(buttonModeChanged(_:)), for: .valueChanged)
        buttonModeSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        buttonModeStack.isHidden = true
        
        collectedWidgetsSelector.addTarget(self, action: #selector(collectionHiddenChanged(_:)), for: .valueChanged)
        collectedWidgetsSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        revealModeSelector.addTarget(self, action: #selector(revealModeChanged(_:)), for: .valueChanged)
        revealModeSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        collectedWidgetsStack.isHidden = true
        
        bulkMoveSelector.addTarget(self, action: #selector(bulkMoveChanged(_:)), for: .valueChanged)
        bulkMoveSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
        bulkMoveStack.isHidden = true
        
        applyTitle("Clear", for: clearFolderButton)
        applyTitle("Import", for: importFromOtherButton)
        applyTitle("Batch edit", for: bulkEditButton, state: .normal)
        
        bulkWidthSlider.addTarget(self, action: #selector(bulkWidthSliderMoved(_:)), for: .valueChanged)
        bulkWidthLabel.text = LocalizationHelper.localizedString(forKey: "Width")
        
        bulkHeightSlider.addTarget(self, action: #selector(bulkHeightSliderMoved(_:)), for: .valueChanged)
        bulkHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height")
        
        bulkAlphaSlider.addTarget(self, action: #selector(bulkAlphaSliderMoved(_:)), for: .valueChanged)
        bulkAlphaSlider.addTarget(self, action: #selector(onboardingBulkAlphaTouchReset(_:)), for: [.touchDown, .touchCancel])
        bulkAlphaSlider.addTarget(self, action: #selector(onboardingBulkAlphaTouchEnded(_:)), for: [.touchUpInside, .touchUpOutside])
        bulkAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity")
        
        bulkBorderWidthSlider.addTarget(self, action: #selector(bulkBorderWidthSliderMoved(_:)), for: .valueChanged)
        bulkBorderWidthLabel.text = LocalizationHelper.localizedString(forKey: "Border width")
        
        bulkLabelAlphaSlider.addTarget(self, action: #selector(bulkLabelAlphaSliderMoved(_:)), for: .valueChanged)
        bulkLabelAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Label opacity")
        
        bulkBorderAlphaSlider.addTarget(self, action: #selector(bulkBorderAlphaSliderMoved(_:)), for: .valueChanged)
        bulkBorderAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Border opacity")

        bulkHighlightAlphaSlider.addTarget(self, action: #selector(bulkHighlightAlphaSliderMoved(_:)), for: .valueChanged)
        bulkHighlightAlphaSlider.addTarget(self, action: #selector(bulkHighlightAlphaSliderMoveStopped(_:)), for: [.touchUpInside, .touchUpOutside])
        bulkHighlightAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Highlight opacity")

        bulkHighlightSizeSlider.minimumValue = 0.01
        bulkHighlightSizeSlider.maximumValue = 2
        bulkHighlightSizeSlider.addTarget(self, action: #selector(bulkHighlightSizeSliderMoved(_:)), for: .valueChanged)
        bulkHighlightSizeSlider.addTarget(self, action: #selector(bulkHighlightSizeSliderMoveStopped(_:)), for: [.touchUpInside, .touchUpOutside])
        bulkHighlightSizeLabel.text = LocalizationHelper.localizedString(forKey: "Highlight size")

        
        for stack in bulkEditStacks ?? [] {
            stack.isHidden = true
        }

        if isIPhone() {
            vibrationStyleSelector.addTarget(self, action: #selector(vibrationStyleChanged(_:)), for: .valueChanged)
            vibrationStyleSelector.setTitleTextAttributes(whiteAttrs, for: .normal)
            vibrationStyleStack.isHidden = true
        }

        view.bringSubviewToFront(toolbarRootView)
        view.insertSubview(widgetPanelStack, belowSubview: toolbarRootView)
        widgetPanelStack.translatesAutoresizingMaskIntoConstraints = true
        autoFitStack(widgetPanelStack)
        let panelTop: CGFloat
        if isIPhone() {
            view.layoutIfNeeded()
            // Anchor below the expanded toolbar body.
            // Collapsing the toolbar should not change the panel's default position.
            let hiddenOffset = isToolbarHidden ? toolbarRootView.bounds.height : 0
            let toolbarBottom = toolbarRootView.convert(toolbarRootView.bounds, to: view).maxY
            panelTop = max(view.safeAreaInsets.top, toolbarBottom + hiddenOffset) + 8
        } else {
            panelTop = 100
        }
        widgetPanelStack.frame.origin = CGPoint(
            x: view.bounds.midX - widgetPanelStack.bounds.width / 2,
            y: panelTop
        )
        widgetPanelStoredCenter = widgetPanelStack.center

        if isIPhone() {
            for view in widgetPanelStack.arrangedSubviews {
                view.transform = CGAffineTransform(scaleX: 0.83, y: 0.83)
            }
            widgetPanelStack.layoutMargins = UIEdgeInsets(top: 3, left: 2, bottom: 7, right: 2)
            let maskLayer = CAShapeLayer()
            let visibleRect = widgetPanelStack.bounds.insetBy(dx: 40, dy: 0)
            maskLayer.path = UIBezierPath(roundedRect: visibleRect, cornerRadius: 12).cgPath
            widgetPanelStack.layer.mask = maskLayer
            let shouldTrimVibrationSegments: Bool
            if #available(iOS 13.0, *) {
                shouldTrimVibrationSegments = vibrationStyleSelector.numberOfSegments != 6
            } else {
                shouldTrimVibrationSegments = true
            }
            if shouldTrimVibrationSegments {
                vibrationStyleSelector.removeSegment(at: 3, animated: false)
                vibrationStyleSelector.removeSegment(at: 3, animated: false)
            }
        }
    }

    private func applyTitle(_ title:String, for button: UIButton, state: UIControl.State = .normal) {
        let title = LocalizationHelper.localizedString(forKey: title)
        let attr: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor(red: 115/255.0, green: 224/255.0, blue: 251/255.0, alpha: 1.0),
            .font: UIFont.systemFont(ofSize: 11, weight: .medium)
        ]
        button.setAttributedTitle(NSAttributedString(string: title, attributes: attr), for: state)
    }
    
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == autoTapField {
            textField.resignFirstResponder()
            selectedWidget?.setAutoTapIntervalByText(str: textField.text ?? "")
        }
        if textField == autoTapRepeatsField {
            textField.resignFirstResponder()
            if let repeats = UInt32(textField.text ?? "") {
                selectedWidget?.autoTapRepeats = repeats
            }
            else {selectedWidget?.autoTapRepeats = 0}
        }
        if textField == continuousRepeatsField {
            textField.resignFirstResponder()
            layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "continuousAutoTapRepeats"))
            let trimmed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "∞" || trimmed == "0" {
                selectedWidget?.continuousAutoTapRepeatCount = 0
                textField.text = "∞"
            } else if let repeats = UInt32(trimmed) {
                selectedWidget?.continuousAutoTapRepeatCount = repeats
                textField.text = "\(repeats)"
            } else {
                selectedWidget?.continuousAutoTapRepeatCount = 0
                textField.text = "∞"
            }
            updateUndoButtonState()
        }
        return true
    }

    func textFieldShouldBeginEditing(_ textField: UITextField) -> Bool {
        if GenericUtils.autoPopSoftKeyboard {
            return true
        }
        GenericUtils.autoPopSoftKeyboard = true
        return false
    }

    @objc private func widgetSizeSliderMoved(_ sender: UISlider) {
        if sender === widgetSizeSlider, resizingCreatedWidgetForOnboarding, let limits = onboardingResizeLimits {
            sender.value = min(2.0, max(limits.initialSize, sender.value))
        }
        if let selectedWidget, widgetViewSelected {
            selectedWidget.translatesAutoresizingMaskIntoConstraints = true
            let aspectRatio = selectedWidget.heightFactor / selectedWidget.widthFactor
            selectedWidget.widthFactor = CGFloat(sender.value)
            selectedWidget.heightFactor = min(max(CGFloat(sender.minimumValue), selectedWidget.widthFactor * aspectRatio), CGFloat(sender.maximumValue))
            widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", sender.value)
            widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", selectedWidget.heightFactor)
            widgetHeightSlider.value = Float(selectedWidget.heightFactor)
        }
        if let selectedControllerLayer, controllerLayerSelected {
            layoutOSC.resizeControllerLayer(with: selectedControllerLayer, and: CGFloat(sender.value))
            widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", sender.value)
            widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", sender.value)
            widgetHeightSlider.value = sender.value
        }
        if sender === widgetSizeSlider, resizingCreatedWidgetForOnboarding, let limits = onboardingResizeLimits {
            onboardingResizeChanged = Float(selectedWidget?.denormalizedWidthFactor ?? 0) > limits.initialSize + 0.001
        }
    }
    
    @objc private func widgetSizeSliderTouchUp(_ sender: UISlider) {
        if let selectedWidget, widgetViewSelected {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                selectedWidget.isBeingResized = false
            }
        }
        guard sender === widgetSizeSlider, resizingCreatedWidgetForOnboarding, onboardingResizeChanged,
              let limits = onboardingResizeLimits,
              Float(selectedWidget?.denormalizedWidthFactor ?? 0) > limits.initialSize + 0.001 else { return }
        layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.createdWidgetResized)
    }

    @objc private func widgetHeightSliderMoved(_ sender: UISlider) {
        widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", sender.value)
        if let selectedWidget, widgetViewSelected {
            selectedWidget.translatesAutoresizingMaskIntoConstraints = true
            if selectedWidget.shape == "round" { return }
            selectedWidget.heightFactor = CGFloat(sender.value)
        }
    }

    @objc private func componentSizeSliderMoved(_ sender: UISlider) {
        componentSizeLabel.text = LocalizationHelper.localizedString(forKey: "Component size: %.2f   ", sender.value)
        if let selectedWidget, widgetViewSelected {
            selectedWidget.translatesAutoresizingMaskIntoConstraints = true
            selectedWidget.componentSizeFactor = CGFloat(sender.value)
        }
    }

    @objc private func widgetAlphaSliderMoved(_ sender: UISlider) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let selectedWidget, widgetViewSelected {
            switch alphaSliderMode {
            case .widgetAlpha: selectedWidget.adjustTransparency(alpha: CGFloat(sender.value), tweakBorderAlpha: true)
            case .labelAlpha: selectedWidget.tweakLabelAlpha(alpha: CGFloat(sender.value))
            case .borderAlpha: selectedWidget.tweakBorderAlpha(alpha: CGFloat(sender.value))
            case .highlightAlpha: selectedWidget.tweakHighlightAlpha(alpha: CGFloat(sender.value))
            }
            loadWidgetAlphas()
        }
        if let selectedControllerLayer, controllerLayerSelected {
            layoutOSC.adjustControllerLayerOpacity(with: selectedControllerLayer, and: CGFloat(sender.value))
        }
        CATransaction.commit()
    }

    @objc private func widgetBorderWidthSliderMoved(_ sender: UISlider) {
        if let selectedWidget, widgetViewSelected {
            switch borderWidthSliderMode {
            case .widgetBorderWidth:
                selectedWidget.adjustBorder(width: CGFloat(sender.value))
            case .highlightSize:
                selectedWidget.highlightSizeFactor = CGFloat(sender.value)
                if selectedWidget.widgetType == .button { selectedWidget.setupButtonDownVisualEffectLayer() }
                if selectedWidget.hasL3R3Indicator { selectedWidget.setupL3R3Indicator() }
                if selectedWidget.isDirectionPad { selectedWidget.setupLrudDirectionIndicatorlayers() }
            }
        }
        loadWidgetWidths()
    }
    
    
    @objc private func bulkBorderWidthSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkBorderWidthLabel.text = LocalizationHelper.localizedString(forKey: "Border width: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                OnScreenWidgetView.mapping[sequence]?.adjustBorder(width: CGFloat(sender.value))
            }
        }
        else if selectedWidget.parentSequence == -1 {
            for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                widget.adjustBorder(width: CGFloat(sender.value))
            }
        }
    }
    
    @objc private func bulkWidthSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkWidthLabel.text = LocalizationHelper.localizedString(forKey: "Width: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                let widget = OnScreenWidgetView.mapping[sequence];
                if widget?.widgetType == .touchPad { continue }
                widget?.widthFactor = CGFloat(sender.value)
            }
        }
        else if selectedWidget.parentSequence == -1 {
             for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                 if widget.widgetType == .touchPad { continue }
                 widget.widthFactor = CGFloat(sender.value)
             }
         }
    }

    @objc private func bulkHeightSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                let widget = OnScreenWidgetView.mapping[sequence];
                if widget?.widgetType == .touchPad { continue }
                widget?.heightFactor = CGFloat(sender.value)
            }
        }
        else if selectedWidget.parentSequence == -1 {
             for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                 if widget.widgetType == .touchPad { continue }
                 widget.heightFactor = CGFloat(sender.value)
             }
         }
    }
    
    @objc private func bulkAlphaSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        if layoutEditorOnboarding?.layoutEditorOnboardingFolderLessonActive == true,
           bulkEditEnabled, selectedWidget === onboardingFolderWidget {
            onboardingBulkAlphaChanged = true
        }
        bulkAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                let widget = OnScreenWidgetView.mapping[sequence];
                if widget?.widgetType == .touchPad { continue }
                widget?.adjustTransparency(alpha: CGFloat(sender.value), tweakBorderAlpha: false)
            }
        }
        else if selectedWidget.parentSequence == -1 {
            for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                if widget.widgetType == .touchPad { continue }
                widget.adjustTransparency(alpha: CGFloat(sender.value), tweakBorderAlpha: false)
            }
        }
    }
    
    // MARK: - BEGIN Layout editor onboarding bulk-opacity probes

    @objc private func onboardingBulkAlphaTouchReset(_ sender: UISlider) {
        onboardingBulkAlphaChanged = false
    }

    @objc private func onboardingBulkAlphaTouchEnded(_ sender: UISlider) {
        defer { onboardingBulkAlphaChanged = false }
        guard onboardingBulkAlphaChanged, bulkEditEnabled, let selectedWidget, selectedWidget === onboardingFolderWidget else { return }
        layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.folderOpacityAdjusted)
    }

    // MARK: - END Layout editor onboarding bulk-opacity probes

    // MARK: - Widget property actions

    @objc private func bulkLabelAlphaSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkLabelAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Label opacity: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                OnScreenWidgetView.mapping[sequence]?.tweakLabelAlpha(alpha: CGFloat(sender.value))
            }
        }
        else if selectedWidget.parentSequence == -1 {
             for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                 widget.tweakLabelAlpha(alpha: CGFloat(sender.value))
             }
         }
    }

    @objc private func bulkBorderAlphaSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkBorderAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Border opacity: %.2f", sender.value)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                OnScreenWidgetView.mapping[sequence]?.tweakBorderAlpha(alpha: CGFloat(sender.value))
            }
        }
        else if selectedWidget.parentSequence == -1 {
            for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                widget.tweakBorderAlpha(alpha: CGFloat(sender.value))
            }
        }
    }
    
    @objc private func bulkHighlightAlphaSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkHighlightAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Highlight opacity: %.2f", sender.value)
        OnScreenWidgetView.isTweakingHighlight = true
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                let widget = OnScreenWidgetView.mapping[sequence]
                widget?.tweakHighlightAlpha(alpha: CGFloat(sender.value))
                guard let widget = widget else {continue}
                setHiddenForWidgetHighlights(widget)
            }
        }
        else if selectedWidget.parentSequence == -1 {
            for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                widget.tweakHighlightAlpha(alpha: CGFloat(sender.value))
                setHiddenForWidgetHighlights(widget)
            }
        }
    }
    
    @objc private func bulkHighlightAlphaSliderMoveStopped(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            OnScreenWidgetView.isTweakingHighlight = false
            if selectedWidget.isFolder {
                for sequence in selectedWidget.sequenceSet {
                    let widget = OnScreenWidgetView.mapping[sequence]
                    guard let widget = widget else {continue}
                    self.setHiddenForWidgetHighlights(widget)
                }
            }
            else if selectedWidget.parentSequence == -1 {
                for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                    self.setHiddenForWidgetHighlights(widget)
                }
            }
        }
    }
    
    @objc private func bulkHighlightSizeSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        bulkHighlightSizeLabel.text = LocalizationHelper.localizedString(forKey: "Highlight size: %.2f", sender.value)
        OnScreenWidgetView.isTweakingHighlight = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if selectedWidget.isFolder {
            for sequence in selectedWidget.sequenceSet {
                let widget = OnScreenWidgetView.mapping[sequence]
                if widget?.widgetType == .button {
                    widget?.highlightSizeFactor = CGFloat(sender.value)
                    widget?.setupButtonDownVisualEffectLayer()
                }
                // if widget?.hasL3R3Indicator == true { widget?.setupL3R3Indicator() }
                guard let widget = widget else {continue}
                setHiddenForWidgetHighlights(widget)
            }
        }
        else if selectedWidget.parentSequence == -1 {
            for widget in OnScreenWidgetView.mapping.values where widget.parentSequence == -1 {
                if widget.widgetType == .button {
                    widget.highlightSizeFactor = CGFloat(sender.value)
                    widget.setupButtonDownVisualEffectLayer()
                }
                self.setHiddenForWidgetHighlights(widget)
            }
        }
        CATransaction.commit()
    }
    
    @objc private func bulkHighlightSizeSliderMoveStopped(_ sender: UISlider) {
        bulkHighlightAlphaSliderMoveStopped(sender)
        return
    }
    
    @objc private func autoDockTimerSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        selectedWidget.autoDockIdleDuration = TimeInterval(Int(sender.value))
        autoDockTimerLabel.text = Int(sender.value) == 0 ? LocalizationHelper.localizedString(forKey: "Auto dock disabled", Int(sender.value)) : LocalizationHelper.localizedString(forKey: "Auto dock: %d s", Int(sender.value))
        return
    }

    @objc private func dockedAlphaSliderMoved(_ sender: UISlider) {
        guard let selectedWidget = selectedWidget else {return}
        selectedWidget.autoDockSettledAlpha = CGFloat(sender.value)
        dockedAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Docked opacity: %d%%", Int(sender.value*100))
        return
    }
    
    @objc private func animationChanged(_ sender: UISegmentedControl) {
        selectedWidget?.animatesTransition = sender.selectedSegmentIndex == 1
    }
    
    @objc private func mouseDownButtonChanged(_ sender: UISegmentedControl) {
        selectedWidget?.mouseButtonAction = MouseButtonAction(rawValue: sender.selectedSegmentIndex) ?? .hovering
    }

    @objc private func buttonModeChanged(_ sender: UISegmentedControl) {
        if let selectedWidget {
            switch sender.selectedSegmentIndex {
            case ButtonMode.slideToToggle.rawValue where selectedWidget.isRegularFunctionalButton:
                self.handleInvalidButtonModeTipsFor(widget: selectedWidget, sender: sender)
            case ButtonMode.slideAndHold.rawValue where (selectedWidget.isRegularFunctionalButton && !selectedWidget.isFolder) || selectedWidget.containsShortcutAction:
                self.handleInvalidButtonModeTipsFor(widget: selectedWidget, sender: sender)
            case ButtonMode.tapToToggle.rawValue where selectedWidget.isRegularFunctionalButton && !selectedWidget.isTapToToggleException:
                self.handleInvalidButtonModeTipsFor(widget: selectedWidget, sender: sender)
            default:
                GenericUtils.handleButtonModeTip(in: self)
                selectedWidget.buttonMode = ButtonMode(rawValue: sender.selectedSegmentIndex) ?? .slideToToggle
            }
        }
    }
    private func handleInvalidButtonModeTipsFor(widget: OnScreenWidgetView, sender: UISegmentedControl) {
        AlertControllerUtil.showAlert(
            in: self,
            title: LocalizationHelper.localizedString(forKey: "Tips"),
            message: "\n\(LocalizationHelper.localizedString(forKey: "invalidButtonModeTip"))\n\n\(LocalizationHelper.localizedString(forKey:widget.isFolder ? "folderButtonModeTip" : ""))",
            withCancel: false,
            buttonTitle: LocalizationHelper.localizedString(forKey: "Got it!"),
            countdown: 0,
            completion: {
                sender.selectedSegmentIndex = sender.previousSelectedSegmentIndex
            }
        )
    }
    
    private func popBulkEditTip() {
        AlertControllerUtil.showAlert(
            in: self,
            title: LocalizationHelper.localizedString(forKey: "Tips"),
            message: LocalizationHelper.localizedString(forKey: "bulkEditTip"),
            withCancel: false,
            buttonTitle: LocalizationHelper.localizedString(forKey: "Got it!"),
            countdown: 0,
        )
    }

    @objc private func collectionHiddenChanged(_ sender: UISegmentedControl) {
        if let selectedWidget {
            OnScreenWidgetView.set(folded: sender.selectedSegmentIndex == 1, for: selectedWidget)
            if sender.selectedSegmentIndex == 1, bulkEditEnabled {
                self.bulkEditButtonTapped(self.bulkEditButton)
            }
        }
        self.bulkEditButton.isEnabled = sender.selectedSegmentIndex == 0
        self.importFromOtherButton.isEnabled = sender.selectedSegmentIndex == 0
        self.clearFolderButton.isEnabled = sender.selectedSegmentIndex  == 0
        self.widgetAlphaSlider.isEnabled = sender.selectedSegmentIndex == 1
        if let selectedWidget, selectedWidget === onboardingStorageFolder {
            layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(selectedWidget.folded ? .storedFolderFolded : .storedFolderUnfolded)
        }
        if sender.selectedSegmentIndex == 0, let selectedWidget, selectedWidget === onboardingFolderWidget {
            layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.folderExpanded)
        }
        if sender.selectedSegmentIndex == 0, let selectedWidget, selectedWidget === onboardingImportFolderWidget {
            layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.importFolderExpanded)
        }
    }

    @objc private func bulkMoveChanged(_ sender: UISegmentedControl) {
        selectedWidget?.bulkMoveEnabled = sender.selectedSegmentIndex == 1
    }

    @objc private func revealModeChanged(_ sender: UISegmentedControl) {
        if let selectedWidget {
            selectedWidget.revealMode = RevealMode(rawValue: sender.selectedSegmentIndex) ?? .coexist
            OnScreenWidgetView.set(folded: selectedWidget.folded, for: selectedWidget)
        }
    }

    @objc private func vibrationStyleChanged(_ sender: UISegmentedControl) {
        guard let selectedWidgetView = selectedWidget else {return}
        
        if #available(iOS 13.0, *) {
            if sender.selectedSegmentIndex <= UIImpactFeedbackGenerator.FeedbackStyle.rigid.rawValue {
                vibrationGenerator = UIImpactFeedbackGenerator(style: UIImpactFeedbackGenerator.FeedbackStyle(rawValue: sender.selectedSegmentIndex) ?? .light)
                vibrationGenerator.prepare()
                vibrationGenerator.impactOccurred()
            }
        }
        selectedWidgetView.setVibration(style: sender.selectedSegmentIndex)
        
        if bulkEditEnabled, selectedWidgetView.isFolder {
            let folder = selectedWidgetView
            for sequence in folder.sequenceSet {
                OnScreenWidgetView.mapping[sequence]?.setVibration(style: sender.selectedSegmentIndex)
            }
        }
        
        if let selectedControllerLayer, controllerLayerSelected {
            OnScreenControls.layerVibrationStyleDic()?.setObject(NSNumber(value: sender.selectedSegmentIndex), forKey: (selectedControllerLayer.name ?? "") as NSString)
        }
    }

    @objc private func sensitivityXSliderMoved(_ sender: UISlider) {
        let key = selectedWidget?.hasSensitivityY == true ? "SensitivityX: %.2f" : "Sensitivity: %.2f"
        sensitivityXLabel.text = LocalizationHelper.localizedString(forKey: key, sender.value)
        sensitivityYLabel.text = LocalizationHelper.localizedString(forKey: "SensitivityY: %.2f", sender.value)
        sensitivityYSlider.value = sender.value
        selectedWidget?.sensitivityFactorX = CGFloat(sender.value)
        selectedWidget?.sensitivityFactorY = CGFloat(sender.value)
    }

    @objc private func sensitivityYSliderMoved(_ sender: UISlider) {
        sensitivityYLabel.text = LocalizationHelper.localizedString(forKey: "SensitivityY: %.2f", sender.value)
        selectedWidget?.sensitivityFactorY = CGFloat(sender.value)
    }

    @objc private func walkModeThresholdSliderMoved(_ sender: UISlider) {
        walkModeThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Walkmode threshold: %.0f   ", sender.value)
        if let selectedWidget, widgetViewSelected {
            selectedWidget.dWheelWalkModeThreshold = CGFloat(sender.value)
            guard let onScreenControls = OnScreenControls.shared() else { return }
            if selectedWidget.touchPadString == "LSWHEEL" {
                onScreenControls.sendLeftStickTouchPadEvent(0, CGFloat(sender.value))
            }
            if selectedWidget.touchPadString == "RSWHEEL" {
                onScreenControls.sendRightStickTouchPadEvent(0, CGFloat(sender.value))
            }
        }
    }

    @objc private func minStickOffsetSliderMoved(_ sender: UISlider) {
        minStickOffsetLabel.text = LocalizationHelper.localizedString(forKey: "Minimum offset: %.0f", sender.value)
        if let selectedWidget, widgetViewSelected {
            selectedWidget.minStickOffset = CGFloat(sender.value)
            guard let onScreenControls = OnScreenControls.shared() else { return }
            if selectedWidget.touchPadString == "LSPAD"
                || selectedWidget.touchPadString == "LSVPAD"
                || selectedWidget.touchPadString == "LSWHEEL" {
                onScreenControls.sendLeftStickTouchPadEvent(CGFloat(sender.value), 0)
            }
            if selectedWidget.touchPadString == "RSPAD"
                || selectedWidget.touchPadString == "RSVPAD"
                || selectedWidget.touchPadString == "RSWHEEL" {
                onScreenControls.sendRightStickTouchPadEvent(CGFloat(sender.value), 0)
            }
        }
    }

    @objc private func slideThresholdSliderMoved(_ sender: UISlider) {
        slideThresholdLabel.text = LocalizationHelper.localizedString(forKey: "Slide threshold: %.1f   ", sender.value)
        selectedWidget?.slideThreshold = CGFloat(sender.value)
    }
    
    @objc private func sprintKeyActionChanged(_ sender: UISegmentedControl) {
        selectedWidget?.sprintKeyActionType = OnScreenWidgetView.WalkSprintKeyActionType(rawValue: UInt8(sender.selectedSegmentIndex)) ?? .hold
    }

    @objc private func sprintKeyThresholdSliderMoved(_ sender: UISlider) {
        sprintKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: " Slide threshold: %0.2f  ", sender.value)
        autoFitLabel(sprintKeyThresholdLabel)

        guard OnScreenWidgetView.editMode, let selectedWidget, widgetViewSelected else { return }

        if sender.value < walkKeyThresholdSlider.value {
            walkKeyThresholdSlider.value = sender.value
            walkKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: " Slide threshold: %0.2f  ", walkKeyThresholdSlider.value)
            autoFitLabel(walkKeyThresholdLabel)
        }

        selectedWidget.sprintKeyThreshold = CGFloat(sender.value)
        selectedWidget.walkKeyThreshold = CGFloat(walkKeyThresholdSlider.value)
        selectedWidget.updateMovementThresholdPreview()
    }
    
    @objc private func walkKeyActionChanged(_ sender: UISegmentedControl) {
        selectedWidget?.walkKeyActionType = OnScreenWidgetView.WalkSprintKeyActionType(rawValue: UInt8(sender.selectedSegmentIndex)) ?? .hold
    }

    @objc private func walkKeyThresholdSliderMoved(_ sender: UISlider) {
        if sender.value > sprintKeyThresholdSlider.value {
            sender.value = sprintKeyThresholdSlider.value
        }

        walkKeyThresholdLabel.text = LocalizationHelper.localizedString(forKey: " Slide threshold: %0.2f  ", sender.value)
        autoFitLabel(walkKeyThresholdLabel)

        guard OnScreenWidgetView.editMode, let selectedWidget, widgetViewSelected else { return }

        selectedWidget.walkKeyThreshold = CGFloat(sender.value)
        selectedWidget.updateMovementThresholdPreview()
    }

    @objc private func yawFactorSliderMoved(_ sender: UISlider) {
        yawFactorLabel.text = LocalizationHelper.localizedString(forKey: "Yaw factor: %.2f", sender.value)
        pitchFactorLabel.text = LocalizationHelper.localizedString(forKey: "Pitch factor: %.2f", sender.value)
        pitchFactorSlider.value = sender.value
        selectedWidget?.yawFactor = CGFloat(sender.value)
        selectedWidget?.pitchFactor = CGFloat(sender.value)
    }

    @objc private func pitchFactorSliderMoved(_ sender: UISlider) {
        pitchFactorLabel.text = LocalizationHelper.localizedString(forKey: "Pitch factor: %.2f", sender.value)
        selectedWidget?.pitchFactor = CGFloat(sender.value)
    }

    @objc private func rollFactorSliderMoved(_ sender: UISlider) {
        rollFactorLabel.text = LocalizationHelper.localizedString(forKey: "Roll factor: %.2f", sender.value)
        selectedWidget?.rollFactor = CGFloat(sender.value)
    }

    @objc private func decelerationRateSliderMoved(_ sender: UISlider) {
        if let selectedWidget {
            switch decelerationRateSliderMode {
            case .decelerationRateX: selectedWidget.decelerationRateX = CGFloat(sender.value)
            case .decelerationRateY: selectedWidget.decelerationRateY = CGFloat(sender.value)
            }
        }
        loadDecelerationRates()
    }

    @objc private func anchorModeChanged(_ sender: UISegmentedControl) {
        if let selectedWidget {
            selectedWidget.touchPointAnchored = sender.selectedSegmentIndex == 1
            sender.selectedSegmentIndex = selectedWidget.touchPointAnchored ? 1 : 0
            
            if selectedWidget.isDisplacementBasedStickPad {
                componentSizeStack.isHidden = sender.selectedSegmentIndex != 0
                stickIndicatorOffsetStack.isHidden = sender.selectedSegmentIndex != 1
                stickIndicatorOffsetSlider.value = Float(selectedWidget.stickIndicatorOffset)
                self.stickIndicatorOffsetSliderMoved(stickIndicatorOffsetSlider)
            }
            
            if selectedWidget.isDirectionPad {
                sensitivityXSlider.value = sender.selectedSegmentIndex == 0 ? 0.0 : 6.5
                sensitivityXSliderMoved(sensitivityXSlider)
            }
            
            autoFitStack(self.widgetPanelStack)
        }
    }

    @objc private func stickIndicatorOffsetSliderMoved(_ sender: UISlider) {
        stickIndicatorOffsetLabel.text = LocalizationHelper.localizedString(forKey: "Indicator offset: %.0f", sender.value)
        if let selectedWidget {
            selectedWidget.stickIndicatorOffset = CGFloat(sender.value)
        }
    }

    private func widgetPanelTouched(_ touch: UITouch) -> Bool {
        let point = touch.location(in: widgetPanelStack)
        return widgetPanelStack.hitTest(point, with: nil) != nil
    }
    
    private func bulkEditButtonTouched(_ touch: UITouch) -> Bool {
        let point = touch.location(in: bulkEditButton)
        return bulkEditButton.bounds.contains(point)
    }

    private func handleWidgetPanelMove(_ touch: UITouch) {
        guard widgetPanelMovedByTouch else { return }
        let currentLocation = touch.location(in: view)
        let offsetX = currentLocation.x - latestTouchLocation.x
        let offsetY = currentLocation.y - latestTouchLocation.y
        widgetPanelStack.center = CGPoint(x: widgetPanelStack.center.x + offsetX, y: widgetPanelStack.center.y + offsetY)
        latestTouchLocation = currentLocation
        widgetPanelStoredCenter = widgetPanelStack.center
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard presentationMode.allowsEditingGesturesAndSnapping else { return }
        guard activeArrangementSession == nil else { return }
        beginOnboardingWidgetDrag(touches)
        let liveTouchCount = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if liveTouchCount > 1 || OnScreenWidgetView.editorPinchInProgress {
            cancelPendingLongPress()
            cancelActiveGroupInteractions()
            layoutOSC.cancelDrag()
            blankTapStartLocation = nil
            return
        }
        if let touch = touches.first {
            let loc = touch.location(in: view)
            if !quickActionBar.isHidden, quickActionBar.frame.contains(loc) {
                blankTapStartLocation = nil
                return
            }
            if !groupActionBar.isHidden, groupActionBar.frame.contains(loc) {
                blankTapStartLocation = nil
                return
            }
            widgetPanelMovedByTouch = !widgetPanelStack.isHidden && widgetPanelTouched(touch)
            if widgetPanelMovedByTouch {
                latestTouchLocation = loc
                blankTapStartLocation = nil
                return
            }
            if bulkEditButtonTouched(touch), selectedWidget?.isFolder == true, selectedWidget?.folded == true {
                self.popBulkEditTip()
            }
            if !toolbarRootView.isHidden, toolbarRootView.convert(toolbarRootView.bounds, to: view).contains(loc) {
                blankTapStartLocation = nil
                return
            }

            if selectionController.isMultiSelectMode {
                let hits = selectionController.hitTestTargets(at: loc, in: view, layoutOSC: layoutOSC)
                if let topHit = hits.first {
                    if case .legacyLayer(let layer) = topHit,
                       selectionController.selectedTargets.contains(topHit),
                       selectionController.selectedTargets.count >= 2 {
                        beginGroupDragSession(
                            anchorTarget: .legacyLayer(layer),
                            touchLocation: loc,
                            targets: selectionController.selectedTargets
                        )
                        blankTapStartLocation = nil
                        return
                    }
                    blankTapStartLocation = loc
                    blankTapMoved = false
                    return
                } else {
                    // Blank canvas drag in Multi-Select mode performs marquee box selection.
                    marqueeStartPoint = loc
                    marqueeCurrentRect = nil
                    marqueeBaseSelection = selectionController.selectedTargets
                    blankTapStartLocation = loc
                    blankTapMoved = false
                    return
                }
            }

            blankTapStartLocation = loc
            blankTapMoved = false
        }
        if let event {
            let bridgedTouches = Set(touches.map { AnyHashable($0) })
            layoutOSC.touchesBegan(bridgedTouches, with: event)
            if let draggedLayer = layoutOSC.layerBeingDragged {
                let legacyTarget = EditorSelectionTarget.legacyLayer(draggedLayer)
                if let groupTargets = eligibleGroupDragTargets(for: legacyTarget),
                   let touch = touches.first {
                    layoutOSC.cancelDrag()
                    beginGroupDragSession(
                        anchorTarget: legacyTarget,
                        touchLocation: touch.location(in: view),
                        targets: groupTargets
                    )
                    blankTapStartLocation = nil
                    return
                }
                layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "moveLegacy"))
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard presentationMode.allowsEditingGesturesAndSnapping else { return }
        guard activeArrangementSession == nil else { return }
        let liveTouchCount = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if liveTouchCount > 1 || OnScreenWidgetView.editorPinchInProgress {
            cancelPendingLongPress()
            cancelActiveGroupInteractions()
            layoutOSC.cancelDrag()
            return
        }
        if let touch = touches.first {
            if let start = marqueeStartPoint {
                let loc = touch.location(in: view)
                if hypot(loc.x - start.x, loc.y - start.y) > 6 {
                    blankTapMoved = true
                    cancelPendingLongPress()
                    let rect = CGRect(
                        x: min(start.x, loc.x),
                        y: min(start.y, loc.y),
                        width: abs(loc.x - start.x),
                        height: abs(loc.y - start.y)
                    )
                    marqueeCurrentRect = rect
                    let hits = selectionController.targetsIntersecting(rect, in: view, layoutOSC: layoutOSC)
                    selectionController.setMultiSelection(marqueeBaseSelection + hits)
                    refreshSelectionOverlay()
                    refreshGroupActionBar()
                }
                return
            }

            if var session = activeGroupDragSession, case .legacyLayer = session.anchorTarget {
                let loc = touch.location(in: view)
                let rawDx = loc.x - session.initialTouchLocation.x
                let rawDy = loc.y - session.initialTouchLocation.y
                if !session.didMove && hypot(rawDx, rawDy) < 3.0 {
                    return
                }
                if !session.didMove {
                    session.didMove = true
                    cancelPendingLongPress()
                    quickActionBar.hide(animated: false)
                    GridSnapRuntimeCoordinator.shared.beginDragSession()
                    layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "moveGroup"))
                }
                let canvas = effectiveEditorCanvasBounds
                layoutOSC.canvasBounds = canvas
                let groupMembers = Set(session.memberInitialCenters.map(\.target))
                let peers = snapPeerRects(excluding: groupMembers)
                let initialGroupCenter = CGPoint(x: session.initialGroupBounds.midX, y: session.initialGroupBounds.midY)
                let proposedGroupCenter = CGPoint(x: initialGroupCenter.x + rawDx, y: initialGroupCenter.y + rawDy)
                let snappedGroupCenter = GridSnapRuntimeCoordinator.shared.snapDraggedWidget(
                    proposedCenter: proposedGroupCenter,
                    widgetSize: session.initialGroupBounds.size,
                    canvasBounds: canvas,
                    peerRects: peers
                )
                let snappedDelta = CGVector(
                    dx: snappedGroupCenter.x - initialGroupCenter.x,
                    dy: snappedGroupCenter.y - initialGroupCenter.y
                )
                let delta = clampedGroupDragDelta(snappedDelta, for: session)
                applyGroupDragDelta(delta, session: session, skipAnchor: false)
                activeGroupDragSession = session

                let finalGroupCenter = CGPoint(
                    x: initialGroupCenter.x + delta.dx,
                    y: initialGroupCenter.y + delta.dy
                )
                let coordinator = GridSnapRuntimeCoordinator.shared
                layoutOSC.showGuidelines(
                    atCenter: finalGroupCenter,
                    verticalGuideX: coordinator.lastVerticalGuideX,
                    horizontalGuideY: coordinator.lastHorizontalGuideY,
                    verticalIsSmart: coordinator.lastVerticalIsSmart,
                    horizontalIsSmart: coordinator.lastHorizontalIsSmart
                )
                refreshSelectionOverlay()
                repositionGroupActionBar()
                return
            }

            handleWidgetPanelMove(touch)
            if let start = blankTapStartLocation {
                let loc = touch.location(in: view)
                if hypot(loc.x - start.x, loc.y - start.y) > 4 {
                    blankTapMoved = true
                    cancelPendingLongPress()
                    quickActionBar.hide(animated: false)
                }
            }
        }
        if let event, !widgetPanelMovedByTouch, !selectionController.isMultiSelectMode {
            let bridgedTouches = Set(touches.map { AnyHashable($0) })
            layoutOSC.touchesMoved(bridgedTouches, with: event)
            if layoutOSC.legacyLayerDidMove {
                cancelPendingLongPress()
                quickActionBar.hide(animated: false)
                refreshSelectionOverlay()
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard presentationMode.allowsEditingGesturesAndSnapping else { return }
        guard activeArrangementSession == nil else { return }
        endOnboardingWidgetDrag(touches)
        widgetPanelStack.isUserInteractionEnabled = true

        if marqueeStartPoint != nil {
            let wasMarqueeDrag = marqueeCurrentRect != nil
            marqueeStartPoint = nil
            marqueeCurrentRect = nil
            marqueeBaseSelection = []
            blankTapStartLocation = nil
            blankTapMoved = false
            refreshSelectionOverlay()
            refreshGroupActionBar()
            if wasMarqueeDrag {
                AppLogger.shared.debug(
                    .layoutSelection,
                    event: "layout.multiselect.marquee_completed",
                    "Completed marquee box selection",
                    fields: ["selected_count": .int(Int64(selectionController.selectedTargets.count))]
                )
            }
            return
        }

        if let session = activeGroupDragSession, case .legacyLayer = session.anchorTarget {
            activeGroupDragSession = nil
            GridSnapRuntimeCoordinator.shared.endDragSession()
            layoutOSC.hideGuidelines()
            if session.didMove {
                if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "moveGroup")) {
                    hasSavedSinceLastWidgetReload = false
                }
                updateUndoButtonState()
                refreshSelectionOverlay()
                refreshGroupActionBar()
            } else {
                layoutUndoManager.cancelContinuousEdit()
                if let touch = touches.first, !OnScreenWidgetView.editorLongPressActive {
                    handleEditorTap(at: session.initialTouchLocation, timestamp: touch.timestamp)
                }
            }
            blankTapStartLocation = nil
            blankTapMoved = false
            widgetPanelMovedByTouch = false
            return
        }

        let legacyMoved = layoutOSC.legacyLayerDidMove
        if let event, !selectionController.isMultiSelectMode {
            let bridgedTouches = Set(touches.map { AnyHashable($0) })
            layoutOSC.touchesEnded(bridgedTouches, with: event)
        }
        if legacyMoved {
            if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "moveLegacy")) {
                hasSavedSinceLastWidgetReload = false
            }
            updateUndoButtonState()
            refreshSelectionOverlay()
            refreshGroupActionBar()
        } else {
            layoutUndoManager.cancelContinuousEdit()
            if !widgetPanelMovedByTouch,
               !blankTapMoved,
               !OnScreenWidgetView.editorPinchInProgress,
               !OnScreenWidgetView.editorLongPressActive,
               let startLoc = blankTapStartLocation,
               let touch = touches.first {
                // Only handle taps that were NOT already handled by OnScreenWidgetView
                if !(touch.view is OnScreenWidgetView) {
                    handleEditorTap(at: startLoc, timestamp: touch.timestamp)
                }
            }
        }
        blankTapStartLocation = nil
        blankTapMoved = false
        widgetPanelMovedByTouch = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endOnboardingWidgetDrag(touches)
        cancelActiveGroupInteractions()
        if let event {
            let bridgedTouches = Set(touches.map { AnyHashable($0) })
            layoutOSC.touchesCancelled(bridgedTouches, with: event)
        }
        layoutUndoManager.cancelContinuousEdit()
        blankTapStartLocation = nil
        blankTapMoved = false
        widgetPanelMovedByTouch = false
    }

    // MARK: - Phase 3: Long-Press Lock & Continuous Auto-Tap Config Controls

    private func setupActivationConfigStackIfNeeded() {
        guard activationConfigStack == nil else { return }

        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 6
        container.isHidden = true

        func makeToggleRow(_ title: String, toggle: UISwitch, action: Selector) -> UIStackView {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 14, weight: .medium)
            label.textColor = .white
            toggle.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            toggle.addTarget(self, action: action, for: .valueChanged)
            row.addArrangedSubview(label)
            row.addArrangedSubview(UIView())
            row.addArrangedSubview(toggle)
            return row
        }

        func makeSliderRow(label: UILabel, slider: UISlider, min: Float, max: Float, action: Selector) -> UIStackView {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            label.textColor = .white
            label.setContentHuggingPriority(.required, for: .horizontal)
            slider.minimumValue = min
            slider.maximumValue = max
            slider.tintColor = .systemTeal
            slider.addTarget(self, action: #selector(panelSliderDidBeginEditing(_:)), for: .touchDown)
            slider.addTarget(self, action: action, for: .valueChanged)
            slider.addTarget(self, action: #selector(panelSliderDidEndEditing(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
            row.addArrangedSubview(label)
            row.addArrangedSubview(slider)
            return row
        }

        container.addArrangedSubview(makeToggleRow(
            LocalizationHelper.localizedString(forKey: "Allow Long-Press Lock"),
            toggle: longPressLockSwitch,
            action: #selector(longPressLockSwitchChanged(_:))
        ))
        container.addArrangedSubview(makeToggleRow(
            LocalizationHelper.localizedString(forKey: "Allow Continuous Auto-Tap"),
            toggle: continuousAutoTapSwitch,
            action: #selector(continuousAutoTapSwitchChanged(_:))
        ))
        container.addArrangedSubview(makeToggleRow(
            LocalizationHelper.localizedString(forKey: "Hold Target to Trigger (Release Stops)"),
            toggle: holdTargetToTriggerSwitch,
            action: #selector(holdTargetToTriggerSwitchChanged(_:))
        ))
        container.addArrangedSubview(makeSliderRow(
            label: longPressDurationLabel,
            slider: longPressDurationSlider,
            min: 200,
            max: 1500,
            action: #selector(longPressDurationSliderChanged(_:))
        ))
        container.addArrangedSubview(makeSliderRow(
            label: continuousIntervalLabel,
            slider: continuousIntervalSlider,
            min: 50,
            max: 1000,
            action: #selector(continuousIntervalSliderChanged(_:))
        ))
        container.addArrangedSubview(makeSliderRow(
            label: continuousHoldLabel,
            slider: continuousHoldSlider,
            min: 10,
            max: 300,
            action: #selector(continuousHoldSliderChanged(_:))
        ))

        let repeatsRow = UIStackView()
        repeatsRow.axis = .horizontal
        repeatsRow.alignment = .center
        repeatsRow.spacing = 8
        let repeatsTitle = UILabel()
        repeatsTitle.text = LocalizationHelper.localizedString(forKey: "Continuous Tap Count")
        repeatsTitle.font = .systemFont(ofSize: 13)
        repeatsTitle.textColor = .white
        continuousRepeatsField.borderStyle = .roundedRect
        continuousRepeatsField.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        continuousRepeatsField.textColor = .white
        continuousRepeatsField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        continuousRepeatsField.textAlignment = .center
        continuousRepeatsField.keyboardType = .numbersAndPunctuation
        continuousRepeatsField.delegate = self
        continuousRepeatsField.widthAnchor.constraint(equalToConstant: 72).isActive = true
        repeatsRow.addArrangedSubview(repeatsTitle)
        repeatsRow.addArrangedSubview(UIView())
        repeatsRow.addArrangedSubview(continuousRepeatsField)
        container.addArrangedSubview(repeatsRow)

        if let autoTapIndex = widgetPanelStack.arrangedSubviews.firstIndex(of: autoTapStack) {
            widgetPanelStack.insertArrangedSubview(container, at: autoTapIndex + 1)
        } else {
            widgetPanelStack.addArrangedSubview(container)
        }
        if isIPhone() {
            container.transform = CGAffineTransform(scaleX: 0.83, y: 0.83)
        }
        activationConfigStack = container
    }

    private func refreshActivationConfigSection(for widgetView: OnScreenWidgetView) {
        guard let container = activationConfigStack else { return }
        let eligible = widgetView.supportsLongPressActivation && !bulkEditEnabled
        container.isHidden = !eligible
        guard eligible else { return }

        longPressLockSwitch.isOn = widgetView.longPressLockEnabled
        continuousAutoTapSwitch.isOn = widgetView.continuousAutoTapEnabled
        holdTargetToTriggerSwitch.isOn = widgetView.holdTargetToTrigger

        let triggerMs = Float(max(200, min(1500, widgetView.longPressTriggerDurationMs)))
        longPressDurationSlider.value = triggerMs
        longPressDurationLabel.text = LocalizationHelper.localizedString(forKey: "Hold Trigger: %dms", Int(triggerMs))

        let intervalMs = Float(max(50, min(1000, widgetView.continuousAutoTapIntervalMs)))
        continuousIntervalSlider.value = intervalMs
        continuousIntervalLabel.text = LocalizationHelper.localizedString(forKey: "Tap Interval: %dms", Int(intervalMs))

        let maxHold = max(10, Int(intervalMs) - 10)
        let holdMs = Float(max(10, min(maxHold, Int(widgetView.continuousAutoTapHoldDurationMs))))
        continuousHoldSlider.maximumValue = Float(min(300, maxHold))
        continuousHoldSlider.value = holdMs
        continuousHoldLabel.text = LocalizationHelper.localizedString(forKey: "Tap Hold: %dms", Int(holdMs))

        continuousRepeatsField.text = widgetView.continuousAutoTapRepeatCount == 0 ? "∞" : "\(widgetView.continuousAutoTapRepeatCount)"
    }

    @objc private func longPressLockSwitchChanged(_ sender: UISwitch) {
        guard let selectedWidget else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "toggleLongPressLock"))
        selectedWidget.longPressLockEnabled = sender.isOn
        updateUndoButtonState()
    }

    @objc private func continuousAutoTapSwitchChanged(_ sender: UISwitch) {
        guard let selectedWidget else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "toggleContinuousAutoTap"))
        selectedWidget.continuousAutoTapEnabled = sender.isOn
        updateUndoButtonState()
    }

    @objc private func holdTargetToTriggerSwitchChanged(_ sender: UISwitch) {
        guard let selectedWidget else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "toggleHoldTargetToTrigger"))
        selectedWidget.holdTargetToTrigger = sender.isOn
        updateUndoButtonState()
    }

    @objc private func longPressDurationSliderChanged(_ sender: UISlider) {
        guard let selectedWidget else { return }
        let ms = UInt16((sender.value / 10).rounded() * 10)
        selectedWidget.longPressTriggerDurationMs = max(200, min(1500, ms))
        longPressDurationLabel.text = LocalizationHelper.localizedString(forKey: "Hold Trigger: %dms", Int(selectedWidget.longPressTriggerDurationMs))
    }

    @objc private func continuousIntervalSliderChanged(_ sender: UISlider) {
        guard let selectedWidget else { return }
        let ms = UInt16((sender.value / 5).rounded() * 5)
        selectedWidget.continuousAutoTapIntervalMs = max(50, min(1000, ms))
        continuousIntervalLabel.text = LocalizationHelper.localizedString(forKey: "Tap Interval: %dms", Int(selectedWidget.continuousAutoTapIntervalMs))
        let maxHold = UInt16(max(10, Int(selectedWidget.continuousAutoTapIntervalMs) - 10))
        continuousHoldSlider.maximumValue = Float(min(300, Int(maxHold)))
        if selectedWidget.continuousAutoTapHoldDurationMs > maxHold {
            selectedWidget.continuousAutoTapHoldDurationMs = maxHold
            continuousHoldSlider.value = Float(maxHold)
            continuousHoldLabel.text = LocalizationHelper.localizedString(forKey: "Tap Hold: %dms", Int(maxHold))
        }
    }

    @objc private func continuousHoldSliderChanged(_ sender: UISlider) {
        guard let selectedWidget else { return }
        let maxHold = UInt16(max(10, Int(selectedWidget.continuousAutoTapIntervalMs) - 10))
        let ms = UInt16((sender.value / 5).rounded() * 5)
        selectedWidget.continuousAutoTapHoldDurationMs = max(10, min(maxHold, ms))
        continuousHoldLabel.text = LocalizationHelper.localizedString(forKey: "Tap Hold: %dms", Int(selectedWidget.continuousAutoTapHoldDurationMs))
    }

    // MARK: - Phase 2: Selection, Pinch Resize, Long-Press Quick Bar & Unified Undo

    private func setupPhase2EditorInteractions() {
        selectionOverlayView.frame = view.bounds
        selectionOverlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(selectionOverlayView, belowSubview: widgetPanelStack)

        quickActionBar.delegate = self
        view.addSubview(quickActionBar)

        groupActionBar.delegate = self
        view.addSubview(groupActionBar)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleEditorPinch(_:)))
        pinch.cancelsTouchesInView = true
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        editorPinchRecognizer = pinch

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleEditorLongPress(_:)))
        longPress.minimumPressDuration = 0.48
        longPress.allowableMovement = 10
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        editorLongPressRecognizer = longPress
    }

    private func cancelPendingLongPress() {
        guard let longPress = editorLongPressRecognizer else { return }
        if longPress.state == .possible || longPress.state == .began || longPress.state == .changed {
            longPress.isEnabled = false
            longPress.isEnabled = true
        }
    }

    private func wirePanelSliderUndoHandlersIfNeeded() {
        guard !slidersUndoWired else { return }
        slidersUndoWired = true
        let sliders: [UISlider?] = [
            widgetSizeSlider, widgetHeightSlider, widgetBorderWidthSlider, widgetAlphaSlider,
            stickIndicatorOffsetSlider, sensitivityXSlider, sensitivityYSlider,
            yawFactorSlider, pitchFactorSlider, rollFactorSlider,
            decelerationRateSlider, slideThresholdSlider, minStickOffsetSlider,
            componentSizeSlider, walkModeThresholdSlider,
            bulkWidthSlider, bulkHeightSlider, bulkAlphaSlider, bulkBorderWidthSlider,
            bulkLabelAlphaSlider, bulkBorderAlphaSlider, bulkHighlightAlphaSlider, bulkHighlightSizeSlider,
            autoDockTimerSlider, dockedAlphaSlider, sprintKeyThresholdSlider, walkKeyThresholdSlider,
        ]
        for slider in sliders.compactMap({ $0 }) {
            slider.addTarget(self, action: #selector(panelSliderDidBeginEditing(_:)), for: .touchDown)
            slider.addTarget(self, action: #selector(panelSliderDidEndEditing(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        let segmentedControls: [UISegmentedControl?] = [
            anchorModeSelector, vibrationStyleSelector, mouseButtonDownSelector,
            buttonModeSelector, collectedWidgetsSelector, revealModeSelector,
            bulkMoveSelector, sprintKeySelector, walkKeySelector, animatedSelector,
        ]
        for seg in segmentedControls.compactMap({ $0 }) {
            seg.addTarget(self, action: #selector(panelDiscreteControlWillChange(_:)), for: .touchDown)
        }
    }

    @objc private func panelSliderDidBeginEditing(_ sender: UISlider) {
        layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "sliderEdit"))
    }

    @objc private func panelSliderDidEndEditing(_ sender: UISlider) {
        layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "sliderEdit"))
        updateUndoButtonState()
        refreshSelectionOverlay()
        refreshQuickActionBarIfVisible()
    }

    @objc private func panelDiscreteControlWillChange(_ sender: UISegmentedControl) {
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "configToggle"))
        updateUndoButtonState()
    }

    private func updateUndoButtonState() {
        undoButton?.alpha = layoutUndoManager.canUndo ? 1.0 : 0.3
        refreshQuickActionBarIfVisible()
    }

    private func allCurrentEditorWidgets() -> [OnScreenWidgetView] {
        view.subviews.compactMap { $0 as? OnScreenWidgetView }
    }

    private func refreshSelectionOverlay() {
        guard isViewLoaded else { return }
        guard presentationMode.allowsEditingChrome else {
            selectionOverlayView.isHidden = true
            quickActionBar.hide(animated: false)
            groupActionBar.isHidden = true
            return
        }
        selectionOverlayView.isHidden = false
        selectionOverlayView.frame = view.bounds
        view.insertSubview(selectionOverlayView, belowSubview: widgetPanelStack)
        view.bringSubviewToFront(toolbarRootView)
        if !groupActionBar.isHidden {
            view.bringSubviewToFront(groupActionBar)
        }
        if !quickActionBar.isHidden {
            view.bringSubviewToFront(quickActionBar)
        }
        if let panel = activeArrangementSession?.panel {
            view.bringSubviewToFront(panel)
        }
        let badge: String? = {
            if let groupID = selectionController.activeGroupID, !selectionController.isMultiSelectMode {
                let count = selectionController.selectedTargets.filter { $0.isVisible(in: view) }.count
                if count >= 2 {
                    return LocalizationHelper.localizedString(forKey: "Group · %d", count)
                }
            }
            if selectionController.isMultiSelectMode {
                let count = selectionController.selectedTargets.filter { $0.isVisible(in: view) }.count
                if count > 0 {
                    return LocalizationHelper.localizedString(forKey: "%d selected", count)
                }
                return nil
            }
            guard let decision = selectionController.lastCycleDecision,
                  decision.candidateCount > 1,
                  let idx = decision.selectedIndex else {
                return nil
            }
            return "\(idx + 1)/\(decision.candidateCount)"
        }()
        selectionOverlayView.update(
            selectedTarget: selectionController.selectedTarget,
            selectedTargets: selectionController.selectedTargets,
            activeGroupID: selectionController.activeGroupID,
            isMultiSelectMode: selectionController.isMultiSelectMode,
            marqueeRect: marqueeCurrentRect,
            allWidgets: allCurrentEditorWidgets(),
            in: view,
            overlapBadgeText: badge
        )
    }

    private func refreshQuickActionBarIfVisible() {
        guard !quickActionBar.isHidden else { return }
        switch selectionController.selectedTarget {
        case .widget(let w):
            quickActionBar.configure(canUndo: layoutUndoManager.canUndo, currentAlpha: w.originalBackgroundAlpha, minAlpha: -1.0, maxAlpha: 1.0)
            quickActionBar.reposition(near: w.convert(w.bounds, to: view), in: view)
        case .legacyLayer(let layer):
            let opacity = layoutOSC.getControllerLayerOpacity(layer)
            quickActionBar.configure(canUndo: layoutUndoManager.canUndo, currentAlpha: opacity, minAlpha: 0.0, maxAlpha: 1.0)
            quickActionBar.reposition(near: layer.convert(layer.bounds, to: view.layer), in: view)
        case .none:
            quickActionBar.hide(animated: false)
        }
    }

    private func applySelectionTarget(
        _ target: EditorSelectionTarget,
        openDetailPanel: Bool,
        focusedFromGroupID: String? = nil
    ) {
        let resolvedGroupFocus: String? = {
            if let focusedFromGroupID { return focusedFromGroupID }
            if target != .none,
               let gid = target.layoutGroupID,
               visibleGroupMembers(forGroupID: gid).count >= 2 {
                return gid
            }
            return nil
        }()
        selectionController.select(target, resetCycle: false, focusedFromGroupID: resolvedGroupFocus)
        switch target {
        case .widget(let widgetView):
            selectedWidget = widgetView
            selectedControllerLayer = nil
            widgetViewSelected = true
            controllerLayerSelected = false
            if bulkEditEnabled {
                bulkEditButtonTapped(bulkEditButton)
            } else {
                refreshPanelForSelectedWidget(widgetView)
            }
            detailPanelExplicitlyOpen = openDetailPanel
            widgetPanelStack.isHidden = !(openDetailPanel || layoutEditorOnboardingActive)
            if widgetView === onboardingFolderWidget {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.folderSelected)
            }
            if widgetView === onboardingImportFolderWidget {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.importFolderSelected)
            }
            if widgetView === onboardingCreatedWidget {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.createdWidgetSelected)
            }
            if widgetView === onboardingStorageFolder {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.storedFolderSelected)
            }
            if widgetView === onboardingFolderWidget, let folder = onboardingStorageFolder,
               folder.folded, onboardingCreatedWidget?.parentSequence == folder.sequence {
                layoutEditorOnboarding?.layoutEditorOnboardingDidPerform(.rootFolderSelected)
            }
        case .legacyLayer(let layer):
            selectedWidget = nil
            selectedControllerLayer = layer
            widgetViewSelected = false
            controllerLayerSelected = true
            populateDetailPanelForLegacyLayer(layer)
            detailPanelExplicitlyOpen = openDetailPanel
            widgetPanelStack.isHidden = !openDetailPanel
        case .none:
            selectedWidget = nil
            selectedControllerLayer = nil
            widgetViewSelected = false
            controllerLayerSelected = false
            detailPanelExplicitlyOpen = false
            quickActionBar.hide(animated: true)
            if !layoutEditorOnboardingActive {
                widgetPanelStack.isHidden = true
            }
            layoutOSC.hideGuidelines()
        }
        refreshSelectionOverlay()
        refreshGroupActionBar()
        updateUndoButtonState()
    }

    private func handleEditorTap(at point: CGPoint, timestamp: TimeInterval) {
        guard activeArrangementSession == nil else { return }

        if selectionController.isMultiSelectMode {
            let hits = selectionController.hitTestTargets(at: point, in: view, layoutOSC: layoutOSC)
            if let top = hits.first {
                let added = selectionController.toggleMultiSelection(top)
                AppLogger.shared.debug(
                    .layoutSelection,
                    event: "layout.multiselect.toggled",
                    "Toggled item in layout multi-selection",
                    fields: [
                        "target_id": .string(top.identifier ?? "none"),
                        "added": .bool(added),
                        "selected_count": .int(Int64(selectionController.selectedTargets.count)),
                    ]
                )
                refreshSelectionOverlay()
                refreshGroupActionBar()
            }
            return
        }

        let previousGroupID = selectionController.activeGroupID
        let previousFocusedGroupID = selectionController.focusedSingleMemberGroupID

        let (target, decision) = selectionController.handleTap(
            at: point,
            timestamp: timestamp,
            in: view,
            layoutOSC: layoutOSC
        )
        if target == .none {
            applySelectionTarget(.none, openDetailPanel: false)
            return
        }
        if !quickActionBar.isHidden {
            quickActionBar.hide(animated: true)
        }

        if !layoutEditorOnboardingActive,
           !decision.didCycle,
           let gid = target.layoutGroupID,
           visibleGroupMembers(forGroupID: gid).count >= 2 {
            if previousGroupID == gid {
                // Tapping a member while its group is already selected drills into single-member editing.
                AppLogger.shared.debug(
                    .layoutSelection,
                    event: "layout.group.single_member_focused",
                    "Drilled down into single-member edit within group",
                    fields: [
                        "target_id": .string(target.identifier ?? "none"),
                    ]
                )
                applySelectionTarget(
                    target,
                    openDetailPanel: detailPanelExplicitlyOpen,
                    focusedFromGroupID: gid
                )
                return
            } else if previousFocusedGroupID == gid {
                // Already editing single members inside this group -> switch single focus to tapped member.
                applySelectionTarget(
                    target,
                    openDetailPanel: detailPanelExplicitlyOpen,
                    focusedFromGroupID: gid
                )
                return
            } else {
                // First tap on a grouped item selects the whole group.
                selectGroup(withID: gid)
                return
            }
        }

        // Single-tap / double-tap cycling ONLY selects & highlights; never auto-opens detail panel.
        applySelectionTarget(target, openDetailPanel: detailPanelExplicitlyOpen || layoutEditorOnboardingActive)
        if decision.didCycle {
            GridSnapHapticFeedback.shared.triggerIfNeeded(didEnterNewSnap: true, enabled: true)
        }
    }

    // MARK: OnScreenWidgetLayoutUpdateDelegate Phase 2 hooks

    @objc func activeEditWidgetForTouch(at point: CGPoint, hitWidget: OnScreenWidgetView) -> OnScreenWidgetView? {
        if activeArrangementSession != nil {
            return hitWidget
        }
        if selectionController.isMultiSelectMode || selectionController.activeGroupID != nil {
            return hitWidget
        }
        if case .widget(let currentSelected) = selectionController.selectedTarget,
           !currentSelected.isHidden,
           currentSelected.superview === view,
           currentSelected.bounds.contains(currentSelected.convert(point, from: view)) {
            return currentSelected
        }
        return hitWidget
    }

    @objc func widgetDidBeginEditDrag(_ widget: OnScreenWidgetView) {
        guard activeArrangementSession == nil else {
            widget.cancelEditInteraction()
            return
        }
        cancelPendingLongPress()
        quickActionBar.hide(animated: false)

        let widgetTarget = EditorSelectionTarget.widget(widget)
        if let groupTargets = eligibleGroupDragTargets(for: widgetTarget) {
            beginGroupDragSession(
                anchorTarget: widgetTarget,
                touchLocation: widget.storedCenter,
                targets: groupTargets
            )
            layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "moveGroup"))
            refreshSelectionOverlay()
            refreshGroupActionBar()
            return
        }

        if selectionController.isMultiSelectMode {
            // In Multi-Select mode, dragging an unselected widget should not clobber the active multi-selection.
            layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "move"))
            return
        }

        if selectionController.selectedTarget != widgetTarget {
            applySelectionTarget(widgetTarget, openDetailPanel: detailPanelExplicitlyOpen || layoutEditorOnboardingActive)
        }
        layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "move"))
    }

    @objc func widgetDidEndEditDrag(_ widget: OnScreenWidgetView, moved: Bool) {
        layoutOSC.hideGuidelines()
        if let session = activeGroupDragSession, session.anchorTarget == .widget(widget) {
            activeGroupDragSession = nil
            syncWidgetPositionConstraints(widget, center: widget.storedCenter)
            if moved {
                if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "moveGroup")) {
                    hasSavedSinceLastWidgetReload = false
                }
                updateUndoButtonState()
            } else {
                layoutUndoManager.cancelContinuousEdit()
            }
            refreshSelectionOverlay()
            refreshGroupActionBar()
            return
        }

        if moved {
            syncWidgetPositionConstraints(widget, center: widget.storedCenter)
            if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "move")) {
                hasSavedSinceLastWidgetReload = false
            }
            updateUndoButtonState()
        } else {
            layoutUndoManager.cancelContinuousEdit()
        }
        refreshSelectionOverlay()
        refreshGroupActionBar()
    }

    @objc func widgetDidTapWithoutDrag(_ widget: OnScreenWidgetView, at point: CGPoint, timestamp: TimeInterval) {
        handleEditorTap(at: point, timestamp: timestamp)
    }

    // MARK: Two-Finger Proportional Pinch Resize

    @objc private func handleEditorPinch(_ recognizer: UIPinchGestureRecognizer) {
        guard presentationMode.allowsEditingGesturesAndSnapping else { return }
        guard activeArrangementSession == nil else { return }
        switch recognizer.state {
        case .began:
            let multiTargets = selectionController.selectedTargets.filter { $0.isVisible(in: view) }
            if multiTargets.count >= 2 {
                OnScreenWidgetView.editorPinchInProgress = true
                cancelPendingLongPress()
                cancelActiveGroupInteractions()
                selectedWidget?.cancelEditInteraction()
                layoutOSC.cancelDrag()
                quickActionBar.hide(animated: false)
                layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "pinchResizeGroup"))
                activeMultiPinchSession = makeMultiPinchSession(for: multiTargets)
                return
            }

            guard selectionController.selectedTarget != .none else { return }
            OnScreenWidgetView.editorPinchInProgress = true
            cancelPendingLongPress()
            selectedWidget?.cancelEditInteraction()
            layoutOSC.cancelDrag()
            quickActionBar.hide(animated: false)
            GridSnapRuntimeCoordinator.shared.beginResizeSession()
            layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "pinchResize"))

            let minFactor = CGFloat(widgetSizeSlider.minimumValue)
            let maxFactor = CGFloat(widgetSizeSlider.maximumValue)

            switch selectionController.selectedTarget {
            case .widget(let w):
                let curSize = w.bounds.size
                guard curSize.width > 0, curSize.height > 0 else {
                    activePinchSession = nil
                    return
                }
                let baselines = w.effectiveBaselineSizes()
                let minSize = CGSize(width: baselines.width * minFactor, height: baselines.height * minFactor)
                let maxSize = CGSize(width: baselines.width * maxFactor, height: baselines.height * maxFactor)
                activePinchSession = PinchResizeSession(
                    initialSize: curSize,
                    initialCenter: w.storedCenter,
                    initialAspectRatio: curSize.width / curSize.height,
                    initialComponentFactor: w.denormalizedComponentSizeFactor,
                    initialLegacySizeFactor: 1.0,
                    minSize: minSize,
                    maxSize: maxSize
                )
            case .legacyLayer(let layer):
                let curSize = layer.bounds.size
                let curFactor = OnScreenControls.getControllerLayerSizeFactor(layer)
                guard curSize.width > 0, curSize.height > 0, curFactor > 0 else {
                    activePinchSession = nil
                    return
                }
                let unitW = curSize.width / curFactor
                let unitH = curSize.height / curFactor
                activePinchSession = PinchResizeSession(
                    initialSize: curSize,
                    initialCenter: layer.position,
                    initialAspectRatio: curSize.width / curSize.height,
                    initialComponentFactor: 1.0,
                    initialLegacySizeFactor: curFactor,
                    minSize: CGSize(width: unitW * minFactor, height: unitH * minFactor),
                    maxSize: CGSize(width: unitW * maxFactor, height: unitH * maxFactor)
                )
            case .none:
                activePinchSession = nil
            }

        case .changed:
            if let multiSession = activeMultiPinchSession {
                applyMultiPinchScale(recognizer.scale, session: multiSession)
                refreshSelectionOverlay()
                repositionGroupActionBar()
                return
            }

            guard let session = activePinchSession else { return }
            let scale = max(0.1, recognizer.scale)
            let proposed = CGSize(
                width: session.initialSize.width * scale,
                height: session.initialSize.height * scale
            )
            let snapped = GridSnapRuntimeCoordinator.shared.snapResizedSize(
                proposedSize: proposed,
                aspectRatio: session.initialAspectRatio,
                minSize: session.minSize,
                maxSize: session.maxSize,
                preserveAspectRatio: true
            )

            switch selectionController.selectedTarget {
            case .widget(let w):
                w.applyProportionalSize(snapped, preserveCenter: session.initialCenter)
                syncWidgetPositionConstraints(w, center: session.initialCenter)
                if w.hasComponent, session.initialSize.width > 0 {
                    let appliedScale = snapped.width / session.initialSize.width
                    let compMin = CGFloat(componentSizeSlider.minimumValue)
                    let compMax = CGFloat(componentSizeSlider.maximumValue)
                    w.componentSizeFactor = min(max(session.initialComponentFactor * appliedScale, compMin), compMax)
                }
                if !widgetPanelStack.isHidden {
                    widgetSizeSlider.value = Float(w.denormalizedWidthFactor)
                    widgetHeightSlider.value = Float(w.denormalizedHeightFactor)
                    widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", w.denormalizedWidthFactor)
                    widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", w.denormalizedHeightFactor)
                    if w.hasComponent {
                        componentSizeSlider.value = Float(w.denormalizedComponentSizeFactor)
                        componentSizeLabel.text = LocalizationHelper.localizedString(forKey: "Component size: %.2f   ", w.denormalizedComponentSizeFactor)
                    }
                }
            case .legacyLayer(let layer):
                guard session.initialSize.width > 0 else { return }
                let appliedScale = snapped.width / session.initialSize.width
                let newFactor = min(max(session.initialLegacySizeFactor * appliedScale, CGFloat(widgetSizeSlider.minimumValue)), CGFloat(widgetSizeSlider.maximumValue))
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layoutOSC.resizeControllerLayer(with: layer, and: newFactor)
                layer.position = session.initialCenter
                CATransaction.commit()
                if !widgetPanelStack.isHidden {
                    widgetSizeSlider.value = Float(newFactor)
                    widgetHeightSlider.value = Float(newFactor)
                    widgetSizeLabel.text = LocalizationHelper.localizedString(forKey: "Size: %.2f", newFactor)
                    widgetHeightLabel.text = LocalizationHelper.localizedString(forKey: "Height: %.2f", newFactor)
                }
            case .none:
                break
            }
            refreshSelectionOverlay()

        case .ended, .cancelled, .failed:
            if let multiSession = activeMultiPinchSession {
                for member in multiSession.members {
                    if case .widget(let w) = member.target {
                        w.isBeingResized = false
                    }
                }
                if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "pinchResizeGroup")) {
                    hasSavedSinceLastWidgetReload = false
                }
                updateUndoButtonState()
                activeMultiPinchSession = nil
            } else if activePinchSession != nil {
                selectedWidget?.isBeingResized = false
                if layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "pinchResize")) {
                    hasSavedSinceLastWidgetReload = false
                }
                updateUndoButtonState()
                activePinchSession = nil
            }
            GridSnapRuntimeCoordinator.shared.endResizeSession()
            DispatchQueue.main.async {
                OnScreenWidgetView.editorPinchInProgress = false
            }
            refreshSelectionOverlay()
            refreshGroupActionBar()

        default:
            break
        }
    }

    // MARK: Long-Press Quick Action Bar

    @objc private func handleEditorLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard presentationMode.allowsEditingGesturesAndSnapping else { return }
        guard activeArrangementSession == nil else { return }
        guard !selectionController.isMultiSelectMode else { return }
        switch recognizer.state {
        case .began:
            guard !OnScreenWidgetView.editorPinchInProgress else { return }
            let location = recognizer.location(in: view)
            if (!toolbarRootView.isHidden && toolbarRootView.convert(toolbarRootView.bounds, to: view).contains(location))
                || (!widgetPanelStack.isHidden && widgetPanelStack.frame.contains(location))
                || (!quickActionBar.isHidden && quickActionBar.frame.contains(location))
                || (!groupActionBar.isHidden && groupActionBar.frame.contains(location)) {
                return
            }

            let target: EditorSelectionTarget
            if selectionController.selectedTarget != .none,
               selectionController.selectedTarget.containsPoint(location, in: view) {
                target = selectionController.selectedTarget
            } else if let topHit = selectionController.hitTestTargets(at: location, in: view, layoutOSC: layoutOSC).first {
                target = topHit
            } else {
                return
            }

            OnScreenWidgetView.editorLongPressActive = true
            selectedWidget?.cancelEditInteraction()
            layoutOSC.cancelDrag()

            applySelectionTarget(target, openDetailPanel: detailPanelExplicitlyOpen)

            switch target {
            case .widget(let w):
                quickActionBar.configure(canUndo: layoutUndoManager.canUndo, currentAlpha: w.originalBackgroundAlpha, minAlpha: -1.0, maxAlpha: 1.0)
                quickActionBar.show(near: w.convert(w.bounds, to: view), in: view, animated: true)
            case .legacyLayer(let layer):
                let opacity = layoutOSC.getControllerLayerOpacity(layer)
                quickActionBar.configure(canUndo: layoutUndoManager.canUndo, currentAlpha: opacity, minAlpha: 0.0, maxAlpha: 1.0)
                quickActionBar.show(near: layer.convert(layer.bounds, to: view.layer), in: view, animated: true)
            case .none:
                break
            }
            GridSnapHapticFeedback.shared.triggerIfNeeded(didEnterNewSnap: true, enabled: true)

        case .ended, .cancelled, .failed:
            DispatchQueue.main.async {
                OnScreenWidgetView.editorLongPressActive = false
            }

        default:
            break
        }
    }

    // MARK: Deletion (Undoable, Non-Blocking)

    private func deleteSelectedTarget() {
        let targets = currentEffectiveSelectedTargets()
        guard !targets.isEmpty else { return }
        deleteTargets(targets)
    }

    private func deleteTargets(_ targets: [EditorSelectionTarget]) {
        let liveTargets = targets.filter { $0 != .none }
        guard !liveTargets.isEmpty else { return }

        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: liveTargets.count > 1 ? "deleteSelection" : "delete"))

        for target in liveTargets {
            switch target {
            case .widget(let widget):
                widget.layoutGroupID = nil
                OnScreenWidgetView.setFree(widget: widget)
                OnScreenWidgetView.removeWidgetFromMappings(key: widget.sequence)
                widget.removeFromSuperview()
                onScreenWidgetViews.remove(widget)
            case .legacyLayer(let layer):
                layer.layoutGroupID = nil
                layer.isHidden = true
                if layer.name == "dPad" {
                    layoutOSC?._upButton?.isHidden = true
                    layoutOSC?._rightButton?.isHidden = true
                    layoutOSC?._downButton?.isHidden = true
                    layoutOSC?._leftButton?.isHidden = true
                }
                if layer.name == "leftStickBackground" { layoutOSC?._leftStick?.isHidden = true }
                if layer.name == "rightStickBackground" { layoutOSC?._rightStick?.isHidden = true }
            case .none:
                break
            }
        }

        cleanupOrphanGroups()
        hasSavedSinceLastWidgetReload = false
        quickActionBar.hide(animated: true)
        if selectionController.isMultiSelectMode {
            selectionController.setMultiSelection([])
            refreshSelectionOverlay()
            refreshGroupActionBar()
        } else {
            applySelectionTarget(.none, openDetailPanel: false)
        }
        updateUndoButtonState()
    }

    // MARK: Unified Snapshot Capture & Restore

    private func captureLayoutSnapshot(actionName: String) -> LayoutEditorSnapshot {
        let manager = OSCProfilesManager.sharedManager(effectiveEditorCanvasBounds)
        var widgetRecords: [LayoutWidgetUndoRecord] = []
        let subviews = view.subviews
        for (idx, subview) in subviews.enumerated() {
            guard let widget = subview as? OnScreenWidgetView,
                  let encoded = manager.archiveButtonState(for: widget) else { continue }
            widgetRecords.append(LayoutWidgetUndoRecord(
                sequence: widget.sequence,
                zIndex: idx,
                isHidden: widget.isHidden,
                storedCenter: widget.storedCenter,
                encodedButtonState: encoded,
                layoutGroupID: normalizedGroupID(widget.layoutGroupID),
                layoutRotationDegrees: normalizedRotationDegrees(widget.layoutRotationDegrees)
            ))
        }

        var legacyRecords: [LayoutLegacyLayerUndoRecord] = []
        let vibDic = OnScreenControls.layerVibrationStyleDic()
        if let layerPool = layoutOSC?.oscButtonLayerPool {
            for case let layer as CALayer in layerPool {
                guard let name = layer.name, !name.isEmpty else { continue }
                let vibStyle = (vibDic?.object(forKey: name) as? NSNumber)?.uint8Value ?? UInt8(UIImpactFeedbackGenerator.FeedbackStyle.light.rawValue)
                legacyRecords.append(LayoutLegacyLayerUndoRecord(
                    name: name,
                    position: layer.position,
                    isHidden: layer.isHidden,
                    sizeFactor: OnScreenControls.getControllerLayerSizeFactor(layer),
                    opacity: layer.opacity,
                    vibrationStyle: vibStyle,
                    layoutGroupID: normalizedGroupID(layer.layoutGroupID),
                    layoutRotationDegrees: normalizedRotationDegrees(layer.layoutRotationDegrees)
                ))
            }
        }
        legacyRecords.sort { $0.name < $1.name }

        let selWidgetSeq: Int16?
        let selLegacyName: String?
        switch selectionController.selectedTarget {
        case .widget(let w):
            selWidgetSeq = w.sequence
            selLegacyName = nil
        case .legacyLayer(let l):
            selWidgetSeq = nil
            selLegacyName = l.name
        case .none:
            selWidgetSeq = nil
            selLegacyName = nil
        }

        return LayoutEditorSnapshot(
            actionName: actionName,
            widgets: widgetRecords,
            legacyLayers: legacyRecords,
            unfoldedExclusiveFolderSequence: OnScreenWidgetView.unfoldedExclusiveFolderSequence,
            postExclusiveUnfoldedSequences: OnScreenWidgetView.postExclusiveUnfoldedSequences,
            selectedWidgetSequence: selWidgetSeq,
            selectedLegacyLayerName: selLegacyName,
            selectedGroupID: selectionController.activeGroupID
        )
    }

    private func restoreLayoutSnapshot(_ snapshot: LayoutEditorSnapshot) {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        hideStickIndicators()
        clearOnScreenWidgets()

        let profile = profilesManager.getSelectedProfile()
        let tempProfile = OSCProfile(
            name: profile.name,
            buttonStates: NSMutableArray(array: snapshot.widgets.sorted(by: { $0.zIndex < $1.zIndex }).map { $0.encodedButtonState }),
            isSelected: true
        )
        tempProfile.unfoldedExclusiveFolderSequence = snapshot.unfoldedExclusiveFolderSequence
        tempProfile.postExclusiveUnfoldedSequences = Set(snapshot.postExclusiveUnfoldedSequences.map { NSNumber(value: $0) })

        let recordMap = Dictionary(uniqueKeysWithValues: snapshot.widgets.map { ($0.sequence, $0) })

        _ = OnScreenWidgetView.loadWidgets(from: tempProfile, to: nil) { widgetView, buttonState in
            widgetView.layoutUpdateDelegate = self
            widgetView.editorLayoutBounds = self.editorWidgetLayoutBounds
            self.view.insertSubview(widgetView, belowSubview: self.selectionOverlayView)
            let restoredCenter = recordMap[widgetView.sequence]?.storedCenter ?? self.denormalizeWidgetPosition(buttonState.position)
            widgetView.setLocation(position: restoredCenter)
            widgetView.sizeReference = self.getCurrentWidgetSizeReference().rawValue
            self.onScreenWidgetViews.add(widgetView)
        }

        // Restore exact Z-order, hidden state, group ID, rotation, and synced positioning constraints
        for record in snapshot.widgets.sorted(by: { $0.zIndex < $1.zIndex }) {
            if let w = OnScreenWidgetView.mapping[record.sequence] {
                view.insertSubview(w, belowSubview: selectionOverlayView)
                w.isHidden = record.isHidden
                w.layoutGroupID = record.layoutGroupID
                w.layoutRotationDegrees = record.layoutRotationDegrees
                syncWidgetPositionConstraints(w, center: record.storedCenter)
                w.isBeingResized = false
            }
        }
        OnScreenWidgetView.unfoldedExclusiveFolderSequence = snapshot.unfoldedExclusiveFolderSequence
        OnScreenWidgetView.postExclusiveUnfoldedSequences = snapshot.postExclusiveUnfoldedSequences

        // Restore Legacy OSC layers including group ID and rotation (skip composite child sublayers to avoid double-rotation)
        let compositeChildLayerNames: Set<String> = [
            "upButton", "downButton", "leftButton", "rightButton", "leftStick", "rightStick",
        ]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for legacy in snapshot.legacyLayers {
            if let layer = layoutOSC.controllerLayer(fromName: legacy.name) {
                layer.isHidden = legacy.isHidden
                layoutOSC.resizeControllerLayer(with: layer, and: legacy.sizeFactor)
                layer.position = legacy.position
                layer.opacity = legacy.opacity
                if !compositeChildLayerNames.contains(legacy.name) {
                    layer.layoutGroupID = legacy.layoutGroupID
                    layer.layoutRotationDegrees = legacy.layoutRotationDegrees
                } else {
                    layer.layoutGroupID = nil
                    layer.layoutRotationDegrees = 0
                }
                OnScreenControls.layerVibrationStyleDic()?.setObject(NSNumber(value: legacy.vibrationStyle), forKey: legacy.name as NSString)
            }
        }
        if !snapshot.legacyLayers.isEmpty {
            addInnerAnalogSticksToOuterAnalogLayers()
        }
        CATransaction.commit()

        view.bringSubviewToFront(toolbarRootView)
        selectionController.isMultiSelectMode = false

        if let groupID = snapshot.selectedGroupID,
           visibleGroupMembers(forGroupID: groupID).count >= 2 {
            selectGroup(withID: groupID)
        } else if let seq = snapshot.selectedWidgetSequence, let restoredWidget = OnScreenWidgetView.mapping[seq] {
            applySelectionTarget(.widget(restoredWidget), openDetailPanel: detailPanelExplicitlyOpen)
        } else if let name = snapshot.selectedLegacyLayerName, let restoredLayer = layoutOSC.controllerLayer(fromName: name), !restoredLayer.isHidden {
            applySelectionTarget(.legacyLayer(restoredLayer), openDetailPanel: detailPanelExplicitlyOpen)
        } else {
            applySelectionTarget(.none, openDetailPanel: false)
        }
        refreshGroupActionBar()
    }

    // MARK: - Multi-Select, Grouping, Batch Creation, ABXY Swap & Arrangement Integration

    private func normalizedGroupID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func normalizedRotationDegrees(_ raw: CGFloat) -> CGFloat {
        guard raw.isFinite else { return 0 }
        var normalized = raw.truncatingRemainder(dividingBy: 360)
        if normalized > 180 { normalized -= 360 }
        if normalized <= -180 { normalized += 360 }
        if abs(normalized) < 0.001 { return 0 }
        return normalized
    }

    private func allSelectableVisibleTargets() -> [EditorSelectionTarget] {
        var targets: [EditorSelectionTarget] = []
        for subview in view.subviews {
            guard let widget = subview as? OnScreenWidgetView, !widget.isHidden else { continue }
            targets.append(.widget(widget))
        }
        for layer in WidgetSelectionController.selectableLegacyLayers(from: layoutOSC, in: view) {
            targets.append(.legacyLayer(layer))
        }
        return targets
    }

    private func allLiveGroupableTargets() -> [EditorSelectionTarget] {
        var targets: [EditorSelectionTarget] = []
        for widget in OnScreenWidgetView.mapping.values {
            targets.append(.widget(widget))
        }
        for layer in WidgetSelectionController.selectableLegacyLayers(from: layoutOSC, in: view) {
            targets.append(.legacyLayer(layer))
        }
        return targets
    }

    private func visibleGroupMembers(forGroupID groupID: String) -> [EditorSelectionTarget] {
        guard let normalized = normalizedGroupID(groupID) else { return [] }
        return allSelectableVisibleTargets().filter { $0.layoutGroupID == normalized }
    }

    private func allLiveGroupMembers(forGroupID groupID: String) -> [EditorSelectionTarget] {
        guard let normalized = normalizedGroupID(groupID) else { return [] }
        return allLiveGroupableTargets().filter { $0.layoutGroupID == normalized }
    }

    /// Removes `layoutGroupID` from any group that has fewer than 2 remaining live members, preventing orphans.
    private func cleanupOrphanGroups() {
        var countsByGroupID: [String: [EditorSelectionTarget]] = [:]
        for target in allLiveGroupableTargets() {
            if let gid = target.layoutGroupID {
                countsByGroupID[gid, default: []].append(target)
            }
        }
        for (gid, members) in countsByGroupID where members.count < 2 {
            for orphan in members {
                orphan.layoutGroupID = nil
            }
            AppLogger.shared.debug(
                .layoutEditor,
                event: "layout.group.orphan_cleared",
                "Cleared orphan single-member layout group",
                fields: ["cleared_count": .int(Int64(members.count)), "group_id_len": .int(Int64(gid.count))]
            )
        }
        if let activeGroupID = selectionController.activeGroupID,
           visibleGroupMembers(forGroupID: activeGroupID).count < 2 {
            selectionController.clearSelection()
        }
        if let focusedID = selectionController.focusedSingleMemberGroupID,
           visibleGroupMembers(forGroupID: focusedID).count < 2 {
            if selectionController.selectedTarget != .none {
                selectionController.select(selectionController.selectedTarget, resetCycle: false, focusedFromGroupID: nil)
            } else {
                selectionController.clearSelection()
            }
        }
    }

    private func currentEffectiveSelectedTargets() -> [EditorSelectionTarget] {
        if !selectionController.selectedTargets.isEmpty {
            return selectionController.selectedTargets.filter { $0.isVisible(in: view) }
        }
        if selectionController.selectedTarget != .none, selectionController.selectedTarget.isVisible(in: view) {
            return [selectionController.selectedTarget]
        }
        return []
    }

    private func selectGroup(withID groupID: String) {
        let members = visibleGroupMembers(forGroupID: groupID)
        guard members.count >= 2 else {
            if let only = members.first {
                applySelectionTarget(only, openDetailPanel: detailPanelExplicitlyOpen)
            } else {
                applySelectionTarget(.none, openDetailPanel: false)
            }
            return
        }
        selectedWidget = nil
        selectedControllerLayer = nil
        widgetViewSelected = false
        controllerLayerSelected = false
        detailPanelExplicitlyOpen = false
        quickActionBar.hide(animated: false)
        if !layoutEditorOnboardingActive {
            widgetPanelStack.isHidden = true
        }
        selectionController.selectGroup(id: groupID, members: members)
        refreshSelectionOverlay()
        refreshGroupActionBar()
        updateUndoButtonState()
        AppLogger.shared.debug(
            .layoutSelection,
            event: "layout.group.selected",
            "Selected layout group",
            fields: ["member_count": .int(Int64(members.count))]
        )
    }

    private func enterMultiSelectMode(initialTargets: [EditorSelectionTarget]) {
        guard presentationMode.allowsEditingChrome, !layoutEditorOnboardingActive else { return }
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        quickActionBar.hide(animated: true)
        widgetPanelStack.isHidden = true
        detailPanelExplicitlyOpen = false
        selectedWidget = nil
        selectedControllerLayer = nil
        widgetViewSelected = false
        controllerLayerSelected = false
        selectionController.isMultiSelectMode = true
        let visibleInitial = initialTargets.filter { $0.isVisible(in: view) }
        selectionController.setMultiSelection(visibleInitial)
        refreshSelectionOverlay()
        refreshGroupActionBar()
        AppLogger.shared.debug(
            .layoutSelection,
            event: "layout.multiselect.entered",
            "Entered layout editor multi-select mode",
            fields: ["initial_count": .int(Int64(visibleInitial.count))]
        )
    }

    private func exitMultiSelectMode() {
        cancelActiveGroupInteractions()
        selectionController.isMultiSelectMode = false
        let current = selectionController.selectedTargets.filter { $0.isVisible(in: view) }
        let distinctGroupIDs = Set(current.compactMap(\.layoutGroupID))
        if distinctGroupIDs.count == 1,
           let gid = distinctGroupIDs.first,
           visibleGroupMembers(forGroupID: gid).count == current.count,
           current.count >= 2 {
            selectGroup(withID: gid)
        } else if current.count == 1, let single = current.first {
            applySelectionTarget(single, openDetailPanel: false)
        } else {
            applySelectionTarget(.none, openDetailPanel: false)
        }
        AppLogger.shared.debug(
            .layoutSelection,
            event: "layout.multiselect.exited",
            "Exited layout editor multi-select mode"
        )
    }

    private func groupSelectedTargets() {
        let targets = currentEffectiveSelectedTargets()
        guard targets.count >= 2 else { return }
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()

        let existingGroupIDs = Set(targets.compactMap(\.layoutGroupID))
        let isRegroup = !existingGroupIDs.isEmpty
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: isRegroup ? "regroupWidgets" : "groupWidgets"))

        // Flat group IDs only: assigning a new flat ID detaches members from any previous group (no nesting).
        let newGroupID = UUID().uuidString
        for target in targets {
            target.layoutGroupID = newGroupID
        }
        cleanupOrphanGroups()
        hasSavedSinceLastWidgetReload = false

        selectGroup(withID: newGroupID)
        AppLogger.shared.info(
            .layoutEditor,
            event: isRegroup ? "layout.group.regrouped" : "layout.group.created",
            "Assigned flat layout group to selected controls",
            fields: [
                "member_count": .int(Int64(targets.count)),
                "previous_group_count": .int(Int64(existingGroupIDs.count)),
            ]
        )
    }

    private func ungroupCurrentSelection() {
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()

        let targetsToUngroup: [EditorSelectionTarget]
        if selectionController.isMultiSelectMode {
            targetsToUngroup = currentEffectiveSelectedTargets().filter { $0.layoutGroupID != nil }
        } else if let gid = selectionController.activeGroupID ?? selectionController.focusedSingleMemberGroupID {
            targetsToUngroup = allLiveGroupMembers(forGroupID: gid)
        } else if selectionController.selectedTarget != .none, selectionController.selectedTarget.layoutGroupID != nil {
            targetsToUngroup = [selectionController.selectedTarget]
        } else {
            targetsToUngroup = []
        }

        guard !targetsToUngroup.isEmpty else { return }
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "ungroupWidgets"))

        for target in targetsToUngroup {
            target.layoutGroupID = nil
        }
        cleanupOrphanGroups()
        hasSavedSinceLastWidgetReload = false

        if selectionController.isMultiSelectMode {
            refreshSelectionOverlay()
            refreshGroupActionBar()
            updateUndoButtonState()
        } else if selectionController.focusedSingleMemberGroupID != nil,
                  selectionController.selectedTarget != .none {
            applySelectionTarget(selectionController.selectedTarget, openDetailPanel: detailPanelExplicitlyOpen, focusedFromGroupID: nil)
        } else {
            applySelectionTarget(.none, openDetailPanel: false)
        }

        AppLogger.shared.info(
            .layoutEditor,
            event: "layout.group.ungrouped",
            "Ungrouped selected layout controls",
            fields: ["ungrouped_count": .int(Int64(targetsToUngroup.count))]
        )
    }

    private func swapABXYForCurrentSelection() {
        let targets = currentEffectiveSelectedTargets()
        guard let matched = LayoutABXYSwapHelper.matchedTargets(in: targets) else { return }
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()

        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "swapABXYLayout"))

        var currentMap: [LayoutABXYFace: (center: CGPoint, angle: CGFloat)] = [:]
        for (face, target) in matched {
            currentMap[face] = (center: target.centerInHostView, angle: target.layoutRotationDegrees)
        }
        let swapped = LayoutABXYSwapHelper.swappedPositionsAndAngles(from: currentMap)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (face, target) in matched {
            guard let next = swapped[face] else { continue }
            applyTargetPositionWithoutHistory(target, center: next.center)
            target.layoutRotationDegrees = normalizedRotationDegrees(next.angle)
        }
        CATransaction.commit()

        hasSavedSinceLastWidgetReload = false
        updateUndoButtonState()
        refreshSelectionOverlay()
        refreshGroupActionBar()
        AppLogger.shared.info(
            .layoutGeometry,
            event: "layout.group.abxy_swapped",
            "Swapped ABXY button positions between Xbox and Nintendo Switch layouts while preserving mappings"
        )
    }

    // MARK: Batch Creation from Picker

    private func createBatchWidgets(from payload: NSDictionary) {
        guard let rawItems = payload["items"] as? [NSDictionary], !rawItems.isEmpty else {
            AppLogger.shared.warn(
                .layoutEditor,
                event: "layout.batch.rejected",
                "Rejected empty batch widget creation payload",
                fields: ["reason": .string("empty_items")]
            )
            return
        }

        let grouped: Bool = {
            if let flag = payload["grouped"] as? Bool { return flag }
            if let num = payload["grouped"] as? NSNumber { return num.boolValue }
            return false
        }()
        let arrangement = (payload["arrangement"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "grid"

        // Phase 1: Validate the entire batch upfront so invalid entries never cause partial creation or empty undo.
        var normalizedParams: [NSMutableDictionary] = []
        normalizedParams.reserveCapacity(rawItems.count)
        for (index, item) in rawItems.enumerated() {
            let mutable = item.mutableCopy() as? NSMutableDictionary ?? NSMutableDictionary()
            mutable.removeObject(forKey: "pickerAction")
            guard validateAndNormalizeWidgetParams(mutable, showAlertOnFailure: false) else {
                AppLogger.shared.warn(
                    .layoutEditor,
                    event: "layout.batch.rejected",
                    "Rejected batch widget creation because an item failed validation",
                    fields: [
                        "reason": .string("invalid_item"),
                        "failed_index": .int(Int64(index)),
                        "item_count": .int(Int64(rawItems.count)),
                    ]
                )
                presentInvalidWidgetCommandAlert()
                return
            }
            normalizedParams.append(mutable)
        }

        // Phase 2: Instantiate all widgets before mutating view hierarchy, mappings, or undo stack.
        let profile = OSCProfilesManager.sharedManager(.zero).getSelectedProfile()
        var createdWidgets: [OnScreenWidgetView] = []
        createdWidgets.reserveCapacity(normalizedParams.count)
        for (index, params) in normalizedParams.enumerated() {
            guard let widgetView = OnScreenWidgetView.widget(
                cmdString: params["cmdString"] as? String ?? "",
                buttonLabel: params["buttonLabel"] as? String ?? "",
                shape: params["shape"] as? String ?? "",
                profile: profile
            ) else {
                AppLogger.shared.warn(
                    .layoutEditor,
                    event: "layout.batch.rejected",
                    "Rejected batch widget creation because widget instantiation failed",
                    fields: [
                        "reason": .string("instantiation_failed"),
                        "failed_index": .int(Int64(index)),
                        "item_count": .int(Int64(normalizedParams.count)),
                    ]
                )
                presentInvalidWidgetCommandAlert()
                return
            }

            if let style = WidgetAdditionalPayload(dictionary: params[WidgetAdditionalPayload.payloadKey] as? NSDictionary).gamingWidgetStyle {
                widgetView.gamingWidgetStyle = style
            }
            createdWidgets.append(widgetView)
        }

        // Phase 3: Commit atomically with a single pre-change undo snapshot.
        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        layoutUndoManager.recordBeforeChange(captureLayoutSnapshot(actionName: "batchAddWidgets"))

        let canvasBounds = effectiveEditorCanvasBounds
        let initialSeedCenter = CGPoint(x: canvasBounds.midX, y: canvasBounds.midY)

        for widgetView in createdWidgets {
            view.insertSubview(widgetView, belowSubview: widgetPanelStack)
            widgetView.isHidden = true
            widgetView.sequence = widgetView.getAvailableSequence()
            OnScreenWidgetView.set(widget: widgetView, for: widgetView.sequence)
            widgetView.editorLayoutBounds = editorWidgetLayoutBounds
            widgetView.layoutUpdateDelegate = self
            widgetView.translatesAutoresizingMaskIntoConstraints = false
            widgetView.sizeReference = getCurrentWidgetSizeReference().rawValue
            onScreenWidgetViews.add(widgetView)
            widgetView.setLocation(position: initialSeedCenter)
            widgetView.resizeWidgetView()
            let compFactor = widgetView.componentSizeFactor
            widgetView.componentSizeFactor = compFactor
            widgetView.setVibration(style: Int(UIImpactFeedbackGenerator.FeedbackStyle.light.rawValue))
        }

        let initialGeometries = createdWidgets.map { widget in
            LayoutItemGeometry(center: widget.storedCenter, size: widget.bounds.size, angle: 0)
        }
        let arranged = LayoutArrangement.initial(initialGeometries, in: canvasBounds, arrangement: arrangement)
        let appliedGeometries = arranged.count == createdWidgets.count ? arranged : initialGeometries

        let assignedGroupID: String? = (grouped && createdWidgets.count >= 2) ? UUID().uuidString : nil

        for (index, widget) in createdWidgets.enumerated() {
            let geo = appliedGeometries[index]
            if abs(geo.size.width - widget.bounds.width) > 0.25 || abs(geo.size.height - widget.bounds.height) > 0.25 {
                widget.applyProportionalSize(geo.size, preserveCenter: geo.center)
            }
            syncWidgetPositionConstraints(widget, center: geo.center)
            widget.initialCenter = geo.center
            widget.layoutChanges = [geo.center]
            widget.layoutRotationDegrees = normalizedRotationDegrees(geo.angle)
            widget.layoutGroupID = assignedGroupID
            widget.isBeingResized = false
            widget.isHidden = false
        }

        hasSavedSinceLastWidgetReload = false

        if createdWidgets.count == 1 {
            applySelectionTarget(.widget(createdWidgets[0]), openDetailPanel: false)
        } else if let assignedGroupID {
            selectGroup(withID: assignedGroupID)
        } else {
            enterMultiSelectMode(initialTargets: createdWidgets.map { .widget($0) })
        }

        updateUndoButtonState()
        refreshSelectionOverlay()
        refreshGroupActionBar()

        AppLogger.shared.info(
            .layoutEditor,
            event: "layout.batch.created",
            "Created batch widgets from picker preset",
            fields: [
                "count": .int(Int64(createdWidgets.count)),
                "grouped": .bool(assignedGroupID != nil),
                "arrangement": .string(arrangement),
            ]
        )
    }

    // MARK: LayoutArrangementPanel Integration

    private func openArrangementPanel(for targets: [EditorSelectionTarget]) {
        guard presentationMode.allowsEditingChrome, !layoutEditorOnboardingActive else { return }
        let liveTargets = targets.filter { $0.isVisible(in: view) }
        guard liveTargets.count >= 2 else { return }

        cancelActiveArrangementPanelIfNeeded()
        cancelActiveGroupInteractions()
        quickActionBar.hide(animated: false)
        widgetPanelStack.isHidden = true
        layoutOSC.hideGuidelines()
        groupActionBar.isHidden = true

        let preSnapshot = captureLayoutSnapshot(actionName: "arrange")
        let baselines: [ArrangementTargetBaseline] = liveTargets.map { target in
            let geometry = LayoutItemGeometry(
                center: target.centerInHostView,
                size: target.unrotatedSize,
                angle: target.layoutRotationDegrees
            )
            switch target {
            case .widget(let w):
                return ArrangementTargetBaseline(
                    target: target,
                    initialGeometry: geometry,
                    widgetWidthFactor: w.denormalizedWidthFactor,
                    widgetHeightFactor: w.denormalizedHeightFactor,
                    widgetComponentFactor: w.denormalizedComponentSizeFactor,
                    legacySizeFactor: 1.0
                )
            case .legacyLayer(let layer):
                return ArrangementTargetBaseline(
                    target: target,
                    initialGeometry: geometry,
                    widgetWidthFactor: 1.0,
                    widgetHeightFactor: 1.0,
                    widgetComponentFactor: 1.0,
                    legacySizeFactor: OnScreenControls.getControllerLayerSizeFactor(layer)
                )
            case .none:
                return ArrangementTargetBaseline(
                    target: target,
                    initialGeometry: geometry,
                    widgetWidthFactor: 1.0,
                    widgetHeightFactor: 1.0,
                    widgetComponentFactor: 1.0,
                    legacySizeFactor: 1.0
                )
            }
        }

        let items = baselines.map(\.initialGeometry)
        let labels = baselines.map { $0.target.displayLabel }
        let canvasBounds = effectiveEditorCanvasBounds

        let panel = LayoutArrangementPanel(
            frame: view.bounds,
            items: items,
            labels: labels,
            layoutBounds: canvasBounds,
            onPreview: { [weak self] previewGeometries in
                guard let self, let session = self.activeArrangementSession else { return }
                self.applyArrangementPreviewGeometry(previewGeometries, baselines: session.baselines)
            },
            onFinish: { [weak self] confirmed in
                self?.finishArrangementSession(confirmed: confirmed)
            }
        )
        panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        activeArrangementSession = ActiveArrangementSession(
            panel: panel,
            baselines: baselines,
            preSnapshot: preSnapshot
        )
        view.addSubview(panel)
        view.bringSubviewToFront(panel)

        AppLogger.shared.info(
            .layoutGeometry,
            event: "layout.arrangement.opened",
            "Opened layout arrangement panel",
            fields: ["item_count": .int(Int64(baselines.count))]
        )
    }

    private func applyArrangementPreviewGeometry(
        _ geometries: [LayoutItemGeometry],
        baselines: [ArrangementTargetBaseline]
    ) {
        guard geometries.count == baselines.count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (geo, baseline) in zip(geometries, baselines) {
            applyTargetGeometryWithoutHistory(geo, baseline: baseline)
        }
        CATransaction.commit()
        refreshSelectionOverlay()
    }

    private func finishArrangementSession(confirmed: Bool) {
        guard let session = activeArrangementSession else { return }
        activeArrangementSession = nil
        session.panel.removeFromSuperview()

        for baseline in session.baselines {
            if case .widget(let w) = baseline.target {
                w.isBeingResized = false
            }
        }

        if confirmed {
            let afterSnapshot = captureLayoutSnapshot(actionName: "arrange")
            let recorded = layoutUndoManager.recordIfChanged(before: session.preSnapshot, after: afterSnapshot)
            if recorded {
                hasSavedSinceLastWidgetReload = false
            }
            AppLogger.shared.info(
                .layoutGeometry,
                event: "layout.arrangement.confirmed",
                "Confirmed layout arrangement changes",
                fields: [
                    "item_count": .int(Int64(session.baselines.count)),
                    "changed": .bool(recorded),
                ]
            )
        } else {
            restoreArrangementBaselines(session.baselines)
            AppLogger.shared.debug(
                .layoutGeometry,
                event: "layout.arrangement.cancelled",
                "Cancelled layout arrangement and restored pre-preview geometry",
                fields: ["item_count": .int(Int64(session.baselines.count))]
            )
        }

        updateUndoButtonState()
        refreshSelectionOverlay()
        refreshGroupActionBar()
    }

    private func cancelActiveArrangementPanelIfNeeded() {
        guard activeArrangementSession != nil else { return }
        finishArrangementSession(confirmed: false)
    }

    private func restoreArrangementBaselines(_ baselines: [ArrangementTargetBaseline]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for baseline in baselines {
            switch baseline.target {
            case .widget(let w):
                let sizeChanged = abs(w.bounds.width - baseline.initialGeometry.size.width) > 0.25
                    || abs(w.bounds.height - baseline.initialGeometry.size.height) > 0.25
                if sizeChanged {
                    w.translatesAutoresizingMaskIntoConstraints = true
                    w.widthFactor = baseline.widgetWidthFactor
                    w.heightFactor = baseline.widgetHeightFactor
                    if w.hasComponent {
                        w.componentSizeFactor = baseline.widgetComponentFactor
                    }
                }
                syncWidgetPositionConstraints(w, center: baseline.initialGeometry.center)
                w.layoutRotationDegrees = normalizedRotationDegrees(baseline.initialGeometry.angle)
                w.isBeingResized = false
            case .legacyLayer(let layer):
                let currentFactor = OnScreenControls.getControllerLayerSizeFactor(layer)
                if abs(currentFactor - baseline.legacySizeFactor) > 0.001 {
                    layoutOSC.resizeControllerLayer(with: layer, and: baseline.legacySizeFactor)
                }
                layer.position = baseline.initialGeometry.center
                layer.layoutRotationDegrees = normalizedRotationDegrees(baseline.initialGeometry.angle)
            case .none:
                break
            }
        }
        CATransaction.commit()
    }

    // MARK: Preview-Safe Geometry & Constraint Helpers (Zero History Pollution)

    /// Syncs a widget's `storedCenter`, `center`, and superview constraints without appending to
    /// `layoutChanges` or mutating `initialCenter`, and safely removes stale leading/top constraints
    /// that break under rotation transforms.
    private func syncWidgetPositionConstraints(_ widget: OnScreenWidgetView, center targetCenter: CGPoint) {
        if let parent = widget.superview {
            let staleConstraints = parent.constraints.filter { constraint in
                guard constraint.firstItem as? UIView === widget,
                      constraint.secondItem as? UIView === parent else {
                    return false
                }
                switch constraint.firstAttribute {
                case .leading, .left, .top, .centerX, .centerY:
                    return true
                default:
                    return false
                }
            }
            if !staleConstraints.isEmpty {
                NSLayoutConstraint.deactivate(staleConstraints)
            }
        }
        widget.translatesAutoresizingMaskIntoConstraints = true
        widget.storedCenter = targetCenter
        widget.center = targetCenter
    }

    private func applyTargetPositionWithoutHistory(_ target: EditorSelectionTarget, center targetCenter: CGPoint) {
        switch target {
        case .widget(let w):
            syncWidgetPositionConstraints(w, center: targetCenter)
        case .legacyLayer(let layer):
            layer.position = targetCenter
        case .none:
            break
        }
    }

    private func applyTargetGeometryWithoutHistory(
        _ geometry: LayoutItemGeometry,
        baseline: ArrangementTargetBaseline
    ) {
        let minFactor = min(0.25, CGFloat(widgetSizeSlider?.minimumValue ?? 0.3))
        let maxFactor = max(3.0, CGFloat(widgetSizeSlider?.maximumValue ?? 2.5))

        switch baseline.target {
        case .widget(let w):
            let currentSize = w.bounds.size
            let targetWidth = max(16, geometry.size.width)
            let targetHeight = max(16, geometry.size.height)
            if abs(targetWidth - currentSize.width) > 0.25 || abs(targetHeight - currentSize.height) > 0.25 {
                let baselines = w.effectiveBaselineSizes()
                let clampedSize = CGSize(
                    width: min(max(targetWidth, baselines.width * minFactor), baselines.width * maxFactor),
                    height: min(max(targetHeight, baselines.height * minFactor), baselines.height * maxFactor)
                )
                w.applyProportionalSize(clampedSize, preserveCenter: geometry.center)
                if w.hasComponent, baseline.initialGeometry.size.width > 0 {
                    let scale = clampedSize.width / baseline.initialGeometry.size.width
                    let compMin = CGFloat(componentSizeSlider?.minimumValue ?? 0.5)
                    let compMax = CGFloat(componentSizeSlider?.maximumValue ?? 5.0)
                    w.componentSizeFactor = min(max(baseline.widgetComponentFactor * scale, compMin), compMax)
                }
            }
            syncWidgetPositionConstraints(w, center: geometry.center)
            w.layoutRotationDegrees = normalizedRotationDegrees(geometry.angle)

        case .legacyLayer(let layer):
            let initWidth = baseline.initialGeometry.size.width
            if initWidth > 0, abs(geometry.size.width - layer.bounds.width) > 0.25 || layer === layoutOSC?._dPadBackground {
                let scale = max(0.1, geometry.size.width / initWidth)
                let newFactor = min(max(baseline.legacySizeFactor * scale, minFactor), maxFactor)
                if abs(newFactor - OnScreenControls.getControllerLayerSizeFactor(layer)) > 0.002 {
                    layoutOSC.resizeControllerLayer(with: layer, and: newFactor)
                }
            }
            layer.position = geometry.center
            layer.layoutRotationDegrees = normalizedRotationDegrees(geometry.angle)

        case .none:
            break
        }
    }

    // MARK: Group Drag, Multi-Pinch & Temporary State Cleanup

    private func eligibleGroupDragTargets(for target: EditorSelectionTarget) -> [EditorSelectionTarget]? {
        guard !layoutEditorOnboardingActive else { return nil }
        if selectionController.isMultiSelectMode {
            let visible = selectionController.selectedTargets.filter { $0.isVisible(in: view) }
            if visible.count >= 2 && visible.contains(target) {
                return visible
            }
            return nil
        }
        guard let gid = target.layoutGroupID else { return nil }
        if selectionController.focusedSingleMemberGroupID == gid {
            return nil
        }
        let members = visibleGroupMembers(forGroupID: gid)
        guard members.count >= 2 else { return nil }
        if selectionController.activeGroupID != gid {
            selectGroup(withID: gid)
        }
        return members
    }

    private func beginGroupDragSession(
        anchorTarget: EditorSelectionTarget,
        touchLocation: CGPoint,
        targets: [EditorSelectionTarget]
    ) {
        let liveTargets = targets.filter { $0.isVisible(in: view) }
        let memberCenters = liveTargets.map { (target: $0, center: $0.centerInHostView) }
        var unionRect = CGRect.null
        for target in liveTargets {
            let rect = target.frame(in: view)
            if !rect.isEmpty {
                unionRect = unionRect.isNull ? rect : unionRect.union(rect)
            }
        }
        if unionRect.isNull {
            unionRect = CGRect(origin: anchorTarget.centerInHostView, size: .zero)
        }
        activeGroupDragSession = ActiveGroupDragSession(
            anchorTarget: anchorTarget,
            initialAnchorCenter: anchorTarget.centerInHostView,
            initialTouchLocation: touchLocation,
            memberInitialCenters: memberCenters,
            initialGroupBounds: unionRect,
            didMove: false
        )
    }

    private func clampedGroupDragDelta(_ rawDelta: CGVector, for session: ActiveGroupDragSession) -> CGVector {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return rawDelta }
        var minDx = -CGFloat.greatestFiniteMagnitude
        var maxDx = CGFloat.greatestFiniteMagnitude
        var minDy = -CGFloat.greatestFiniteMagnitude
        var maxDy = CGFloat.greatestFiniteMagnitude
        for entry in session.memberInitialCenters {
            minDx = max(minDx, bounds.minX - entry.center.x)
            maxDx = min(maxDx, bounds.maxX - entry.center.x)
            minDy = max(minDy, bounds.minY - entry.center.y)
            maxDy = min(maxDy, bounds.maxY - entry.center.y)
        }
        let dx = minDx <= maxDx ? min(max(rawDelta.dx, minDx), maxDx) : rawDelta.dx
        let dy = minDy <= maxDy ? min(max(rawDelta.dy, minDy), maxDy) : rawDelta.dy
        return CGVector(dx: dx, dy: dy)
    }

    private func applyGroupDragDelta(
        _ delta: CGVector,
        session: ActiveGroupDragSession,
        skipAnchor: Bool
    ) {
        let folderBulkMovedSequences: Set<Int16> = {
            if case .widget(let anchorWidget) = session.anchorTarget,
               anchorWidget.isFolder, anchorWidget.bulkMoveEnabled {
                return anchorWidget.sequenceSet
            }
            return []
        }()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in session.memberInitialCenters {
            if skipAnchor && entry.target == session.anchorTarget {
                continue
            }
            if case .widget(let w) = entry.target, folderBulkMovedSequences.contains(w.sequence) {
                continue
            }
            let nextCenter = CGPoint(x: entry.center.x + delta.dx, y: entry.center.y + delta.dy)
            applyTargetPositionWithoutHistory(entry.target, center: nextCenter)
        }
        CATransaction.commit()
    }

    private func snapPeerRects(excluding excludedTargets: Set<EditorSelectionTarget>) -> [NSValue] {
        var peers: [NSValue] = []
        for subview in view.subviews {
            guard let widget = subview as? OnScreenWidgetView, !widget.isHidden else { continue }
            if excludedTargets.contains(.widget(widget)) { continue }
            peers.append(NSValue(cgRect: widget.convert(widget.bounds, to: view)))
        }
        for layer in WidgetSelectionController.selectableLegacyLayers(from: layoutOSC, in: view) {
            if excludedTargets.contains(.legacyLayer(layer)) { continue }
            peers.append(NSValue(cgRect: layer.convert(layer.bounds, to: view.layer)))
        }
        return peers
    }

    private func makeMultiPinchSession(for targets: [EditorSelectionTarget]) -> ActiveMultiPinchSession? {
        guard targets.count >= 2 else { return nil }
        let minFactor = CGFloat(widgetSizeSlider?.minimumValue ?? 0.3)
        let maxFactor = CGFloat(widgetSizeSlider?.maximumValue ?? 2.5)

        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        var baselines: [MultiPinchMemberBaseline] = []
        var sharedMinScale: CGFloat = 0.2
        var sharedMaxScale: CGFloat = 4.0

        for target in targets {
            let center = target.centerInHostView
            let size = target.unrotatedSize
            guard size.width > 0, size.height > 0 else { continue }
            sumX += center.x
            sumY += center.y

            switch target {
            case .widget(let w):
                let base = w.effectiveBaselineSizes()
                let curFactorW = base.width > 0 ? size.width / base.width : 1.0
                let curFactorH = base.height > 0 ? size.height / base.height : 1.0
                let memberMin = max(minFactor / max(curFactorW, 0.01), minFactor / max(curFactorH, 0.01))
                let memberMax = min(maxFactor / max(curFactorW, 0.01), maxFactor / max(curFactorH, 0.01))
                sharedMinScale = max(sharedMinScale, memberMin)
                sharedMaxScale = min(sharedMaxScale, memberMax)
                baselines.append(MultiPinchMemberBaseline(
                    target: target,
                    initialCenter: center,
                    initialSize: size,
                    initialAspectRatio: size.width / size.height,
                    initialComponentFactor: w.denormalizedComponentSizeFactor,
                    initialLegacySizeFactor: 1.0,
                    minScale: memberMin,
                    maxScale: memberMax
                ))
            case .legacyLayer(let layer):
                let curFactor = max(0.05, OnScreenControls.getControllerLayerSizeFactor(layer))
                let memberMin = minFactor / curFactor
                let memberMax = maxFactor / curFactor
                sharedMinScale = max(sharedMinScale, memberMin)
                sharedMaxScale = min(sharedMaxScale, memberMax)
                baselines.append(MultiPinchMemberBaseline(
                    target: target,
                    initialCenter: center,
                    initialSize: size,
                    initialAspectRatio: size.width / size.height,
                    initialComponentFactor: 1.0,
                    initialLegacySizeFactor: curFactor,
                    minScale: memberMin,
                    maxScale: memberMax
                ))
            case .none:
                break
            }
        }

        guard baselines.count >= 2 else { return nil }
        let centroid = CGPoint(x: sumX / CGFloat(baselines.count), y: sumY / CGFloat(baselines.count))
        let resolvedMin = min(sharedMinScale, sharedMaxScale)
        let resolvedMax = max(sharedMinScale, sharedMaxScale)
        return ActiveMultiPinchSession(
            centroid: centroid,
            members: baselines,
            minScale: resolvedMin,
            maxScale: resolvedMax
        )
    }

    private func applyMultiPinchScale(_ rawScale: CGFloat, session: ActiveMultiPinchSession) {
        let scale = min(max(rawScale, session.minScale), session.maxScale)
        let bounds = view.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for member in session.members {
            let rawCenter = CGPoint(
                x: session.centroid.x + (member.initialCenter.x - session.centroid.x) * scale,
                y: session.centroid.y + (member.initialCenter.y - session.centroid.y) * scale
            )
            let clampedCenter = CGPoint(
                x: bounds.width > 0 ? min(max(rawCenter.x, bounds.minX), bounds.maxX) : rawCenter.x,
                y: bounds.height > 0 ? min(max(rawCenter.y, bounds.minY), bounds.maxY) : rawCenter.y
            )
            let targetSize = CGSize(
                width: max(16, member.initialSize.width * scale),
                height: max(16, member.initialSize.height * scale)
            )
            switch member.target {
            case .widget(let w):
                w.applyProportionalSize(targetSize, preserveCenter: clampedCenter)
                syncWidgetPositionConstraints(w, center: clampedCenter)
                if w.hasComponent {
                    let compMin = CGFloat(componentSizeSlider?.minimumValue ?? 0.5)
                    let compMax = CGFloat(componentSizeSlider?.maximumValue ?? 5.0)
                    w.componentSizeFactor = min(max(member.initialComponentFactor * scale, compMin), compMax)
                }
            case .legacyLayer(let layer):
                let minFactor = CGFloat(widgetSizeSlider?.minimumValue ?? 0.3)
                let maxFactor = CGFloat(widgetSizeSlider?.maximumValue ?? 2.5)
                let newFactor = min(max(member.initialLegacySizeFactor * scale, minFactor), maxFactor)
                layoutOSC.resizeControllerLayer(with: layer, and: newFactor)
                layer.position = clampedCenter
            case .none:
                break
            }
        }
        CATransaction.commit()
    }

    private func cancelActiveGroupInteractions() {
        activeGroupDragSession = nil
        if let multiSession = activeMultiPinchSession {
            for member in multiSession.members {
                if case .widget(let w) = member.target {
                    w.isBeingResized = false
                }
            }
            activeMultiPinchSession = nil
        }
        marqueeStartPoint = nil
        marqueeCurrentRect = nil
        marqueeBaseSelection = []
    }

    private func resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: Bool) {
        if rollbackArrangement {
            cancelActiveArrangementPanelIfNeeded()
        } else if let session = activeArrangementSession {
            session.panel.removeFromSuperview()
            activeArrangementSession = nil
        }
        cancelActiveGroupInteractions()
        selectionController.clearSelection(exitMultiSelect: true)
        if isViewLoaded {
            refreshGroupActionBar()
            refreshSelectionOverlay()
        }
    }

    private func currentSelectionBoundingRect() -> CGRect? {
        let targets = currentEffectiveSelectedTargets()
        guard !targets.isEmpty else { return nil }
        var unionRect = CGRect.null
        for target in targets {
            let rect = target.frame(in: view)
            if !rect.isEmpty {
                unionRect = unionRect.isNull ? rect : unionRect.union(rect)
            }
        }
        return unionRect.isNull ? nil : unionRect
    }

    private func toolbarBottomInView() -> CGFloat {
        guard isViewLoaded, let toolbarRootView, !toolbarRootView.isHidden, !isToolbarHidden else {
            return view.safeAreaInsets.top
        }
        return toolbarRootView.convert(toolbarRootView.bounds, to: view).maxY
    }

    private func refreshGroupActionBar() {
        guard isViewLoaded else { return }
        guard presentationMode.allowsEditingChrome,
              !layoutEditorOnboardingActive,
              activeArrangementSession == nil else {
            groupActionBar.apply(mode: .hidden, in: view)
            return
        }

        let selectionRect = currentSelectionBoundingRect()
        let toolbarBottom = toolbarBottomInView()

        if selectionController.isMultiSelectMode {
            let targets = currentEffectiveSelectedTargets()
            let distinctGroups = Set(targets.compactMap(\.layoutGroupID))
            let hasAnyGrouped = !distinctGroups.isEmpty
            let isAlreadySingleCompleteGroup: Bool = {
                guard distinctGroups.count == 1, let gid = distinctGroups.first else { return false }
                let members = visibleGroupMembers(forGroupID: gid)
                return members.count == targets.count && targets.count >= 2
            }()
            let canGroup = targets.count >= 2 && !isAlreadySingleCompleteGroup
            let isRegroup = canGroup && hasAnyGrouped
            let canSwapABXY = LayoutABXYSwapHelper.matchedTargets(in: targets) != nil
            groupActionBar.apply(
                mode: .multiSelect(
                    count: targets.count,
                    canGroup: canGroup,
                    isRegroup: isRegroup,
                    canUngroup: hasAnyGrouped,
                    canArrange: targets.count >= 2,
                    canSwapABXY: canSwapABXY
                ),
                in: view,
                avoidingSelectionRect: selectionRect,
                toolbarBottomY: toolbarBottom
            )
            view.bringSubviewToFront(groupActionBar)
            return
        }

        if let gid = selectionController.activeGroupID {
            let members = visibleGroupMembers(forGroupID: gid)
            if members.count >= 2 {
                let canSwapABXY = LayoutABXYSwapHelper.matchedTargets(in: members) != nil
                groupActionBar.apply(
                    mode: .groupSelected(count: members.count, canSwapABXY: canSwapABXY),
                    in: view,
                    avoidingSelectionRect: selectionRect,
                    toolbarBottomY: toolbarBottom
                )
                view.bringSubviewToFront(groupActionBar)
                return
            }
        }

        if let focusedGID = selectionController.focusedSingleMemberGroupID,
           selectionController.selectedTarget != .none {
            let members = visibleGroupMembers(forGroupID: focusedGID)
            if members.count >= 2 {
                groupActionBar.apply(
                    mode: .singleMemberInGroup(groupCount: members.count),
                    in: view,
                    avoidingSelectionRect: selectionRect,
                    toolbarBottomY: toolbarBottom
                )
                view.bringSubviewToFront(groupActionBar)
                return
            }
        }

        groupActionBar.apply(
            mode: .idlePill,
            in: view,
            avoidingSelectionRect: nil,
            toolbarBottomY: toolbarBottom
        )
        view.bringSubviewToFront(groupActionBar)
    }

    private func repositionGroupActionBar() {
        guard isViewLoaded, !groupActionBar.isHidden else { return }
        groupActionBar.reposition(
            in: view,
            avoidingSelectionRect: currentSelectionBoundingRect(),
            toolbarBottomY: toolbarBottomInView()
        )
    }

    deinit {
        bulkEditStacks = nil
    }
}

@available(iOS 13.0, *)
extension LayoutOnScreenControlsViewController: WidgetPickerViewControllerDelegate {}

extension LayoutOnScreenControlsViewController: WidgetQuickActionBarDelegate {
    func quickActionBarDidTapUndo(_ bar: WidgetQuickActionBar) {
        undoTapped(nil)
    }

    func quickActionBarDidTapDelete(_ bar: WidgetQuickActionBar) {
        deleteSelectedTarget()
    }

    func quickActionBarDidTapDetailConfig(_ bar: WidgetQuickActionBar) {
        bar.hide(animated: true)
        detailPanelExplicitlyOpen = true
        applySelectionTarget(selectionController.selectedTarget, openDetailPanel: true)
    }

    func quickActionBarDidTapMultiSelect(_ bar: WidgetQuickActionBar) {
        bar.hide(animated: true)
        let seed: [EditorSelectionTarget]
        if selectionController.selectedTarget != .none {
            seed = [selectionController.selectedTarget]
        } else {
            seed = currentEffectiveSelectedTargets()
        }
        enterMultiSelectMode(initialTargets: seed)
    }

    func quickActionBarDidBeginAlphaChange(_ bar: WidgetQuickActionBar) {
        layoutUndoManager.beginContinuousEdit(beforeSnapshot: captureLayoutSnapshot(actionName: "opacity"))
    }

    func quickActionBar(_ bar: WidgetQuickActionBar, didChangeAlpha alpha: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch selectionController.selectedTarget {
        case .widget(let w):
            w.adjustTransparency(alpha: alpha, tweakBorderAlpha: false)
            if !widgetPanelStack.isHidden {
                loadWidgetAlphas()
            }
        case .legacyLayer(let layer):
            layoutOSC.adjustControllerLayerOpacity(with: layer, and: alpha)
            if !widgetPanelStack.isHidden {
                widgetAlphaSlider.value = Float(alpha)
                widgetAlphaLabel.text = LocalizationHelper.localizedString(forKey: "Opacity: %.2f", alpha)
            }
        case .none:
            break
        }
        CATransaction.commit()
        refreshSelectionOverlay()
    }

    func quickActionBarDidEndAlphaChange(_ bar: WidgetQuickActionBar, finalAlpha: CGFloat) {
        layoutUndoManager.commitContinuousEdit(afterSnapshot: captureLayoutSnapshot(actionName: "opacity"))
        updateUndoButtonState()
        refreshSelectionOverlay()
    }

    func quickActionBarDidDismiss(_ bar: WidgetQuickActionBar) {
        // Keep current selection unchanged when closing quick action bar
        refreshSelectionOverlay()
    }
}

extension LayoutOnScreenControlsViewController: LayoutGroupActionBarDelegate {
    func groupActionBarDidTapEnterMultiSelect(_ bar: LayoutGroupActionBar) {
        let initialTargets = currentEffectiveSelectedTargets()
        enterMultiSelectMode(initialTargets: initialTargets)
    }

    func groupActionBarDidTapExitMultiSelect(_ bar: LayoutGroupActionBar) {
        exitMultiSelectMode()
    }

    func groupActionBarDidTapGroup(_ bar: LayoutGroupActionBar) {
        groupSelectedTargets()
    }

    func groupActionBarDidTapUngroup(_ bar: LayoutGroupActionBar) {
        ungroupCurrentSelection()
    }

    func groupActionBarDidTapArrange(_ bar: LayoutGroupActionBar) {
        openArrangementPanel(for: currentEffectiveSelectedTargets())
    }

    func groupActionBarDidTapSwapABXY(_ bar: LayoutGroupActionBar) {
        swapABXYForCurrentSelection()
    }

    func groupActionBarDidTapEditSingleMember(_ bar: LayoutGroupActionBar) {
        guard let gid = selectionController.activeGroupID else { return }
        let members = visibleGroupMembers(forGroupID: gid)
        guard let primary = members.first else { return }
        applySelectionTarget(primary, openDetailPanel: false, focusedFromGroupID: gid)
    }

    func groupActionBarDidTapSelectGroup(_ bar: LayoutGroupActionBar) {
        guard let gid = selectionController.focusedSingleMemberGroupID
            ?? selectionController.selectedTarget.layoutGroupID else { return }
        selectGroup(withID: gid)
    }

    func groupActionBarDidTapDeleteSelection(_ bar: LayoutGroupActionBar) {
        deleteSelectedTarget()
    }

    func groupActionBarDidTapDismissGroup(_ bar: LayoutGroupActionBar) {
        applySelectionTarget(.none, openDetailPanel: false)
    }
}

extension LayoutOnScreenControlsViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if activeArrangementSession != nil {
            return false
        }
        let loc = touch.location(in: view)
        if !quickActionBar.isHidden, quickActionBar.frame.contains(loc) {
            return false
        }
        if !groupActionBar.isHidden, groupActionBar.frame.contains(loc) {
            return false
        }
        if !toolbarRootView.isHidden, toolbarRootView.convert(toolbarRootView.bounds, to: view).contains(loc) {
            return false
        }
        if !widgetPanelStack.isHidden, widgetPanelStack.frame.contains(loc) {
            return false
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === editorPinchRecognizer || otherGestureRecognizer === editorPinchRecognizer {
            return false
        }
        return false
    }
}

extension LayoutOnScreenControlsViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === toolbarScrollView {
            updateToolbarScrollEdgeFade()
        }
    }
}

extension LayoutOnScreenControlsViewController: UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle {
        return .none
    }
}

// MARK: - BEGIN Layout editor onboarding UI adapter and geometry provider

extension LayoutOnScreenControlsViewController: LayoutEditorOnboardingGeometryProvider {
    // MARK: - Onboarding adapter: termination presentation and modal cleanup

    func layoutEditorOnboardingPresentTerminationAlert(_ alert: UIAlertController) -> Bool {
        guard var presenter = layoutEditorOnboardingWindow?.rootViewController else { return false }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else { return false }
        presenter.present(alert, animated: true)
        return true
    }

    func layoutEditorOnboardingPrepareTerminationLesson(completion: @escaping () -> Void) {
        if let widget = onboardingCreatedWidget, let session = onboardingDragSession {
            restoreOnboardingDrag(widget, snapshot: session.snapshot)
        }
        onboardingDragSession = nil
        restoreOnboardingResizeLimits()
        let finish = { [weak self] in
            guard let self else { return }
            self.onboardingWidgetPicker = nil
            self.saveConfirmationGeneration &+= 1
            self.onboardingSaveAlert = nil
            self.toolbarStackView.isHidden = false
            self.toolbarRootView.isHidden = false
            if self.isToolbarHidden { self.moveToolbar(UITapGestureRecognizer()) }
            self.view.bringSubviewToFront(self.toolbarRootView)
            completion()
        }
        let modal: UIViewController?
        if let picker = onboardingWidgetPicker, picker.presentingViewController != nil {
            modal = picker
        } else if let selector = profileSelectorViewController, selector.presentingViewController != nil {
            modal = selector
        } else if let alert = onboardingSaveAlert, alert.presentingViewController != nil {
            modal = alert
        } else {
            modal = presentedViewController
        }
        // Dismiss from the presenter to remove the picker/selector together with
        // any creation sheet or copy alert it is currently presenting.
        if let modal, let presenter = modal.presentingViewController {
            presenter.dismiss(animated: true, completion: finish)
        } else if let modal {
            modal.dismiss(animated: true, completion: finish)
        } else {
            finish()
        }
    }

    // MARK: - Onboarding adapter: native lesson preparation and appearance

    func layoutEditorOnboardingTemplatesDidRefresh() {
        profileRefresh()
    }

    func layoutEditorOnboardingSetActive(_ active: Bool) {
        layoutEditorOnboardingActive = active
        if active {
            resetTemporaryGroupAndMultiSelectionState(rollbackArrangement: true)
        } else {
            if let widget = onboardingCreatedWidget, let session = onboardingDragSession {
                restoreOnboardingDrag(widget, snapshot: session.snapshot)
            }
            onboardingDragSession = nil
            restoreOnboardingResizeLimits()
            onboardingCreatedWidget = nil
            onboardingWidgetPicker = nil
            saveConfirmationGeneration &+= 1
            onboardingSaveAlert = nil
            layoutEditorOnboarding = nil
            refreshGroupActionBar()
        }
        widgetPanelStack.backgroundColor = widgetPanelBackgroundColor
    }

    func layoutEditorOnboardingPrepareResizeLesson() {
        guard let widget = onboardingCreatedWidget, selectedWidget === widget else { return }
        let initialSize = Float(widget.denormalizedWidthFactor)
        onboardingResizeLimits = OnboardingResizeLimits(minimum: widgetSizeSlider.minimumValue,
                                                       maximum: widgetSizeSlider.maximumValue,
                                                       initialSize: initialSize)
        onboardingResizeChanged = false
        widgetPanelStack.isHidden = false
        widgetSizeSlider.minimumValue = initialSize
        widgetSizeSlider.maximumValue = 2.0
        widgetSizeSlider.value = initialSize
    }

    func layoutEditorOnboardingFinishResizeLesson() {
        restoreOnboardingResizeLimits()
    }

    func layoutEditorOnboardingPreparePanelLesson() {
        guard let folder = onboardingFolderWidget else { return }
        selectedWidget = folder
        widgetViewSelected = true
        alphaSliderMode = .widgetAlpha
        widgetPanelStack.isHidden = false
        refreshPanelForSelectedWidget(folder)
    }

    func layoutEditorOnboardingPrepareSaveLesson() {
        if isToolbarHidden { moveToolbar(UITapGestureRecognizer()) }
    }

    func layoutEditorOnboardingArrowFrame(for target: LayoutEditorOnboardingTarget, in coordinateView: UIView) -> CGRect? {
        guard target == .panelFeatures, let label = widgetAlphaLabel, label.window != nil else { return nil }
        return label.convert(widgetAlphaOutlineBounds, to: coordinateView)
    }

    func layoutEditorOnboardingPrepareDragLesson() {
        widgetPanelStack.isHidden = true
        onboardingDragSession = nil
        if let widget = onboardingCreatedWidget {
            onboardingPlacementOrigin = widget.center
            onboardingStorageOrigin = widget.center
        }
        // Preserve the folder hierarchy left by normal picker dismissal. Reopening
        // ancestors here triggers exclusive-folder rules and queued visibility changes.
    }

    func layoutEditorOnboardingPrepareFolderVerification() {
        guard let folder = onboardingStorageFolder else { return }
        widgetPanelStack.isHidden = false
        selectedWidget = folder
        OnScreenWidgetView.set(folded: false, for: folder)
        refreshPanelForSelectedWidget(folder)
    }

    // MARK: - Onboarding adapter: picker bridge and spotlight regions

    @available(iOS 13.0, *)
    private func onboardingPickerStage(for target: LayoutEditorOnboardingTarget) -> WidgetPickerOnboardingStage? {
        switch target {
        case .pickerGamepadX: return .gamepadX
        case .pickerKeyboardButtons: return .keyboardButtons
        case .pickerMousepad: return .mousepad
        case .pickerPool: return .pool
        case .pickerCreate: return .create
        case .pickerLabel: return .label
        case .pickerConfirm: return .confirm
        case .editCombination: return .editCombination
        case .editActions, .closingEditPicker: return .editActions
        default: return nil
        }
    }

    func layoutEditorOnboardingFrames(for target: LayoutEditorOnboardingTarget, in coordinateView: UIView) -> [CGRect] {
        if target == .placeCreatedWidget || target == .storeCreatedWidget, let widget = onboardingCreatedWidget {
            let origin = target == .placeCreatedWidget ? onboardingPlacementOrigin : onboardingStorageOrigin
            let original = onboardingWidgetRect(center: origin, size: widget.frame.size)
            let destination = target == .placeCreatedWidget ? onboardingPlacementRect
                : onboardingStorageFolder.map { $0.convert($0.bounds, to: view) }
            guard let destination else { return [] }
            let regions = original.intersects(destination) ? [original.union(destination)] : [original, destination]
            return regions.map { view.convert($0, to: coordinateView) }
        }
        if #available(iOS 13.0, *), let stage = onboardingPickerStage(for: target) {
            guard let picker = onboardingWidgetPicker, picker.layoutEditorOnboardingWindow != nil,
                  let bridge = picker.onboardingBridge else { return [] }
            if bridge.stage != stage { bridge.stage = stage }
            return bridge.frames(in: coordinateView)
        }
        return layoutEditorOnboardingFrame(for: target, in: coordinateView).map { [$0] } ?? []
    }

    func layoutEditorOnboardingDismissPicker(completion: @escaping () -> Void) {
        guard #available(iOS 13.0, *), let picker = onboardingWidgetPicker,
              picker.onboardingBridge != nil else { return }
        picker.dismiss(animated: true, completion: completion)
    }

    // MARK: - Onboarding adapter: profile import and folder lesson preparation

    func layoutEditorOnboardingPrepareImportLesson() {
        // Lesson 2 already restored the single-widget panel. Reveal the child
        // folder, but leave it closed for the user's explicit expansion in 3.2.
        if let root = onboardingFolderWidget { OnScreenWidgetView.set(folded: false, for: root) }
        if let folder = onboardingImportFolderWidget { OnScreenWidgetView.set(folded: true, for: folder) }
    }

    func layoutEditorOnboardingPrepareFolderLesson() {
        preparingOnboardingFolderLesson = true
        onboardingBulkAlphaChanged = false
        // Let UIKit finish the Save action's automatic alert dismissal before
        // dismissing the selector. The tour only requests this semantic operation.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let prepareCopiedLayout = { [weak self] in
                guard let self else { return }
                self.profileRefresh() // Reload the newly selected copy, not the selector's stale Default row.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let folder = self.onboardingFolderWidget {
                        OnScreenWidgetView.set(folded: true, for: folder)
                    }
                    self.preparingOnboardingFolderLesson = false
                }
            }
            let closeSelector = { [weak self] in
                guard let self else { return }
                if self.presentedViewController != nil {
                    self.dismiss(animated: false, completion: prepareCopiedLayout)
                } else {
                    prepareCopiedLayout()
                }
            }
            if let transition = self.presentedViewController?.presentedViewController?.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { _ in closeSelector() }) {
                return
            }
            closeSelector()
        }
    }

    // MARK: - Onboarding geometry: frames, windows and exclusive touch routing

    func layoutEditorOnboardingContextFrame(for target: LayoutEditorOnboardingTarget, in coordinateView: UIView) -> CGRect? {
        if target == .verifyStoredFolder, let selector = collectedWidgetsSelector, selector.window != nil {
            return selector.convert(selector.bounds, to: coordinateView)
        }
        return profileSelectorViewController?.layoutEditorOnboardingContextFrame(for: target, in: coordinateView)
    }

    func layoutEditorOnboardingInteractionView(for target: LayoutEditorOnboardingTarget) -> UIView? {
        target == .selectStoredFolder ? onboardingStorageFolder : nil
    }

    func layoutEditorOnboardingInteractionFrames(in coordinateView: UIView) -> [CGRect] {
        guard let selector = profileSelectorViewController, presentedViewController === selector else { return [] }
        return selector.layoutEditorOnboardingInteractionFrames(in: coordinateView)
    }

    var layoutEditorOnboardingWindow: UIWindow? {
        onboardingWidgetPicker?.layoutEditorOnboardingWindow
            ?? onboardingSaveAlert?.viewIfLoaded?.window
            ?? profileSelectorViewController?.layoutEditorOnboardingWindow
            ?? viewIfLoaded?.window
    }

    func layoutEditorOnboardingFrame(for target: LayoutEditorOnboardingTarget, in coordinateView: UIView) -> CGRect? {
        switch target {
        case .terminationHelp:
            guard let button = helpButton, button.window != nil, !button.isHidden,
                  !toolbarStackView.isHidden, !isToolbarHidden else { return nil }
            return button.convert(button.bounds, to: coordinateView)
        case .panelFeatures:
            guard presentedViewController == nil, !widgetPanelStack.isHidden,
                  let label = widgetAlphaLabel, let slider = widgetAlphaSlider,
                  label.window != nil, slider.window != nil else { return nil }
            return label.convert(widgetAlphaOutlineBounds, to: coordinateView).union(slider.convert(slider.bounds, to: coordinateView))
        case .editorSave:
            guard presentedViewController == nil, !isToolbarHidden,
                  let button = saveButton, button.window != nil else { return nil }
            return button.convert(button.bounds, to: coordinateView)
        case .confirmLayoutSave:
            guard let alert = onboardingSaveAlert, alert.viewIfLoaded?.window != nil, !alert.isBeingDismissed else { return nil }
            let title = LocalizationHelper.localizedString(forKey: "Ok")
            func findTitle(in view: UIView) -> UILabel? {
                if let label = view as? UILabel, label.text == title, !label.isHidden { return label }
                return view.subviews.lazy.compactMap { findTitle(in: $0) }.first
            }
            guard let label = findTitle(in: alert.view) else { return nil }
            let otherTitles = Set(alert.actions.compactMap(\.title)).subtracting([title])
            func containsOtherAction(in view: UIView) -> Bool {
                if let label = view as? UILabel, let text = label.text, otherTitles.contains(text) { return true }
                return view.subviews.contains { containsOtherAction(in: $0) }
            }
            var row: UIView = label
            while let parent = row.superview, parent !== alert.view {
                if parent.bounds.height > 70 || containsOtherAction(in: parent) { break }
                row = parent
            }
            return row.convert(row.bounds, to: coordinateView)
        case .holdCreatedWidget:
            guard let widget = onboardingCreatedWidget, widget.window != nil else { return nil }
            return view.convert(onboardingWidgetRect(center: onboardingPlacementOrigin, size: widget.frame.size), to: coordinateView)
        case .placeCreatedWidget, .storeCreatedWidget: return nil // Two drag regions use the frames adapter.
        case .selectStoredFolder:
            guard let folder = onboardingStorageFolder, folder.window != nil, !folder.isHidden else { return nil }
            return folder.convert(folder.bounds, to: coordinateView)
        case .verifyStoredFolder:
            guard selectedWidget === onboardingStorageFolder, let selector = collectedWidgetsSelector,
                  let folded = layoutEditorOnboarding?.layoutEditorOnboardingExpectedFolded else { return nil }
            let half = selector.bounds.width / 2
            let index = folded ? 1 : 0
            let rtl = selector.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let visualIndex = rtl ? 1 - index : index
            let segment = CGRect(x: selector.bounds.minX + CGFloat(visualIndex) * half, y: selector.bounds.minY,
                                 width: half, height: selector.bounds.height)
            return selector.convert(segment, to: coordinateView)
        case .selectRootFolder:
            guard let folder = onboardingFolderWidget, folder.window != nil, !folder.isHidden else { return nil }
            return folder.convert(folder.bounds, to: coordinateView)
        case .createdWidget:
            guard presentedViewController == nil, let widget = onboardingCreatedWidget,
                  widget.window != nil, !widget.isHidden else { return nil }
            return widget.convert(widget.bounds, to: coordinateView)
        case .resizeCreatedWidget:
            guard presentedViewController == nil, selectedWidget === onboardingCreatedWidget,
                  !widgetPanelStack.isHidden, let stack = widgetSizeStack, stack.window != nil else { return nil }
            return stack.convert(stack.bounds, to: coordinateView)
        case .editorEdit:
            guard presentedViewController == nil, selectedWidget === onboardingCreatedWidget,
                  let editButton, editButton.window != nil, !editButton.isHidden else { return nil }
            return editButton.convert(editButton.bounds, to: coordinateView)
        case .editorAdd:
            guard presentedViewController == nil, let addButton, addButton.window != nil, !addButton.isHidden else { return nil }
            return addButton.convert(addButton.bounds, to: coordinateView)
        case .pickerGamepadX, .pickerKeyboardButtons, .pickerMousepad, .pickerPool, .pickerCreate, .pickerLabel, .pickerConfirm,
             .editCombination, .editActions, .closingEditPicker:
            return nil // These stages use multiple SwiftUI anchors via the frames adapter.
        case .layoutFiles:
            guard presentedViewController == nil, let loadButton, let toolbarStackView,
                  loadButton.window != nil, !loadButton.isHidden, !toolbarStackView.isHidden else { return nil }
            return loadButton.convert(loadButton.bounds, to: coordinateView)
        case .duplicateDefault, .saveCopy, .importProfile:
            guard let selector = profileSelectorViewController, selector.layoutEditorOnboardingWindow != nil else { return nil }
            return selector.layoutEditorOnboardingFrame(for: target, in: coordinateView)
        case .folderWidget, .folderContents, .folderBulkEdit, .folderOpacity, .finishFolderBulkEdit,
             .importFolderWidget, .importFolderContents, .clearImportFolder, .importLayout:
            let importing: Bool
            switch target {
            case .importFolderWidget, .importFolderContents, .clearImportFolder, .importLayout: importing = true
            default: importing = false
            }
            guard !preparingOnboardingFolderLesson, presentedViewController == nil,
                  let folder = importing ? onboardingImportFolderWidget : onboardingFolderWidget,
                  folder.window != nil else { return nil }
            let focusView: UIView?
            switch target {
            case .folderWidget, .importFolderWidget: focusView = folder
            case .folderContents, .importFolderContents: focusView = selectedWidget === folder ? collectedWidgetsStack : nil
            case .clearImportFolder: focusView = selectedWidget === folder ? clearFolderButton : nil
            case .importLayout: focusView = selectedWidget === folder ? importFromOtherButton : nil
            case .folderBulkEdit, .finishFolderBulkEdit: focusView = selectedWidget === folder ? bulkEditButton : nil
            case .folderOpacity: focusView = selectedWidget === folder && bulkEditEnabled ? bulkAlphaStack : nil
            default: focusView = nil
            }
            guard let focusView, focusView.window != nil, !focusView.isHidden else { return nil }
            view.layoutIfNeeded()
            var focusBounds = focusView.bounds
            if target == .folderContents || target == .importFolderContents {
                guard let collectedWidgetsSelector else { return nil }
                // Keep the folder label and expand/collapse control in the hole,
                // excluding the reveal-mode controls on the right of this row.
                let selectorFrame = collectedWidgetsSelector.convert(collectedWidgetsSelector.bounds, to: focusView)
                focusBounds.size.width = min(focusBounds.width, max(0, selectorFrame.maxX - focusBounds.minX))
            }
            return focusView.convert(focusBounds, to: coordinateView)
        }
    }
}

// MARK: - END Layout editor onboarding UI adapter and geometry provider
