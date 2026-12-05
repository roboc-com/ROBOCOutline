import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class OutlineWorkspaceSession: ObservableObject, Identifiable {
    let id: UUID
    @Published var root: URL
    let access: OutlineFileAccess
    let history = OutlineWorkspaceFileHistory()
    @Published var metadata: OutlineWorkspaceMetadata
    @Published var state: OutlineWorkspaceMachineState
    @Published var tree: OutlineWorkspaceEntry
    @Published var syncError: String?
    init(root: URL, access: OutlineFileAccess, loaded: OutlineWorkspaceLoaded) {
        self.root = root; self.access = access
        id = UUID(); metadata = loaded.metadata; state = loaded.machine; tree = loaded.tree
    }
}

@MainActor
final class OutlineWorkspaceWindow: ObservableObject, Identifiable {
    let id: UUID
    var workspaceID: UUID?
    @Published var state: OutlineWorkspaceWindowState
    @Published var showingHistory = false
    @Published var showingUnavailable = false
    @Published var selectedPath: String?
    weak var nativeWindow: NSWindow?
    var isClosed = false {
        didSet { if isClosed { pendingFileOpen?.task?.cancel(); pendingFileOpen = nil } }
    }
    var openRequestID = UUID() {
        didSet {
            if let pendingFileOpen, pendingFileOpen.id != openRequestID {
                pendingFileOpen.task?.cancel()
                self.pendingFileOpen = nil
            }
        }
    }
    var pendingFileOpen: OutlinePendingFileOpen?
    var bridge: OutlineWorkspaceWindowBridge?
    let editorViewCache = OutlineEditorViewCache()
    init(state: OutlineWorkspaceWindowState = .init(showsFileTree: false), workspaceID: UUID? = nil) {
        id = state.id; self.state = state; self.workspaceID = workspaceID
    }
}

final class OutlineFileAccess {
    let url: URL
    private let accessing: Bool
    init(url: URL) { self.url = url; accessing = url.startAccessingSecurityScopedResource() }
    deinit { if accessing { url.stopAccessingSecurityScopedResource() } }
    static func bookmark(_ url: URL) -> Data? { try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) }
    static func resolve(_ reference: OutlineWorkspaceReference) throws -> URL {
        guard let bookmark = reference.bookmark else { return URL(fileURLWithPath: reference.path) }
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

struct OutlineWorkspaceReference: Codable, Equatable, Identifiable {
    var path: String
    var bookmark: Data?
    var id: String { path }
}

struct OutlineWorkspaceRegistry: Codable {
    var workspaces: [OutlineWorkspaceReference] = []
    var standaloneWindows: [OutlineWorkspaceWindowState] = []
}

@MainActor
final class OutlineWorkspaceController: ObservableObject {
    static let shared = OutlineWorkspaceController()
    private static let supportedDocumentExtensions: Set<String> = ["robocoutline", "md", "txt"]
    @Published var workspaces: [UUID: OutlineWorkspaceSession] = [:]
    @Published var documents: [UUID: OutlineDocumentSession] = [:]
    @Published var windows: [UUID: OutlineWorkspaceWindow] = [:]
    @Published var unavailable: [OutlineWorkspaceReference] = []
    @Published var fileTreeFocus: UUID?
    @Published var downloadStates: [URL: OutlineCloudFileState] = [:]
    var downloadWaiters: [URL: Int] = [:]
    var openWindow: ((UUID) -> Void)?
    var openUnsupportedFile: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    @Published var activeWindowID: UUID?
    var isTerminating = false
    let repository: OutlineWorkspaceRepository
    let localStore: OutlineLocalDocumentStore
    let defaults: UserDefaults
    var registry: OutlineWorkspaceRegistry
    var started = false
    var subscriptions: [UUID: AnyCancellable] = [:]
    var recoveryTasks: [UUID: Task<Void, Never>] = [:]
    var persistenceTask: Task<Void, Never>?
    var refreshTask: Task<Void, Never>?
    var fileAccess: [UUID: OutlineFileAccess] = [:]
    var presenters: [UUID: OutlineDocumentFilePresenter] = [:]
    var workspacePresenters: [UUID: OutlineDocumentFilePresenter] = [:]
    var reportedWorkspaceErrors: Set<String> = []
    var isRefreshing = false
    var closingDocuments: Set<UUID> = []
    var resolvingConflicts: Set<UUID> = []
    var recoveryWindows: [UUID: UUID] = [:]

    init(defaults: UserDefaults = .standard, localRoot: URL? = nil, cloudFiles: OutlineCloudFileAccess = OutlineCloudFileAccess()) {
        self.defaults = defaults
        let machineID = defaults.string(forKey: "WorkspaceMachineID") ?? UUID().uuidString
        defaults.set(machineID, forKey: "WorkspaceMachineID")
        repository = OutlineWorkspaceRepository(machineID: machineID, cloudFiles: cloudFiles)
        let root = localRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("com.roboc.apple.RobocOutline", isDirectory: true)
        localStore = OutlineLocalDocumentStore(root: root)
        registry = defaults.data(forKey: "WorkspaceRegistry").flatMap { try? JSONDecoder().decode(OutlineWorkspaceRegistry.self, from: $0) } ?? .init()
    }

    deinit { for presenter in Array(presenters.values) + Array(workspacePresenters.values) { NSFileCoordinator.removeFilePresenter(presenter) } }

    var activeWindow: OutlineWorkspaceWindow? { activeWindowID.flatMap { windows[$0] } }
    var activeDocument: OutlineDocumentSession? { activeWindow?.state.selectedDocumentID.flatMap { documents[$0] } }

    func window(_ id: UUID?) -> OutlineWorkspaceWindow {
        if let id, let existing = windows[id] { return existing }
        let model = OutlineWorkspaceWindow(state: .init(id: id ?? UUID(), showsFileTree: false))
        return model
    }

    func show(_ model: OutlineWorkspaceWindow) {
        if windows[model.id] !== model { windows[model.id] = model }
        synchronizeFileSelection(in: model)
        if let native = model.nativeWindow { native.makeKeyAndOrderFront(nil) }
        else { openWindow?(model.id) }
    }

    func start() async {
        guard !started, NSClassFromString("XCTestCase") == nil else { return }
        started = true
        let saved = registry
        for reference in saved.workspaces {
            do { _ = try await openWorkspace(OutlineFileAccess.resolve(reference), restoring: true) }
            catch { unavailable.append(reference) }
        }
        for state in saved.standaloneWindows {
            let window = OutlineWorkspaceWindow(state: .init(id: state.id, showsFileTree: false))
            window.state.headingNavigatorWidth = state.headingNavigatorWidth
            for tab in state.tabs {
                recoveryWindows[tab.documentID] = window.id
                do {
                    if let bookmark = tab.bookmark {
                        let reference = OutlineWorkspaceReference(path: "", bookmark: bookmark)
                        _ = try await openDocument(OutlineFileAccess.resolve(reference), in: window, preview: false, preferredID: tab.documentID, position: tab, openUnsupportedExternally: false)
                    }
                } catch { report(error) }
            }
            if !window.state.tabs.isEmpty || state.tabs.contains(where: { $0.bookmark == nil }) {
                selectDocument(state.selectedDocumentID.flatMap { id in window.state.tabs.contains { $0.documentID == id } ? id : nil } ?? window.state.tabs.first?.documentID, in: window)
                window.state.frame = state.frame
            window.state.fileTreeWidth = state.fileTreeWidth
            window.state.headingNavigatorWidth = state.headingNavigatorWidth
                show(window)
            }
        }
        do {
            for record in try await localStore.recoveryRecords() {
                let alert = NSAlert()
                alert.messageText = String(localized: "Recover Unsaved Changes?")
                alert.informativeText = record.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Untitled")
                alert.addButton(withTitle: String(localized: "Recover"))
                alert.addButton(withTitle: String(localized: "Discard"))
                if await OutlineWorkspaceDialogs.present(alert, on: activeWindow?.nativeWindow) == .alertFirstButtonReturn {
                    await recover(record)
                } else { try await localStore.removeRecovery(record.id) }
            }
        } catch { report(error) }
        if !unavailable.isEmpty { activeWindow?.showingUnavailable = true }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.refreshExternalChanges()
            }
        }
    }

    @discardableResult
    func openWorkspace(_ url: URL, restoring: Bool = false) async throws -> OutlineWorkspaceSession {
        guard !isTerminating else { throw CancellationError() }
        let access = OutlineFileAccess(url: url)
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = workspaces.values.first(where: { $0.root == root }) {
            if let window = windows.values.first(where: { $0.workspaceID == existing.id && $0.state.showsFileTree }) {
                if !restoring { window.state.fileTreeVisible = true }
                show(window)
            }
            else { show(OutlineWorkspaceWindow(state: .init(showsFileTree: true), workspaceID: existing.id)) }
            return existing
        }
        let loaded = try await repository.open(root)
        if workspaces.values.contains(where: { $0.root == root }) { return try await openWorkspace(url, restoring: restoring) }
        let workspace = OutlineWorkspaceSession(root: root, access: access, loaded: loaded)
        workspaces[workspace.id] = workspace
        observeWorkspace(workspace)
        let reference = OutlineWorkspaceReference(path: root.path, bookmark: OutlineFileAccess.bookmark(root))
        registry.workspaces.removeAll { $0.path == root.path }
        registry.workspaces.append(reference)
        unavailable.removeAll { $0.path == root.path }
        let states = restoring && !loaded.machine.windows.isEmpty ? loaded.machine.windows : [.init(showsFileTree: true)]
        let storage = OutlineWorkspaceStorage(root: root, machineID: "")
        for state in states {
            let window: OutlineWorkspaceWindow
            if let welcome = windows.values.first(where: { $0.workspaceID == nil && $0.state.tabs.isEmpty && $0.nativeWindow?.isVisible == true }) {
                welcome.workspaceID = workspace.id
                welcome.state = .init(id: welcome.id, showsFileTree: state.showsFileTree)
                window = welcome
            } else {
                window = OutlineWorkspaceWindow(state: .init(id: windows[state.id] == nil ? state.id : UUID(), showsFileTree: state.showsFileTree), workspaceID: workspace.id)
            }
            window.state.fileTreeVisible = state.fileTreeVisible
            window.state.headingNavigatorVisible = state.headingNavigatorVisible
            window.state.frame = state.frame
            window.state.fileTreeWidth = state.fileTreeWidth
            window.state.headingNavigatorWidth = state.headingNavigatorWidth
            for tab in state.tabs {
                recoveryWindows[tab.documentID] = window.id
                guard let path = tab.relativePath,
                      let documentURL = try? storage.url(for: path),
                      Self.supportedDocumentExtensions.contains(documentURL.pathExtension.lowercased()) else { continue }
                do { _ = try await openDocument(documentURL, in: window, preview: tab.isPreview, preferredID: tab.documentID, position: tab, openUnsupportedExternally: false) }
                catch { report(error) }
            }
            selectDocument(state.selectedDocumentID.flatMap { id in window.state.tabs.contains { $0.documentID == id } ? id : nil } ?? window.state.tabs.first?.documentID, in: window)
            show(window)
        }
        if !loaded.repairedFiles.isEmpty { notifyRepairs(loaded.repairedFiles) }
        persistSoon()
        return workspace
    }

    func chooseFolder() async {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        guard await OutlineWorkspaceDialogs.present(panel, on: activeWindow?.nativeWindow) == .OK, let url = panel.url else { return }
        do { _ = try await openWorkspace(url) } catch { report(error) }
    }

    func chooseDocument(in window: OutlineWorkspaceWindow?) async {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true
        guard await OutlineWorkspaceDialogs.present(panel, on: activeWindow?.nativeWindow) == .OK else { return }
        for url in panel.urls {
            do { _ = try await openDocument(url, in: window?.workspaceID == nil ? window : nil) }
            catch { report(error) }
        }
    }

    @discardableResult
    func focusOpenDocument(at url: URL, preview: Bool) -> OutlineDocumentSession? {
        guard !isTerminating else { return nil }
        let standardized = url.standardizedFileURL
        var existing = documents.values.first { $0.url == standardized || $0.importedFrom == standardized }
        if existing == nil {
            let canonical = standardized.resolvingSymlinksInPath()
            existing = documents.values.first { $0.url == canonical || $0.importedFrom == canonical }
        }
        guard let existing else { return nil }
        focus(existing.id)
        if !preview { pin(existing.id) }
        return existing
    }

    @discardableResult
    func openDocument(_ url: URL, in proposed: OutlineWorkspaceWindow? = nil, preview: Bool = false, preferredID: UUID? = nil, position: OutlineWorkspaceTabState? = nil, openUnsupportedExternally: Bool = true, openingRequestID: UUID? = nil) async throws -> OutlineDocumentSession? {
        try Task.checkCancellation()
        guard !isTerminating, proposed?.isClosed != true else { throw CancellationError() }
        guard openingRequestID == nil || proposed?.openRequestID == openingRequestID else { throw CancellationError() }
        let requestID = openingRequestID ?? UUID()
        proposed?.openRequestID = requestID
        func checkRequest() throws {
            try Task.checkCancellation()
            guard !isTerminating, proposed?.isClosed != true,
                  !preview || proposed == nil || proposed?.openRequestID == requestID else { throw CancellationError() }
        }
        try checkRequest()
        if let existing = focusOpenDocument(at: url, preview: preview) { return existing }
        let access = OutlineFileAccess(url: url)
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let ext = canonical.pathExtension.lowercased()
        guard Self.supportedDocumentExtensions.contains(ext) else {
            if openUnsupportedExternally {
                try await prepareFileForExternalOpen(url)
                try checkRequest()
                openUnsupportedFile(canonical)
            }
            return nil
        }
        let data = try await readFile(url, downloadMissing: true)
        try checkRequest()
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let content = ext == "robocoutline"
            ? try MarkdownOutlineDecoder.decodeDocument(text)
            : PlainTextDocumentDecoder.decode(text)
        if let existing = documents.values.first(where: { $0.url == canonical || $0.importedFrom == canonical }) {
            focus(existing.id)
            if !preview { pin(existing.id) }
            return existing
        }
        guard !isTerminating, proposed?.isClosed != true else { throw CancellationError() }
        let window = proposed ?? OutlineWorkspaceWindow()
        let workspace = window.workspaceID.flatMap { workspaces[$0] }
        var id: UUID
        if let workspace, ext == "robocoutline" { id = try await repository.documentID(canonical, root: workspace.root, preferredID: preferredID) }
        else { id = preferredID ?? UUID() }
        if ext == "robocoutline" { id = try await localStore.documentID(for: canonical, preferredID: id) }
        try checkRequest()
        if let existing = documents[id] {
            if existing.url == canonical { focus(id); if !preview { pin(id) }; return existing }
            if let workspace { id = try await repository.documentID(canonical, root: workspace.root, replace: true) }
            else { id = UUID() }
        }
        if ext == "robocoutline" { try await localStore.recordIdentity(id, url: canonical) }
        guard !isTerminating, proposed?.isClosed != true,
              !preview || proposed == nil || proposed?.openRequestID == requestID else { throw CancellationError() }
        if let existing = documents.values.first(where: { $0.url == canonical || $0.importedFrom == canonical }) {
            focus(existing.id); if !preview { pin(existing.id) }; return existing
        }
        let session = OutlineDocumentSession(id: id, document: content, url: ext == "robocoutline" ? canonical : nil, diskData: ext == "robocoutline" ? data : nil)
        if ext != "robocoutline" { session.didImport(.init(url: canonical, data: data, bookmark: OutlineFileAccess.bookmark(url))) }
        if let oldPreview = window.state.tabs.first(where: \.isPreview)?.documentID, let old = documents[oldPreview], !old.isDirty {
            await removeDocument(oldPreview, from: window, cancelPendingOpen: false)
        }
        guard !isTerminating, !window.isClosed, !preview || proposed == nil || proposed?.openRequestID == requestID else { throw CancellationError() }
        if let existing = documents.values.first(where: { $0.url == canonical || $0.importedFrom == canonical }) {
            focus(existing.id); if !preview { pin(existing.id) }; return existing
        }
        fileAccess[id] = access
        register(session)
        var tab = OutlineWorkspaceTabState(documentID: id, relativePath: workspace.flatMap { try? OutlineWorkspaceStorage(root: $0.root, machineID: "").relativePath(for: canonical) }, bookmark: OutlineFileAccess.bookmark(canonical), isPreview: preview && !session.isDirty)
        if let position {
            tab.cursorBlockID = position.cursorBlockID; tab.cursorOffset = position.cursorOffset; tab.cursorLine = position.cursorLine; tab.scopeBlockID = position.scopeBlockID; tab.scopeLine = position.scopeLine
            tab.headingNavigatorWidth = position.headingNavigatorWidth ?? window.state.headingNavigatorWidth
            restorePosition(tab, session: session)
        }
        window.state.tabs.append(tab)
        selectDocument(id, in: window, cancelPendingOpen: false)
        windows[window.id] = window
        if proposed == nil { show(window) }
        persistSoon()
        return session
    }

    func newDocument(in proposed: OutlineWorkspaceWindow?) {
        guard !isTerminating, proposed?.isClosed != true else { return }
        let session = OutlineDocumentSession()
        let window = proposed ?? OutlineWorkspaceWindow()
        if let workspace = window.workspaceID.flatMap({ workspaces[$0] }) {
            let selected = window.selectedPath.flatMap { try? OutlineWorkspaceStorage(root: workspace.root, machineID: "").url(for: $0) } ?? workspace.root
            session.suggestedDirectory = (try? selected.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? selected : selected.deletingLastPathComponent()
        }
        register(session)
        window.state.tabs.append(.init(documentID: session.id))
        selectDocument(session.id, in: window)
        show(window); persistSoon()
    }

    func register(_ session: OutlineDocumentSession) {
        closingDocuments.remove(session.id)
        documents[session.id] = session
        observeFile(session)
        subscriptions[session.id] = session.$document.dropFirst().sink { [weak self, weak session] _ in
            DispatchQueue.main.async {
                guard let self, let session, !self.closingDocuments.contains(session.id) else { return }
                for window in self.windows.values {
                    if let index = window.state.tabs.firstIndex(where: { $0.documentID == session.id && $0.isPreview }), session.isDirty { window.state.tabs[index].isPreview = false }
                }
                self.recoveryTasks[session.id]?.cancel()
                self.recoveryTasks[session.id] = Task { [weak self, weak session] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self, let session, !Task.isCancelled, !self.closingDocuments.contains(session.id) else { return }
                    do {
                        try await self.updateRecovery(for: session)
                    } catch { self.report(error) }
                }
            }
        }
    }

    func recoveryRecord(_ session: OutlineDocumentSession) -> OutlineRecoveryRecord {
        let workspace = windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } }?.workspaceID.flatMap { workspaces[$0] }
        return .init(id: session.id, path: (session.url ?? session.importedFrom)?.path, workspacePath: workspace?.root.path,
                     document: session.document.textDocument, importedSource: session.importedSource)
    }

    func updateRecovery(for session: OutlineDocumentSession) async throws {
        guard documents[session.id] === session, !closingDocuments.contains(session.id) else { return }
        if session.isDirty { try await localStore.saveRecovery(recoveryRecord(session)) }
        else { try await localStore.removeRecovery(session.id) }
    }

    /// Select a tree entry immediately, including folders that do not open a tab.
    func selectFileEntry(_ entry: OutlineWorkspaceEntry, in window: OutlineWorkspaceWindow) {
        guard !window.isClosed else { return }
        window.openRequestID = UUID()
        if window.selectedPath != entry.relativePath { window.selectedPath = entry.relativePath }
        if fileTreeFocus != window.workspaceID { fileTreeFocus = window.workspaceID }
    }

    func setFolderExpanded(_ expanded: Bool, path: String, in workspace: OutlineWorkspaceSession) {
        if expanded { workspace.state.expandedFolders.insert(path) }
        else { workspace.state.expandedFolders.remove(path) }
        if fileTreeFocus != workspace.id { fileTreeFocus = workspace.id }
        persistSoon()
    }

    /// Synchronize selection without changing the user's folder expansion state.
    func selectDocument(_ documentID: UUID?, in window: OutlineWorkspaceWindow, cancelPendingOpen: Bool = true) {
        guard documentID == nil || window.state.tabs.contains(where: { $0.documentID == documentID }) else { return }
        if cancelPendingOpen { window.openRequestID = UUID() }
        if window.state.selectedDocumentID != documentID { window.state.selectedDocumentID = documentID }
        synchronizeFileSelection(in: window)
        persistSoon()
    }

    func synchronizeFileSelection(in window: OutlineWorkspaceWindow) {
        guard let workspace = window.workspaceID.flatMap({ workspaces[$0] }),
              let id = window.state.selectedDocumentID, let session = documents[id],
              let url = session.url ?? session.importedFrom,
              let path = try? OutlineWorkspaceStorage(root: workspace.root, machineID: "").relativePath(for: url) else {
            if window.selectedPath != nil { window.selectedPath = nil }
            return
        }
        if window.selectedPath != path { window.selectedPath = path }
    }

    func focus(_ documentID: UUID) {
        if let window = windows.values.first(where: { $0.state.tabs.contains { $0.documentID == documentID } }) {
            selectDocument(documentID, in: window)
            show(window)
        }
    }

    func detach(_ documentID: UUID, from source: OutlineWorkspaceWindow) {
        guard !source.isClosed, !isTerminating else { return }
        guard let index = source.state.tabs.firstIndex(where: { $0.documentID == documentID }) else { return }
        var tab = source.state.tabs.remove(at: index); tab.isPreview = false
        if let session = documents[documentID] { source.editorViewCache.remove(session.editor) }
        selectDocument(source.state.tabs.first?.documentID, in: source)
        let target = OutlineWorkspaceWindow(state: .init(showsFileTree: false, tabs: [tab], selectedDocumentID: documentID), workspaceID: source.workspaceID)
        show(target); persistSoon()
    }

    func notifyRepairs(_ files: [URL]) {
        let alert = NSAlert(); alert.messageText = String(localized: "Folder Information Was Repaired")
        alert.informativeText = files.map(\.lastPathComponent).joined(separator: "\n")
        Task { _ = await OutlineWorkspaceDialogs.present(alert, on: activeWindow?.nativeWindow) }
    }

    func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        if let error = error as? OutlineCloudDownloadError,
           let workspace = workspaces.values.first(where: { error.url.path.hasPrefix($0.root.path + "/") }) {
            if error.url.path.hasPrefix(workspace.root.appendingPathComponent(OutlineWorkspaceStorage.directoryName).path + "/") {
                workspace.syncError = error.reason
            } else { downloadStates[error.url.standardizedFileURL] = error.fileState }
            return
        }
        let parent = activeWindow?.nativeWindow
        Task { _ = await OutlineWorkspaceDialogs.present(NSAlert(error: error), on: parent) }
    }
}
