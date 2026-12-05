import AppKit
import Combine

@MainActor
final class OutlineDocumentSession: ObservableObject, Identifiable {
    let id: UUID
    let editor: OutlineEditorSession
    let undoManager = UndoManager()
    @Published var document: OutlineMarkdownDocument
    @Published var url: URL?
    @Published var isDeleted = false
    @Published var isSaving = false
    @Published var isClosing = false
    @Published var dismissedCloudConflicts: Set<String> = []
    @Published var externalData: Data?
    private(set) var savedDocument: OutlineTextDocument?
    private(set) var diskData: Data?
    var importedFrom: URL?
    private(set) var importedSource: OutlineImportedSource?
    var suggestedDirectory: URL?
    var isRelocating = false

    init(id: UUID = UUID(), document: OutlineTextDocument = .empty, url: URL? = nil, diskData: Data? = nil) {
        self.id = id
        self.document = OutlineMarkdownDocument(textDocument: document)
        self.url = url
        self.diskData = diskData
        savedDocument = url == nil ? nil : document
        editor = OutlineEditorSession(document: document)
    }

    var isDirty: Bool { document.textDocument != savedDocument }
    var title: String { url?.lastPathComponent ?? importedFrom?.lastPathComponent ?? String(localized: "Untitled") }
    var displayTitle: String { OutlineDocumentDisplayName.name(for: title) }

    func didImport(_ source: OutlineImportedSource, baseline: OutlineTextDocument? = nil) {
        importedSource = source
        importedFrom = source.url
        savedDocument = baseline ?? document.textDocument
        objectWillChange.send()
    }

    func referencesLocation(_ root: URL) -> Bool {
        [url, importedFrom, importedSource?.url, suggestedDirectory].contains {
            guard let location = $0 else { return false }
            return location == root || location.path.hasPrefix(root.path + "/")
        }
    }

    /// Relocation changes identity references, not the document or its saved baseline.
    func relocateReferences(from oldURL: URL, to newURL: URL) {
        func relocated(_ location: URL?) -> URL? {
            guard let location, location == oldURL || location.path.hasPrefix(oldURL.path + "/") else { return nil }
            return URL(fileURLWithPath: newURL.path + location.path.dropFirst(oldURL.path.count))
        }
        if let location = relocated(url) { url = location; isDeleted = false }
        if let location = relocated(importedFrom) { importedFrom = location }
        if var source = importedSource, let location = relocated(source.url) {
            source.url = location
            source.bookmark = OutlineFileAccess.bookmark(location) ?? source.bookmark
            importedSource = source
        }
        if let location = relocated(suggestedDirectory) { suggestedDirectory = location }
        objectWillChange.send()
    }

    func didSave(_ snapshot: OutlineTextDocument, data: Data, to url: URL) {
        savedDocument = snapshot
        diskData = data
        self.url = url
        importedSource = nil
        importedFrom = nil
        isDeleted = false
        externalData = nil
        objectWillChange.send()
    }

    func reload(_ value: OutlineTextDocument, data: Data) {
        savedDocument = value
        diskData = data
        externalData = nil
        isDeleted = false
        replaceDocument(value, actionName: String(localized: "Reload External Changes"))
    }

    func restoreHistory(_ value: OutlineTextDocument) {
        replaceDocument(value, actionName: String(localized: "Restore Version"))
    }

    private func replaceDocument(_ value: OutlineTextDocument, actionName: String) {
        guard value != document.textDocument else { objectWillChange.send(); return }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        let before = snapshot()
        var after = before
        after.textDocument = value
        after.collapsedIDs = value.persistedCollapsedHeadingIDs
        after.editorScope = .document
        after.searchRevealState = .empty
        after.selection = .empty
        apply(after)
        editor.undoCoordinator.registerChange(undoManager: undoManager, undoSnapshot: before,
            redoSnapshot: after, actionName: actionName) { [weak self] in self?.apply($0) }
    }

    private func snapshot() -> OutlineEditorSnapshot {
        .init(textDocument: document.textDocument, collapsedIDs: editor.collapsedIDs,
              searchRevealState: editor.searchSession.revealState, editorScope: editor.editorScope,
              selection: editor.selection)
    }

    private func apply(_ value: OutlineEditorSnapshot) {
        document.textDocument = value.textDocument
        editor.collapsedIDs = value.collapsedIDs
        editor.searchSession = OutlineSearchSession()
        editor.searchSession.revealState = value.searchRevealState
        editor.editorScope = value.editorScope
        editor.selection = value.selection
        editor.selectionRestoreRevision += 1
    }

    func close() {
        undoManager.removeAllActions()
        editor.close()
    }
}

struct OutlineRecoveryRecord: Codable {
    var id: UUID
    var path: String?
    var workspacePath: String?
    var document: OutlineTextDocument
    var importedSource: OutlineImportedSource? = nil
}

struct OutlineSavedVersion: Identifiable, Equatable, Sendable {
    var id: String
    var date: Date
    var url: URL
}
