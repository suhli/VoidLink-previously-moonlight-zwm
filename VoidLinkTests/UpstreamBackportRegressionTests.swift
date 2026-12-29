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

import UIKit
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

    // MARK: - Layout Group ID & Rotation Persistence

    func testButtonStateNormalizesGroupIDAndRotationDegrees() {
        XCTAssertNil(OnScreenButtonState.normalizedLayoutGroupID(nil))
        XCTAssertNil(OnScreenButtonState.normalizedLayoutGroupID(""))
        XCTAssertNil(OnScreenButtonState.normalizedLayoutGroupID("   \n\t "))
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutGroupID("  grp-abxy  "), "grp-abxy")

        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(0), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(-0.0), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(45), 45, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(-45), -45, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(180), 180, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(-180), 180, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(270), -90, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(360), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(-405), -45, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(.nan), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(.infinity), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(-.infinity), 0, accuracy: 0.0001)
        XCTAssertEqual(OnScreenButtonState.normalizedLayoutRotationDegrees(0.00001), 0, accuracy: 0.0001)
    }

    func testButtonStateSecureCodingRoundTripAndLegacyDefaults() throws {
        let state = OnScreenButtonState(buttonName: "A", buttonType: 1, andPosition: CGPoint(x: 0.5, y: 0.5))
        state.layoutGroupID = "  group-face-buttons  "
        state.layoutRotationDegrees = 315.0 // normalizes to -45.0

        XCTAssertEqual(state.layoutGroupID, "group-face-buttons")
        XCTAssertEqual(state.layoutRotationDegrees, -45.0, accuracy: 0.0001)

        let archived = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
        let manager = OSCProfilesManager.sharedManager(CGRect(x: 0, y: 0, width: 844, height: 390))
        let decoded = manager.unarchiveButtonStateEncoded(archived)

        XCTAssertEqual(decoded.name, "A")
        XCTAssertEqual(decoded.layoutGroupID, "group-face-buttons")
        XCTAssertEqual(decoded.layoutRotationDegrees, -45.0, accuracy: 0.0001)

        // Default / omitted keys (equivalent to pre-group/rotation legacy archives) decode safely to nil / 0.
        let legacyState = OnScreenButtonState(buttonName: "aButton", buttonType: 0, andPosition: CGPoint(x: 0.8, y: 0.7))
        legacyState.layoutGroupID = "   "
        legacyState.layoutRotationDegrees = 360.0
        let legacyArchived = try NSKeyedArchiver.archivedData(withRootObject: legacyState, requiringSecureCoding: true)
        let legacyDecoded = manager.unarchiveButtonStateEncoded(legacyArchived)

        XCTAssertEqual(legacyDecoded.name, "aButton")
        XCTAssertNil(legacyDecoded.layoutGroupID)
        XCTAssertEqual(legacyDecoded.layoutRotationDegrees, 0.0, accuracy: 0.0001)
    }

    func testOSCProfileArchiveAndMutableCopyPreserveGroupIDAndRotation() throws {
        let state = OnScreenButtonState(buttonName: "L1", buttonType: 1, andPosition: CGPoint(x: 0.2, y: 0.2))
        state.layoutGroupID = "shoulders-1"
        state.layoutRotationDegrees = 22.5
        let encodedState = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)

        let profile = OSCProfile(name: "GroupedTest", buttonStates: NSMutableArray(object: encodedState), isSelected: true)
        let copied = try XCTUnwrap(profile.mutableCopy() as? OSCProfile)
        let profileData = try NSKeyedArchiver.archivedData(withRootObject: copied, requiringSecureCoding: true)
        let allowedClasses: [AnyClass] = [
            NSString.self,
            NSData.self,
            NSMutableData.self,
            NSMutableArray.self,
            OSCProfile.self,
            OnScreenButtonState.self,
        ]
        let decodedProfile = try XCTUnwrap(
            NSKeyedUnarchiver.unarchivedObject(ofClasses: allowedClasses, from: profileData) as? OSCProfile
        )

        let decodedStateData = try XCTUnwrap(decodedProfile.buttonStatesEncoded.firstObject as? Data)
        let manager = OSCProfilesManager.sharedManager(.zero)
        let decodedState = manager.unarchiveButtonStateEncoded(decodedStateData)

        XCTAssertEqual(decodedState.layoutGroupID, "shoulders-1")
        XCTAssertEqual(decodedState.layoutRotationDegrees, 22.5, accuracy: 0.0001)
    }

    func testCALayerLayoutMetadataExtensionAndStateBridge() {
        let layer = CALayer()
        XCTAssertNil(layer.layoutGroupID)
        XCTAssertEqual(layer.layoutRotationDegrees, 0, accuracy: 0.0001)
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))

        let state = OnScreenButtonState(buttonName: "dPad", buttonType: 0, andPosition: CGPoint(x: 0.25, y: 0.65))
        state.layoutGroupID = "legacy-dpad-group"
        state.layoutRotationDegrees = 30.0

        layer.applyLayoutMetadata(from: state)
        XCTAssertEqual(layer.layoutGroupID, "legacy-dpad-group")
        XCTAssertEqual(layer.layoutRotationDegrees, 30.0, accuracy: 0.0001)
        let expectedRadians = CGFloat(30.0 * .pi / 180.0)
        XCTAssertEqual(layer.transform.m11, cos(expectedRadians), accuracy: 0.0001)
        XCTAssertEqual(layer.transform.m12, sin(expectedRadians), accuracy: 0.0001)
        XCTAssertEqual(layer.transform.m21, -sin(expectedRadians), accuracy: 0.0001)
        XCTAssertEqual(layer.transform.m22, cos(expectedRadians), accuracy: 0.0001)

        let roundTripped = OnScreenButtonState(buttonName: "dPad", buttonType: 0, andPosition: .zero)
        layer.copyLayoutMetadata(to: roundTripped)
        XCTAssertEqual(roundTripped.layoutGroupID, "legacy-dpad-group")
        XCTAssertEqual(roundTripped.layoutRotationDegrees, 30.0, accuracy: 0.0001)

        layer.layoutRotationDegrees = 315.0
        XCTAssertEqual(layer.layoutRotationDegrees, -45.0, accuracy: 0.0001)
        let neg45 = CGFloat(-45.0 * .pi / 180.0)
        XCTAssertEqual(layer.transform.m11, cos(neg45), accuracy: 0.0001)
        XCTAssertEqual(layer.transform.m12, sin(neg45), accuracy: 0.0001)

        layer.layoutRotationDegrees = 360.0
        layer.layoutGroupID = "  "
        XCTAssertNil(layer.layoutGroupID)
        XCTAssertEqual(layer.layoutRotationDegrees, 0, accuracy: 0.0001)
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
    }

    func testWidgetVectorRotationPreservesScreenDirectionAcrossRotations() {
        // Screen-up drag is (0, -10). For a widget rotated +90 deg clockwise,
        // local coordinates see (-10, 0); rotating back to screen space must recover (0, -10).
        let localAt90 = OnScreenWidgetView.rotateVectorToLocalSpace(CGVector(dx: 0, dy: -10), degrees: 90)
        XCTAssertEqual(localAt90.dx, -10, accuracy: 0.0001)
        XCTAssertEqual(localAt90.dy, 0, accuracy: 0.0001)

        let recoveredAt90 = OnScreenWidgetView.rotateVectorToScreenSpace(localAt90, degrees: 90)
        XCTAssertEqual(recoveredAt90.dx, 0, accuracy: 0.0001)
        XCTAssertEqual(recoveredAt90.dy, -10, accuracy: 0.0001)

        for angle: CGFloat in [0, 30, -45, 90, -135, 180] {
            let screenVec = CGVector(dx: 7.5, dy: -12.25)
            let localVec = OnScreenWidgetView.rotateVectorToLocalSpace(screenVec, degrees: angle)
            let roundTrip = OnScreenWidgetView.rotateVectorToScreenSpace(localVec, degrees: angle)
            XCTAssertEqual(roundTrip.dx, screenVec.dx, accuracy: 0.0001)
            XCTAssertEqual(roundTrip.dy, screenVec.dy, accuracy: 0.0001)
        }
    }

    @MainActor
    func testWidgetViewRotationTransformResizeAndArchiveNormalization() throws {
        let previousEditMode = OnScreenWidgetView.editMode
        defer {
            OnScreenWidgetView.clearMappings()
            OnScreenWidgetView.editMode = previousEditMode
        }
        OnScreenWidgetView.editMode = false

        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 844, height: 390))
        let profile = OSCProfile(name: "WidgetRotateTest", buttonStates: NSMutableArray(), isSelected: true)
        let widget = try XCTUnwrap(OnScreenWidgetView.widget(cmdString: "A", buttonLabel: "A", shape: "round", profile: profile))
        canvas.addSubview(widget)
        widget.editorLayoutBounds = canvas.bounds
        widget.setLocation(position: CGPoint(x: 422, y: 195))
        widget.resizeWidgetView()

        let unrotatedBoundsSize = widget.bounds.size
        XCTAssertGreaterThan(unrotatedBoundsSize.width, 0)

        widget.layoutGroupID = "abxy-diamond"
        widget.layoutRotationDegrees = 45
        XCTAssertEqual(widget.layoutGroupID, "abxy-diamond")
        XCTAssertEqual(widget.layoutRotationDegrees, 45, accuracy: 0.0001)
        XCTAssertEqual(widget.transform.a, cos(.pi / 4), accuracy: 0.0001)
        XCTAssertEqual(widget.transform.b, sin(.pi / 4), accuracy: 0.0001)

        // Updating from a non-zero angle to values that normalize inside didSet (315 -> -45, -180 -> 180,
        // 360 -> 0, NaN -> 0) must still apply the updated transform rather than leaving the old transform.
        widget.layoutRotationDegrees = 315
        XCTAssertEqual(widget.layoutRotationDegrees, -45, accuracy: 0.0001)
        XCTAssertEqual(widget.transform.a, cos(-.pi / 4), accuracy: 0.0001)
        XCTAssertEqual(widget.transform.b, sin(-.pi / 4), accuracy: 0.0001)

        widget.layoutRotationDegrees = -180
        XCTAssertEqual(widget.layoutRotationDegrees, 180, accuracy: 0.0001)
        XCTAssertEqual(widget.transform.a, -1, accuracy: 0.0001)
        XCTAssertEqual(widget.transform.b, 0, accuracy: 0.0001)

        widget.layoutRotationDegrees = 360
        XCTAssertEqual(widget.layoutRotationDegrees, 0, accuracy: 0.0001)
        XCTAssertEqual(widget.transform, .identity)

        widget.layoutRotationDegrees = 30
        XCTAssertEqual(widget.transform.a, cos(.pi / 6), accuracy: 0.0001)
        widget.layoutRotationDegrees = .nan
        XCTAssertEqual(widget.layoutRotationDegrees, 0, accuracy: 0.0001)
        XCTAssertEqual(widget.transform, .identity)

        widget.layoutRotationDegrees = 45
        XCTAssertEqual(widget.transform.a, cos(.pi / 4), accuracy: 0.0001)
        XCTAssertEqual(widget.transform.b, sin(.pi / 4), accuracy: 0.0001)

        // Resizing while rotated must keep unrotated bounds, round cornerRadius, center, and rotation transform.
        widget.resizeWidgetView()
        XCTAssertEqual(widget.bounds.size.width, unrotatedBoundsSize.width, accuracy: 0.5)
        XCTAssertEqual(widget.bounds.size.height, unrotatedBoundsSize.height, accuracy: 0.5)
        XCTAssertEqual(widget.layer.cornerRadius, widget.bounds.width / 2, accuracy: 0.01)
        XCTAssertEqual(widget.center.x, 422, accuracy: 0.01)
        XCTAssertEqual(widget.center.y, 195, accuracy: 0.01)
        XCTAssertEqual(widget.transform.a, cos(.pi / 4), accuracy: 0.0001)
        XCTAssertEqual(widget.transform.b, sin(.pi / 4), accuracy: 0.0001)

        // Archiving must normalize unrotated bounds/center and persist group ID + rotation.
        let manager = OSCProfilesManager.sharedManager(canvas.bounds)
        let archived = try XCTUnwrap(manager.archiveButtonState(for: widget))
        let decoded = manager.unarchiveButtonStateEncoded(archived)
        XCTAssertEqual(decoded.layoutGroupID, "abxy-diamond")
        XCTAssertEqual(decoded.layoutRotationDegrees, 45, accuracy: 0.0001)
        XCTAssertEqual(decoded.position.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.position.y, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.widthFactor, unrotatedBoundsSize.width / 844.0 * 10000.0, accuracy: 2.0)
    }

    @MainActor
    func testImportingProfileIntoFolderRemapsGroupIDsWithoutCollidingWithExistingGroups() throws {
        let previousEditMode = OnScreenWidgetView.editMode
        defer {
            OnScreenWidgetView.clearMappings()
            OnScreenWidgetView.editMode = previousEditMode
        }
        OnScreenWidgetView.clearMappings()
        OnScreenWidgetView.editMode = false

        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 844, height: 390))
        let hostProfile = OSCProfile(name: "Host", buttonStates: NSMutableArray(), isSelected: true)
        let folder = try XCTUnwrap(OnScreenWidgetView.widget(cmdString: "FOLDER", buttonLabel: "Folder", shape: "square", profile: hostProfile))
        folder.sequence = 0
        folder.folded = false
        OnScreenWidgetView.set(widget: folder, for: 0)
        canvas.addSubview(folder)

        let existing = try XCTUnwrap(OnScreenWidgetView.widget(cmdString: "X", buttonLabel: "X", shape: "round", profile: hostProfile))
        existing.sequence = 1
        existing.layoutGroupID = "shared-group"
        OnScreenWidgetView.set(widget: existing, for: 1)
        canvas.addSubview(existing)

        let importedA = OnScreenButtonState(buttonName: "A", buttonType: 1, andPosition: CGPoint(x: 0.3, y: 0.3))
        importedA.sequence = 10
        importedA.parentSequence = -1
        importedA.alias = "A"
        importedA.widgetShape = "round"
        importedA.widthFactor = 1.0
        importedA.heightFactor = 1.0
        importedA.layoutGroupID = "shared-group"
        importedA.layoutRotationDegrees = 15

        let importedB = OnScreenButtonState(buttonName: "B", buttonType: 1, andPosition: CGPoint(x: 0.4, y: 0.3))
        importedB.sequence = 11
        importedB.parentSequence = -1
        importedB.alias = "B"
        importedB.widgetShape = "round"
        importedB.widthFactor = 1.0
        importedB.heightFactor = 1.0
        importedB.layoutGroupID = "shared-group"
        importedB.layoutRotationDegrees = -15

        let encodedA = try NSKeyedArchiver.archivedData(withRootObject: importedA, requiringSecureCoding: true)
        let encodedB = try NSKeyedArchiver.archivedData(withRootObject: importedB, requiringSecureCoding: true)
        let sourceProfile = OSCProfile(name: "Imported", buttonStates: NSMutableArray(array: [encodedA, encodedB]), isSelected: false)

        OnScreenWidgetView.loadWidgets(from: sourceProfile, to: folder) { widget, state in
            canvas.addSubview(widget)
            widget.setLocation(position: CGPoint(x: state.position.x * canvas.bounds.width, y: state.position.y * canvas.bounds.height))
        }

        let importedWidgets = OnScreenWidgetView.mapping.values.filter { $0.parentSequence == folder.sequence }
        XCTAssertEqual(importedWidgets.count, 2)
        let importedGroupIDs = Set(importedWidgets.compactMap(\.layoutGroupID))
        XCTAssertEqual(importedGroupIDs.count, 1)
        XCTAssertNotEqual(importedGroupIDs.first, existing.layoutGroupID)
        let importedRotations = Set(importedWidgets.map { Int(round($0.layoutRotationDegrees)) })
        XCTAssertEqual(importedRotations, Set([15, -15]))
    }
}
