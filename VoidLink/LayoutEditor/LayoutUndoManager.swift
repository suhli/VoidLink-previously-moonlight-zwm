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

public struct LayoutWidgetUndoRecord: Equatable {
    public let sequence: Int16
    public let zIndex: Int
    public let isHidden: Bool
    public let storedCenter: CGPoint
    public let encodedButtonState: Data

    public init(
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

public struct LayoutLegacyLayerUndoRecord: Equatable {
    public let name: String
    public let position: CGPoint
    public let isHidden: Bool
    public let sizeFactor: CGFloat
    public let opacity: Float
    public let vibrationStyle: UInt8

    public init(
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

public struct LayoutEditorSnapshot: Equatable {
    public let actionName: String
    public let widgets: [LayoutWidgetUndoRecord]
    public let legacyLayers: [LayoutLegacyLayerUndoRecord]
    public let unfoldedExclusiveFolderSequence: Int16
    public let postExclusiveUnfoldedSequences: Set<Int16>
    public let selectedWidgetSequence: Int16?
    public let selectedLegacyLayerName: String?

    public init(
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
    public func hasSameLayoutContent(as other: LayoutEditorSnapshot) -> Bool {
        widgets == other.widgets
            && legacyLayers == other.legacyLayers
            && unfoldedExclusiveFolderSequence == other.unfoldedExclusiveFolderSequence
            && postExclusiveUnfoldedSequences == other.postExclusiveUnfoldedSequences
    }
}

/// Lightweight snapshot-based unified undo manager for the layout editor.
/// Supports discrete edits (add, delete, config, Z-order, folder actions) and coalesced continuous
/// edits (drag, two-finger pinch resize, slider adjustment) with bounded capacity and re-entrancy protection.
public final class LayoutUndoManager {
    public let maxHistoryCount: Int
    private var undoStack: [LayoutEditorSnapshot] = []
    private var pendingContinuousBeforeSnapshot: LayoutEditorSnapshot?
    public private(set) var isRestoring: Bool = false

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public var historyCount: Int {
        undoStack.count
    }

    public init(maxHistoryCount: Int = 50) {
        self.maxHistoryCount = max(1, maxHistoryCount)
    }

    /// Records a discrete snapshot taken immediately BEFORE mutating the layout.
    public func recordBeforeChange(_ snapshot: LayoutEditorSnapshot) {
        guard !isRestoring else { return }
        if let top = undoStack.last, top.hasSameLayoutContent(as: snapshot) {
            return
        }
        undoStack.append(snapshot)
        trimIfNeeded()
    }

    /// Starts a continuous operation (drag, pinch resize, or slider adjustment).
    /// Only one undo entry will be recorded when `commitContinuousEdit(afterSnapshot:)` detects a real change.
    public func beginContinuousEdit(beforeSnapshot: LayoutEditorSnapshot) {
        guard !isRestoring else { return }
        if pendingContinuousBeforeSnapshot == nil {
            pendingContinuousBeforeSnapshot = beforeSnapshot
        }
    }

    /// Commits a continuous operation if `afterSnapshot` differs from the captured pre-edit state.
    @discardableResult
    public func commitContinuousEdit(afterSnapshot: LayoutEditorSnapshot) -> Bool {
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
        return true
    }

    public func cancelContinuousEdit() {
        pendingContinuousBeforeSnapshot = nil
    }

    /// Pops the latest snapshot and runs `restore` while `isRestoring == true` so restoration never
    /// creates a new undo record.
    @discardableResult
    public func performUndo(_ restore: (LayoutEditorSnapshot) -> Void) -> LayoutEditorSnapshot? {
        guard !isRestoring, let snapshot = undoStack.popLast() else {
            return nil
        }
        pendingContinuousBeforeSnapshot = nil
        isRestoring = true
        defer { isRestoring = false }
        restore(snapshot)
        return snapshot
    }

    public func clear() {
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
