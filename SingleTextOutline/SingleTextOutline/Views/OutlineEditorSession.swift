import SwiftUI

private struct OutlineDocumentUndoManagerKey: EnvironmentKey {
    static let defaultValue: UndoManager? = nil
}

extension EnvironmentValues {
    var outlineDocumentUndoManager: UndoManager? {
        get { self[OutlineDocumentUndoManagerKey.self] }
        set { self[OutlineDocumentUndoManagerKey.self] = newValue }
    }
}

/// A document's editing session outlives the views that display it.
/// Selection does not publish on each caret move; editor rendering owns that path.
final class OutlineEditorSession: ObservableObject {
    private(set) var isClosed = false
    let undoCoordinator = OutlineEditorUndoCoordinator()
    var selection = OutlineTextEditorSelection.empty
    @Published var collapsedIDs: Set<OutlineBlockID>
    @Published var searchSession = OutlineSearchSession()
    @Published var isSearchPresented = false
    @Published var isNavigatorVisible = true
    @Published var navigatorWidth: Double = 220
    @Published var editorScope: OutlineEditorScope = .document
    @Published var navigatorSelectionIDs: Set<OutlineBlockID> = []
    @Published var selectionRestoreRevision = 0
    @Published var editorFocusRequestRevision = 0
    @Published var searchFocusRequestRevision = 0
    @Published var selectionScrollBehavior = OutlineTextSelectionScrollBehavior.revealSelection

    init(document: OutlineTextDocument = .empty) {
        collapsedIDs = document.persistedCollapsedHeadingIDs
    }

    func close() {
        isClosed = true
        undoCoordinator.clearSession()
    }
}
