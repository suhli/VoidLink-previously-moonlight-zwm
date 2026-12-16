//
//  UpstreamBackportRegressionTests.swift
//  VoidLinkTests
//
//  UI-independent regression tests covering selective upstream backports and local
//  architecture adaptations:
//  - FoldedWidgetInteractionPolicy (streaming/edit folder interaction & Floating Joystick suppression)
//  - WidgetCanvasView portrait aspect ratio override scoping (Default vs custom profiles)
//  - LayoutSaveConfirmationState (pending embedWithDefaultLayout toggle & persistence guards)
//  - OSCProfileSelectionResolver (stable profile name selection across template updates & edge cases)
//

import CoreGraphics
import XCTest
@testable import VoidLink

final class UpstreamBackportRegressionTests: XCTestCase {

    // MARK: - 3.2 Folded Widget Interaction Policy

    func testFoldedWidgetPolicyAllowsInteractionAfterRapidUnfoldInStreamingMode() {
        // Folder was requested to fold, but unfolded again before the fold animation completed.
        let enabled = FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: false,
            requestedFolded: true,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: false
        )
        let hidden = FoldedWidgetInteractionPolicy.resolvedHidden(
            isEditMode: false,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: false
        )
        XCTAssertTrue(enabled)
        XCTAssertFalse(hidden)
    }

    func testFoldedWidgetPolicyDisablesFoldedWidgetInStreamingMode() {
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: false,
            requestedFolded: true,
            currentFolderFolded: true,
            isSuppressedByFloatingJoystick: false
        ))
        XCTAssertTrue(FoldedWidgetInteractionPolicy.resolvedHidden(
            isEditMode: false,
            currentFolderFolded: true,
            isSuppressedByFloatingJoystick: false
        ))

        // Unfold animation completing after the folder was quickly re-folded
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: false,
            requestedFolded: false,
            currentFolderFolded: true,
            isSuppressedByFloatingJoystick: false
        ))
    }

    func testFoldedWidgetPolicyRespectsFloatingJoystickMutualExclusionInStreamingMode() {
        // Even when the parent folder unfolds, a Floating-Joystick-suppressed stick/touchpad must stay hidden & non-interactive.
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: false,
            requestedFolded: false,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: true
        ))
        XCTAssertTrue(FoldedWidgetInteractionPolicy.resolvedHidden(
            isEditMode: false,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: true
        ))
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: false,
            requestedFolded: true,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: true
        ))
    }

    func testFoldedWidgetPolicyPreservesEditModeBehavior() {
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: true,
            requestedFolded: true,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: false
        ))
        XCTAssertTrue(FoldedWidgetInteractionPolicy.resolvedInteractionEnabled(
            isEditMode: true,
            requestedFolded: false,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: true
        ))
        XCTAssertFalse(FoldedWidgetInteractionPolicy.resolvedHidden(
            isEditMode: true,
            currentFolderFolded: false,
            isSuppressedByFloatingJoystick: true
        ))
    }

    // MARK: - 3.3 Default Layout Portrait Aspect Ratio Override

    func testPortraitAspectRatioOverrideAppliesOnlyToDefaultOnNonFoldableIPhone() {
        let defaultIPhone = WidgetCanvasView.portraitAspectRatioOverride(
            forProfileName: "Default",
            isIPhone: true,
            isFoldable: false
        )
        XCTAssertEqual(defaultIPhone, 4.0 / 7.0, accuracy: 0.0001)

        // Independent custom profile on iPhone must NOT receive the 4:7 override
        XCTAssertEqual(WidgetCanvasView.portraitAspectRatioOverride(
            forProfileName: "My Custom Layout",
            isIPhone: true,
            isFoldable: false
        ), 0)

        // iPad and foldable devices must NOT receive the 4:7 override even for Default
        XCTAssertEqual(WidgetCanvasView.portraitAspectRatioOverride(
            forProfileName: "Default",
            isIPhone: false,
            isFoldable: false
        ), 0)
        XCTAssertEqual(WidgetCanvasView.portraitAspectRatioOverride(
            forProfileName: "Default",
            isIPhone: true,
            isFoldable: true
        ), 0)
        XCTAssertEqual(WidgetCanvasView.portraitAspectRatioOverride(
            forProfileName: nil,
            isIPhone: true,
            isFoldable: false
        ), 0)
    }

    func testWidgetCanvasResolvedFrameRespectsOrientationAndOverride() {
        let portraitBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let landscapeBounds = CGRect(x: 0, y: 0, width: 844, height: 390)

        // Standalone portrait custom profile on portrait iPhone uses full bounds (override = 0)
        let customPortrait = WidgetCanvasView.resolvedFrame(
            in: portraitBounds,
            orientation: .portrait,
            portraitAspectRatioOverride: 0
        )
        XCTAssertEqual(customPortrait, portraitBounds)

        // Default layout on portrait iPhone uses 4:7 bottom-aligned frame
        let defaultPortrait = WidgetCanvasView.resolvedFrame(
            in: portraitBounds,
            orientation: .landscape,
            portraitAspectRatioOverride: 4.0 / 7.0
        )
        let expectedHeight: CGFloat = 390.0 / (4.0 / 7.0)
        XCTAssertEqual(defaultPortrait.width, 390, accuracy: 0.01)
        XCTAssertEqual(defaultPortrait.height, expectedHeight, accuracy: 0.01)
        XCTAssertEqual(defaultPortrait.maxY, 844, accuracy: 0.01)

        // Landscape orientation ignores portrait override even for Default
        let defaultLandscape = WidgetCanvasView.resolvedFrame(
            in: landscapeBounds,
            orientation: .landscape,
            portraitAspectRatioOverride: 4.0 / 7.0
        )
        XCTAssertEqual(defaultLandscape, landscapeBounds)
    }

    // MARK: - 3.4 Layout Save Confirmation & Embedding Persistence

    func testLayoutSaveConfirmationDelaysEmbeddingPersistenceUntilConfirmed() {
        var state = LayoutSaveConfirmationState(
            targetProfileName: "Action RPG",
            originalEmbedWithDefaultLayout: false,
            pendingEmbedWithDefaultLayout: false,
            saveSucceeded: true,
            generation: 1
        )
        XCTAssertFalse(state.shouldPersistEmbedding(currentSelectedProfileName: "Action RPG", currentPersistedEmbedding: false))

        // First toggle changes only pending state
        state.toggleEmbedding()
        XCTAssertTrue(state.pendingEmbedWithDefaultLayout)
        XCTAssertTrue(state.shouldPersistEmbedding(currentSelectedProfileName: "Action RPG", currentPersistedEmbedding: false))

        // Second toggle reverts back to original -> no redundant persistence on confirm
        state.toggleEmbedding()
        XCTAssertFalse(state.pendingEmbedWithDefaultLayout)
        XCTAssertFalse(state.shouldPersistEmbedding(currentSelectedProfileName: "Action RPG", currentPersistedEmbedding: false))
    }

    func testLayoutSaveConfirmationBlocksPersistenceOnFailureProfileSwitchOrDefault() {
        var failedState = LayoutSaveConfirmationState(
            targetProfileName: "Default",
            originalEmbedWithDefaultLayout: false,
            pendingEmbedWithDefaultLayout: false,
            saveSucceeded: false,
            generation: 1
        )
        failedState.toggleEmbedding()
        XCTAssertFalse(failedState.pendingEmbedWithDefaultLayout)
        XCTAssertFalse(failedState.shouldPersistEmbedding(currentSelectedProfileName: "Default", currentPersistedEmbedding: false))

        var customState = LayoutSaveConfirmationState(
            targetProfileName: "Profile A",
            originalEmbedWithDefaultLayout: false,
            pendingEmbedWithDefaultLayout: false,
            saveSucceeded: true,
            generation: 2
        )
        customState.toggleEmbedding()
        // If active profile switched before confirmation, must NOT persist onto the new profile
        XCTAssertFalse(customState.shouldPersistEmbedding(currentSelectedProfileName: "Profile B", currentPersistedEmbedding: false))
        XCTAssertFalse(customState.shouldPersistEmbedding(currentSelectedProfileName: "Default", currentPersistedEmbedding: false))
        XCTAssertFalse(customState.shouldPersistEmbedding(currentSelectedProfileName: nil, currentPersistedEmbedding: false))
    }

    // MARK: - 3.5 Stable Profile Selection Resolution

    func testProfileSelectionResolverPrefersStableNameOverShiftedIndex() {
        // User selected "My Custom" at index 1; after template update, new templates shifted it to index 3.
        let updatedNames = ["Default", "Pencil Pro", "Template 2", "My Custom"]
        let resolved = OSCProfileSelectionResolver.resolveSelectedIndex(
            in: updatedNames,
            preferredName: "My Custom",
            fallbackIndex: 1
        )
        XCTAssertEqual(resolved, 3)
    }

    func testProfileSelectionResolverHandlesMissingNameOutOfBoundsAndEmptyList() {
        let names = ["Default", "Custom A", "Custom B"]

        // Name deleted/renamed -> valid fallback index
        XCTAssertEqual(OSCProfileSelectionResolver.resolveSelectedIndex(
            in: names,
            preferredName: "Deleted Profile",
            fallbackIndex: 1
        ), 1)

        // Name missing and fallback index out of bounds -> falls back to Default
        XCTAssertEqual(OSCProfileSelectionResolver.resolveSelectedIndex(
            in: ["Custom A", "Default", "Custom B"],
            preferredName: "Deleted Profile",
            fallbackIndex: 99
        ), 1)

        // Negative fallback index and no Default -> index 0
        XCTAssertEqual(OSCProfileSelectionResolver.resolveSelectedIndex(
            in: ["Only Custom"],
            preferredName: nil,
            fallbackIndex: -1
        ), 0)

        // Empty list -> nil safely
        XCTAssertNil(OSCProfileSelectionResolver.resolveSelectedIndex(
            in: [],
            preferredName: "Default",
            fallbackIndex: 0
        ))
    }
}
