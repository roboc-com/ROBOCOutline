import Foundation

extension OutlineLocalDocumentStore {
    /// Bookmarks follow Finder moves; paths also identify a file after atomic replacement.
    func documentID(for url: URL, preferredID: UUID? = nil) throws -> UUID {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        var values = try identities()
        if let existing = values.first(where: { $0.path == target.path || $0.resolvedURL == target }) {
            try recordIdentity(existing.id, url: target)
            return existing.id
        }
        let id = preferredID ?? UUID()
        values.append(.init(id: id, path: target.path, bookmark: OutlineFileAccess.bookmark(target)))
        try writeIdentities(values)
        return id
    }

    func recordIdentity(_ id: UUID, url: URL) throws {
        var values = try identities()
        values.removeAll { $0.id == id || $0.path == url.path }
        values.append(.init(id: id, path: url.path, bookmark: OutlineFileAccess.bookmark(url)))
        try writeIdentities(values)
    }

    private func identities() throws -> [OutlineLocalDocumentIdentity] {
        let url = root.appendingPathComponent("DocumentIdentities.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([OutlineLocalDocumentIdentity].self, from: Data(contentsOf: url))
    }
    private func writeIdentities(_ values: [OutlineLocalDocumentIdentity]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: root.appendingPathComponent("DocumentIdentities.json"), options: .atomic)
    }
}

private struct OutlineLocalDocumentIdentity: Codable {
    var id: UUID
    var path: String
    var bookmark: Data?
    var resolvedURL: URL? {
        try? OutlineFileAccess.resolve(.init(path: path, bookmark: bookmark)).standardizedFileURL.resolvingSymlinksInPath()
    }
}

extension OutlineWorkspaceController {
    func observeWorkspace(_ workspace: OutlineWorkspaceSession) {
        let presenter = OutlineDocumentFilePresenter(url: workspace.root, onMove: { [weak self, weak workspace] url in
            Task { @MainActor in
                guard let self, let workspace, self.workspaces[workspace.id] === workspace else { return }
                self.moveWorkspace(workspace, to: url)
            }
        }, onChange: {})
        workspacePresenters[workspace.id] = presenter
        NSFileCoordinator.addFilePresenter(presenter)
    }

    func moveWorkspace(_ workspace: OutlineWorkspaceSession, to url: URL) {
        guard !url.pathComponents.contains(".Trash"), !url.pathComponents.contains(".Trashes") else {
            for session in documents.values where session.url?.path.hasPrefix(workspace.root.path + "/") == true { session.isDeleted = true }
            return
        }
        let old = workspace.root
        workspace.root = url
        for session in documents.values {
            guard let current = session.url, current.path.hasPrefix(old.path + "/") else { continue }
            session.url = URL(fileURLWithPath: url.path + current.path.dropFirst(old.path.count))
            observeFile(session)
        }
        for window in windows.values where window.workspaceID == workspace.id { synchronizeFileSelection(in: window) }
        registry.workspaces.removeAll { $0.path == old.path }
        registry.workspaces.append(.init(path: url.path, bookmark: OutlineFileAccess.bookmark(url)))
        persistSoon()
    }

    func observeFile(_ session: OutlineDocumentSession) {
        if let old = presenters.removeValue(forKey: session.id) { NSFileCoordinator.removeFilePresenter(old) }
        guard let url = session.url, !closingDocuments.contains(session.id) else { return }
        let presenter = OutlineDocumentFilePresenter(url: url, onMove: { [weak self, weak session] newURL in
            Task { @MainActor in
                guard let self, let session, self.documents[session.id] === session, !self.closingDocuments.contains(session.id) else { return }
                await self.followMove(session, to: newURL)
            }
        }, onChange: { [weak self] in
            Task { @MainActor in await self?.refreshExternalChanges() }
        })
        presenters[session.id] = presenter
        NSFileCoordinator.addFilePresenter(presenter)
    }

    func followMove(_ session: OutlineDocumentSession, to newURL: URL) async {
        guard session.url != newURL else { return }
        // A move to Trash is deletion from the editor's point of view.
        if newURL.pathComponents.contains(".Trash") || newURL.pathComponents.contains(".Trashes") {
            session.isDeleted = true; return
        }
        for workspace in workspaces.values where !FileManager.default.fileExists(atPath: workspace.root.path) {
            if let reference = registry.workspaces.first(where: { $0.path == workspace.root.path }),
               let resolved = try? OutlineFileAccess.resolve(reference), resolved != workspace.root,
               FileManager.default.fileExists(atPath: resolved.path) { moveWorkspace(workspace, to: resolved) }
        }
        let oldURL = session.url
        session.url = newURL; session.isDeleted = false
        do {
            for workspace in workspaces.values {
                let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
                if let oldURL, let old = try? storage.relativePath(for: oldURL), let new = try? storage.relativePath(for: newURL) {
                    workspace.metadata = try await repository.updatePaths(from: old, to: new, root: workspace.root)
                }
            }
            try await localStore.recordIdentity(session.id, url: newURL)
        } catch { report(error) }
        reconcileLocation(session)
        persistSoon()
    }

    func reconcileLocation(_ session: OutlineDocumentSession) {
        guard let url = session.url, let source = windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } }),
              let workspace = source.workspaceID.flatMap({ workspaces[$0] }) else { return }
        let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
        guard (try? storage.relativePath(for: url)) == nil else { synchronizeFileSelection(in: source); return }
        // Files outside the root use the already specified standalone-document UI.
        guard let index = source.state.tabs.firstIndex(where: { $0.documentID == session.id }) else { return }
        var tab = source.state.tabs.remove(at: index); tab.relativePath = nil; tab.isPreview = false
        source.editorViewCache.remove(session.editor)
        selectDocument(source.state.tabs.first?.documentID, in: source)
        show(OutlineWorkspaceWindow(state: .init(showsFileTree: false, tabs: [tab], selectedDocumentID: session.id)))
        if source.state.tabs.isEmpty && !source.state.showsFileTree { source.nativeWindow?.close() }
    }
}
