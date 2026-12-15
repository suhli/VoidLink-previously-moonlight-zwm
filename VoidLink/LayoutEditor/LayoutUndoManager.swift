//
//  LayoutUndoManager.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation
import CoreGraphics

// MARK: - Unified Layout Snapshot Undo Records

struct LayoutWidgetUndoRecord: Equatable {
    let sequence: Int16
    let zIndex: Int
    let isHidden: Bool
    let storedCenter: CGPoint
    let encodedButtonState: Data

    init(
        sequence: Int16,
        zIndex: Int,
        isHidden: Bool,
        storedCenter: CGPoint,
        encodedButtonState: Data
    ) {
        self.sequence = sequence
        self.zIndex = zIndex
        self.isHidden = isHidden
        self.storedCenter = storedCenter
        self.encodedButtonState = encodedButtonState
    }
}

struct LayoutLegacyLayerUndoRecord: Equatable {
    let name: String
    let position: CGPoint
    let isHidden: Bool
    let sizeFactor: CGFloat
    let opacity: Float
    let vibrationStyle: UInt8

    init(
        name: String,
        position: CGPoint,
        isHidden: Bool,
        sizeFactor: CGFloat,
        opacity: Float,
        vibrationStyle: UInt8
    ) {
        self.name = name
        self.position = position
        self.isHidden = isHidden
        self.sizeFactor = sizeFactor
        self.opacity = opacity
        self.vibrationStyle = vibrationStyle
    }
}

struct LayoutEditorSnapshot: Equatable {
    let actionName: String
    let widgets: [LayoutWidgetUndoRecord]
    let legacyLayers: [LayoutLegacyLayerUndoRecord]
    let unfoldedExclusiveFolderSequence: Int16
    let postExclusiveUnfoldedSequences: Set<Int16>
    let selectedWidgetSequence: Int16?
    let selectedLegacyLayerName: String?

    init(
        actionName: String,
        widgets: [LayoutWidgetUndoRecord],
        legacyLayers: [LayoutLegacyLayerUndoRecord],
        unfoldedExclusiveFolderSequence: Int16 = -1,
        postExclusiveUnfoldedSequences: Set<Int16> = [],
        selectedWidgetSequence: Int16? = nil,
        selectedLegacyLayerName: String? = nil
    ) {
        self.actionName = actionName
        self.widgets = widgets
        self.legacyLayers = legacyLayers
        self.unfoldedExclusiveFolderSequence = unfoldedExclusiveFolderSequence
        self.postExclusiveUnfoldedSequences = postExclusiveUnfoldedSequences
        self.selectedWidgetSequence = selectedWidgetSequence
        self.selectedLegacyLayerName = selectedLegacyLayerName
    }

    /// Compares layout state ignoring `actionName` and selection metadata so no-op drags/sliders
    /// never pollute the undo history.
    func hasSameLayoutContent(as other: LayoutEditorSnapshot) -> Bool {
        widgets == other.widgets
            && legacyLayers == other.legacyLayers
            && unfoldedExclusiveFolderSequence == other.unfoldedExclusiveFolderSequence
            && postExclusiveUnfoldedSequences == other.postExclusiveUnfoldedSequences
    }
}

/// Lightweight snapshot-based unified undo manager for the layout editor.
/// Supports discrete edits (add, delete, config, Z-order, folder actions) and coalesced continuous
/// edits (drag, two-finger pinch resize, slider adjustment) with bounded capacity and re-entrancy protection.
final class LayoutUndoManager {
    let maxHistoryCount: Int
    private var undoStack: [LayoutEditorSnapshot] = []
    private var pendingContinuousBeforeSnapshot: LayoutEditorSnapshot?
    private(set) var isRestoring: Bool = false

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var historyCount: Int {
        undoStack.count
    }

    init(maxHistoryCount: Int = 50) {
        self.maxHistoryCount = max(1, maxHistoryCount)
    }

    /// Records a discrete snapshot taken immediately BEFORE mutating the layout.
    func recordBeforeChange(_ snapshot: LayoutEditorSnapshot) {
        guard !isRestoring else { return }
        if let top = undoStack.last, top.hasSameLayoutContent(as: snapshot) {
            return
        }
        undoStack.append(snapshot)
        trimIfNeeded()
        AppLogger.shared.debug(
            .layoutHistory,
            event: "layout.undo.recorded",
            "Recorded discrete layout undo snapshot",
            fields: [
                "action": .string(snapshot.actionName),
                "history_count": .int(Int64(undoStack.count)),
                "widget_count": .int(Int64(snapshot.widgets.count)),
            ]
        )
    }

    /// Starts a continuous operation (drag, pinch resize, or slider adjustment).
    /// Only one undo entry will be recorded when `commitContinuousEdit(afterSnapshot:)` detects a real change.
    func beginContinuousEdit(beforeSnapshot: LayoutEditorSnapshot) {
        guard !isRestoring else { return }
        if pendingContinuousBeforeSnapshot == nil {
            pendingContinuousBeforeSnapshot = beforeSnapshot
        }
    }

    /// Commits a continuous operation if `afterSnapshot` differs from the captured pre-edit state.
    @discardableResult
    func commitContinuousEdit(afterSnapshot: LayoutEditorSnapshot) -> Bool {
        guard !isRestoring, let before = pendingContinuousBeforeSnapshot else {
            pendingContinuousBeforeSnapshot = nil
            return false
        }
        pendingContinuousBeforeSnapshot = nil
        guard !before.hasSameLayoutContent(as: afterSnapshot) else {
            return false
        }
        undoStack.append(before)
        trimIfNeeded()
        AppLogger.shared.debug(
            .layoutHistory,
            event: "layout.undo.continuous_committed",
            "Committed continuous layout edit snapshot",
            fields: [
                "action": .string(before.actionName),
                "history_count": .int(Int64(undoStack.count)),
            ]
        )
        return true
    }

    func cancelContinuousEdit() {
        pendingContinuousBeforeSnapshot = nil
    }

    /// Pops the latest snapshot and runs `restore` while `isRestoring == true` so restoration never
    /// creates a new undo record.
    @discardableResult
    func performUndo(_ restore: (LayoutEditorSnapshot) -> Void) -> LayoutEditorSnapshot? {
        guard !isRestoring, let snapshot = undoStack.popLast() else {
            return nil
        }
        pendingContinuousBeforeSnapshot = nil
        isRestoring = true
        defer { isRestoring = false }
        restore(snapshot)
        AppLogger.shared.debug(
            .layoutHistory,
            event: "layout.undo.restored",
            "Restored layout undo snapshot",
            fields: [
                "action": .string(snapshot.actionName),
                "remaining_count": .int(Int64(undoStack.count)),
            ]
        )
        return snapshot
    }

    func clear() {
        undoStack.removeAll()
        pendingContinuousBeforeSnapshot = nil
        isRestoring = false
    }

    private func trimIfNeeded() {
        if undoStack.count > maxHistoryCount {
            undoStack.removeFirst(undoStack.count - maxHistoryCount)
        }
    }
}
