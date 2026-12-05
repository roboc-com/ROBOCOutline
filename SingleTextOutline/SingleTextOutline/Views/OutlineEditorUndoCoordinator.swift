import Combine
import Foundation
import OSLog

private let undoCoordinatorLogger = Logger(
    subsystem: "com.roboc.apple.RobocOutline",
    category: "Undo"
)

struct OutlineEditorSnapshot: Equatable {
    var textDocument: OutlineTextDocument
    var collapsedIDs: Set<OutlineBlockID>
    var searchRevealState: OutlineSearchRevealState
    var editorScope: OutlineEditorScope
    var selection: OutlineTextEditorSelection

    init(
        textDocument: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>,
        searchRevealState: OutlineSearchRevealState = .empty,
        editorScope: OutlineEditorScope = .document,
        selection: OutlineTextEditorSelection
    ) {
        self.textDocument = textDocument
        self.collapsedIDs = collapsedIDs
        self.searchRevealState = searchRevealState
        self.editorScope = editorScope
        self.selection = selection
    }
}

final class OutlineEditorUndoCoordinator: ObservableObject {
    var textCoalescingInterval: TimeInterval = 1
    var currentDateProvider: () -> Date = Date.init

    private var applySnapshot: ((OutlineEditorSnapshot) -> Void)?
    private var activeTextCoalescing: TextCoalescingState?

    func breakTextCoalescing() {
        activeTextCoalescing = nil
    }

    func clearSession() {
        activeTextCoalescing = nil
        applySnapshot = nil
    }

    func registerChange(
        undoManager: UndoManager?,
        undoSnapshot: OutlineEditorSnapshot,
        redoSnapshot: OutlineEditorSnapshot,
        actionName: String,
        apply: @escaping (OutlineEditorSnapshot) -> Void
    ) {
        activeTextCoalescing = nil

        guard let undoManager else {
            undoCoordinatorLogger.info("coordinator.registerChange skipped missingUndoManager action=\(actionName, privacy: .public)")
            return
        }

        undoCoordinatorLogger.debug("coordinator.registerChange action=\(actionName, privacy: .public) undo=\(undoSnapshot.telemetrySummary, privacy: .public) redo=\(redoSnapshot.telemetrySummary, privacy: .public)")
        registerUndo(
            UndoRegistration(
                undoSnapshot: undoSnapshot,
                redoSnapshot: redoSnapshot,
                actionName: actionName
            ),
            undoManager: undoManager,
            apply: apply
        )
    }

    func registerTextChange(
        undoManager: UndoManager?,
        undoSnapshot: OutlineEditorSnapshot,
        redoSnapshot: OutlineEditorSnapshot,
        changedBlockID: OutlineBlockID? = nil,
        actionName: String,
        apply: @escaping (OutlineEditorSnapshot) -> Void
    ) {
        guard let undoManager else {
            activeTextCoalescing = nil
            undoCoordinatorLogger.info("coordinator.registerTextChange skipped missingUndoManager action=\(actionName, privacy: .public)")
            return
        }

        guard let key = textCoalescingKey(
            from: undoSnapshot,
            to: redoSnapshot,
            changedBlockID: changedBlockID
        ) else {
            undoCoordinatorLogger.debug("coordinator.registerTextChange fallbackRegular action=\(actionName, privacy: .public) undo=\(undoSnapshot.telemetrySummary, privacy: .public) redo=\(redoSnapshot.telemetrySummary, privacy: .public)")
            registerChange(
                undoManager: undoManager,
                undoSnapshot: undoSnapshot,
                redoSnapshot: redoSnapshot,
                actionName: actionName,
                apply: apply
            )
            return
        }

        let now = currentDateProvider()
        if let activeTextCoalescing,
           activeTextCoalescing.key == key,
           canCoalesceTextChange(
            activeTextCoalescing.registration,
            withUndoSnapshot: undoSnapshot,
            key: key
           ),
           now.timeIntervalSince(activeTextCoalescing.lastEditDate) <= textCoalescingInterval {
            activeTextCoalescing.registration.redoSnapshot = redoSnapshot
            undoCoordinatorLogger.debug("coordinator.registerTextChange coalesced block=\(key.blockID.rawValue, privacy: .public) elapsed=\(now.timeIntervalSince(activeTextCoalescing.lastEditDate), privacy: .public) redo=\(redoSnapshot.telemetrySummary, privacy: .public)")
            self.activeTextCoalescing = TextCoalescingState(
                key: key,
                registration: activeTextCoalescing.registration,
                lastEditDate: now
            )
            applySnapshot = apply
            return
        }

        let registration = UndoRegistration(
            undoSnapshot: undoSnapshot,
            redoSnapshot: redoSnapshot,
            actionName: actionName
        )
        undoCoordinatorLogger.debug("coordinator.registerTextChange newStep block=\(key.blockID.rawValue, privacy: .public) undo=\(undoSnapshot.telemetrySummary, privacy: .public) redo=\(redoSnapshot.telemetrySummary, privacy: .public)")
        registerUndo(registration, undoManager: undoManager, apply: apply)
        activeTextCoalescing = TextCoalescingState(
            key: key,
            registration: registration,
            lastEditDate: now
        )
    }

    private func registerUndo(
        _ registration: UndoRegistration,
        undoManager: UndoManager,
        apply: @escaping (OutlineEditorSnapshot) -> Void
    ) {
        applySnapshot = apply
        undoCoordinatorLogger.debug("coordinator.registerUndo action=\(registration.actionName, privacy: .public) undo=\(registration.undoSnapshot.telemetrySummary, privacy: .public) redo=\(registration.redoSnapshot.telemetrySummary, privacy: .public)")
        undoManager.registerUndo(withTarget: self) { target in
            target.activeTextCoalescing = nil
            undoCoordinatorLogger.info("coordinator.applyUndo action=\(registration.actionName, privacy: .public) target=\(registration.undoSnapshot.telemetrySummary, privacy: .public) redoWillBecome=\(registration.redoSnapshot.telemetrySummary, privacy: .public)")
            target.applySnapshot?(registration.undoSnapshot)
            target.registerUndo(
                UndoRegistration(
                    undoSnapshot: registration.redoSnapshot,
                    redoSnapshot: registration.undoSnapshot,
                    actionName: registration.actionName
                ),
                undoManager: undoManager,
                apply: apply
            )
        }
        undoManager.setActionName(registration.actionName)
    }

    private func textCoalescingKey(
        from undoSnapshot: OutlineEditorSnapshot,
        to redoSnapshot: OutlineEditorSnapshot,
        changedBlockID: OutlineBlockID?
    ) -> TextCoalescingKey? {
        guard undoSnapshot.collapsedIDs == redoSnapshot.collapsedIDs,
              undoSnapshot.searchRevealState == redoSnapshot.searchRevealState,
              undoSnapshot.editorScope == redoSnapshot.editorScope,
              undoSnapshot.selection.segments.isEmpty,
              redoSnapshot.selection.segments.isEmpty
        else {
            return nil
        }

        let resolvedChangedBlockID: OutlineBlockID
        let trustsMutationDescriptor: Bool
        if let changedBlockID {
            resolvedChangedBlockID = changedBlockID
            trustsMutationDescriptor = true
        } else {
            guard let detectedBlockID = changedTextOnlyBlockID(
                from: undoSnapshot.textDocument,
                to: redoSnapshot.textDocument
            ) else {
                return nil
            }
            resolvedChangedBlockID = detectedBlockID
            trustsMutationDescriptor = false
        }
        guard cursorBelongsToChangedBlock(
            undoSnapshot.selection.cursor,
            changedBlockID: resolvedChangedBlockID
        ), cursorBelongsToChangedBlock(
            redoSnapshot.selection.cursor,
            changedBlockID: resolvedChangedBlockID
        ) else {
            return nil
        }

        return TextCoalescingKey(
            blockID: resolvedChangedBlockID,
            trustsMutationDescriptor: trustsMutationDescriptor
        )
    }

    private func canCoalesceTextChange(
        _ registration: UndoRegistration,
        withUndoSnapshot undoSnapshot: OutlineEditorSnapshot,
        key: TextCoalescingKey
    ) -> Bool {
        if key.trustsMutationDescriptor {
            guard registration.redoSnapshot.collapsedIDs == undoSnapshot.collapsedIDs,
                  registration.redoSnapshot.searchRevealState == undoSnapshot.searchRevealState,
                  registration.redoSnapshot.editorScope == undoSnapshot.editorScope,
                  registration.redoSnapshot.selection.segments.isEmpty,
                  undoSnapshot.selection.segments.isEmpty
            else {
                return false
            }
            return cursorIsUnmovedOrMissing(
                from: registration.redoSnapshot.selection.cursor,
                to: undoSnapshot.selection.cursor,
                changedBlockID: key.blockID
            )
        }

        if registration.redoSnapshot == undoSnapshot {
            return true
        }

        if registration.redoSnapshot.textDocument == undoSnapshot.textDocument &&
            registration.redoSnapshot.collapsedIDs == undoSnapshot.collapsedIDs &&
            registration.redoSnapshot.searchRevealState == undoSnapshot.searchRevealState &&
            registration.redoSnapshot.editorScope == undoSnapshot.editorScope &&
            registration.redoSnapshot.selection.segments.isEmpty &&
            undoSnapshot.selection.segments.isEmpty {
            return cursorIsUnmovedOrMissing(
                from: registration.redoSnapshot.selection.cursor,
                to: undoSnapshot.selection.cursor,
                changedBlockID: key.blockID
            )
        }

        return registration.undoSnapshot.textDocument == undoSnapshot.textDocument &&
            registration.undoSnapshot.collapsedIDs == undoSnapshot.collapsedIDs &&
            registration.undoSnapshot.searchRevealState == undoSnapshot.searchRevealState &&
            registration.undoSnapshot.editorScope == undoSnapshot.editorScope &&
            registration.undoSnapshot.selection.segments.isEmpty &&
            undoSnapshot.selection.segments.isEmpty &&
            cursorBelongsToChangedBlock(registration.undoSnapshot.selection.cursor, changedBlockID: key.blockID) &&
            cursorBelongsToChangedBlock(undoSnapshot.selection.cursor, changedBlockID: key.blockID)
    }

    private func cursorBelongsToChangedBlock(
        _ cursor: OutlineTextCursor?,
        changedBlockID: OutlineBlockID
    ) -> Bool {
        cursor?.blockID == nil || cursor?.blockID == changedBlockID
    }

    private func cursorIsUnmovedOrMissing(
        from previousCursor: OutlineTextCursor?,
        to currentCursor: OutlineTextCursor?,
        changedBlockID: OutlineBlockID
    ) -> Bool {
        guard cursorBelongsToChangedBlock(previousCursor, changedBlockID: changedBlockID),
              cursorBelongsToChangedBlock(currentCursor, changedBlockID: changedBlockID)
        else {
            return false
        }

        guard let previousCursor, let currentCursor else {
            return true
        }

        return previousCursor == currentCursor
    }

    private func changedTextOnlyBlockID(
        from before: OutlineTextDocument,
        to after: OutlineTextDocument
    ) -> OutlineBlockID? {
        guard before.schemaVersion == after.schemaVersion,
              before.blocks.count == after.blocks.count
        else {
            return nil
        }

        var changedBlockID: OutlineBlockID?
        for (beforeBlock, afterBlock) in zip(before.blocks, after.blocks) {
            guard beforeBlock.id == afterBlock.id,
                  beforeBlock.kind == afterBlock.kind,
                  beforeBlock.level == afterBlock.level,
                  beforeBlock.source == afterBlock.source
            else {
                return nil
            }

            guard beforeBlock.text != afterBlock.text else {
                continue
            }

            guard changedBlockID == nil else {
                return nil
            }
            changedBlockID = beforeBlock.id
        }

        return changedBlockID
    }

    private struct TextCoalescingKey: Equatable {
        var blockID: OutlineBlockID
        var trustsMutationDescriptor: Bool
    }

    private struct TextCoalescingState {
        var key: TextCoalescingKey
        var registration: UndoRegistration
        var lastEditDate: Date
    }

    private final class UndoRegistration {
        let undoSnapshot: OutlineEditorSnapshot
        var redoSnapshot: OutlineEditorSnapshot
        let actionName: String

        init(
            undoSnapshot: OutlineEditorSnapshot,
            redoSnapshot: OutlineEditorSnapshot,
            actionName: String
        ) {
            self.undoSnapshot = undoSnapshot
            self.redoSnapshot = redoSnapshot
            self.actionName = actionName
        }
    }
}

extension OutlineEditorSnapshot {
    var telemetrySummary: String {
        let cursorDescription: String
        if let cursor = selection.cursor {
            cursorDescription = "\(cursor.blockID.rawValue):\(cursor.offset)"
        } else {
            cursorDescription = "nil"
        }

        return "blocks=\(textDocument.blocks.count),collapsed=\(collapsedIDs.count),scope=\(editorScope.telemetryDescription),cursor=\(cursorDescription),segments=\(selection.segments.count)"
    }
}

private extension OutlineEditorScope {
    var telemetryDescription: String {
        switch self {
        case .document:
            return "document"
        case .headingSubtree(let id):
            return "heading:\(id.rawValue)"
        }
    }
}
