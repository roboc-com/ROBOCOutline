import AppKit

extension OutlineWorkspaceController {
    func askName(title: String, initial: String, fixedSuffix: String = "") async -> String? {
        let alert = NSAlert(); alert.messageText = title
        let field = NSTextField(string: initial); field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.setAccessibilityLabel(String(localized: "Name"))
        if fixedSuffix.isEmpty {
            alert.accessoryView = field
        } else {
            let suffix = NSTextField(labelWithString: fixedSuffix)
            suffix.setAccessibilityLabel(String(localized: "File Extension"))
            suffix.setContentHuggingPriority(.required, for: .horizontal)
            suffix.setContentCompressionResistancePriority(.required, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let stack = NSStackView(views: [field, suffix])
            stack.orientation = .horizontal
            stack.distribution = .fill
            stack.alignment = .firstBaseline
            stack.spacing = 2
            stack.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
            NSLayoutConstraint.activate([
                field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300),
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
                stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 420)
            ])
            alert.accessoryView = stack
        }
        alert.addButton(withTitle: String(localized: "OK")); alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        return await OutlineWorkspaceDialogs.present(alert, on: activeWindow?.nativeWindow) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func newFolder(in workspace: OutlineWorkspaceSession, parent: String) async {
        guard let name = await askName(title: String(localized: "New Folder"), initial: String(localized: "New Folder")) else { return }
        do { try await repository.createFolder(name, parent: parent, root: workspace.root); await refreshWorkspaceTrees() }
        catch { report(error) }
    }

    func rename(_ entry: OutlineWorkspaceEntry, workspace: OutlineWorkspaceSession) async {
        let ext = entry.isDirectory ? "" : (entry.name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        let initial = ext.isEmpty ? entry.name : (entry.name as NSString).deletingPathExtension
        guard let baseName = await askName(title: String(localized: "Rename"), initial: initial, fixedSuffix: suffix),
              baseName != initial else { return }
        do {
            let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
            try storage.validate(baseName)
            if !entry.isDirectory, ext.isEmpty, !(baseName as NSString).pathExtension.isEmpty {
                throw OutlineWorkspaceStorageError.extensionChangeNotAllowed
            }
            let name = baseName + suffix
            try storage.validate(name)
            let parent = (entry.relativePath as NSString).deletingLastPathComponent
            let destination = parent.isEmpty ? name : parent + "/" + name
            let source = entry.relativePath
            try await workspace.history.perform(.init(
                undo: { [weak self] in guard let self else { return }; try await self.moveItem(destination, to: source, workspace: workspace) },
                redo: { [weak self] in guard let self else { return }; try await self.moveItem(source, to: destination, workspace: workspace) }))
            objectWillChange.send(); await refreshWorkspaceTrees()
        } catch { report(error) }
    }

    func moveItem(_ source: String, to destination: String, workspace: OutlineWorkspaceSession) async throws {
        let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
        let oldURL = try storage.url(for: source), newURL = try storage.url(for: destination)
        guard oldURL != newURL else { return }
        let affected = documents.values.filter { $0.referencesLocation(oldURL) }
        guard affected.allSatisfy({ !$0.isSaving && !$0.isClosing && !$0.isRelocating }) else {
            throw OutlineWorkspaceStorageError.documentBusy
        }
        for session in affected { session.isRelocating = true }
        defer { for session in affected { session.isRelocating = false } }
        try await repository.relocate(oldURL, to: newURL, copy: false)
        do { workspace.metadata = try await repository.updatePaths(from: source, to: destination, root: workspace.root) }
        catch {
            try? await repository.relocate(newURL, to: oldURL, copy: false)
            throw error
        }
        for session in affected where documents[session.id] === session {
            session.relocateReferences(from: oldURL, to: newURL)
            if let location = session.url ?? session.importedFrom {
                let bookmark = session.importedSource?.bookmark ?? OutlineFileAccess.bookmark(location)
                let accessURL = (try? OutlineFileAccess.resolve(.init(path: location.path, bookmark: bookmark))) ?? location
                fileAccess[session.id] = OutlineFileAccess(url: accessURL)
            }
        }
        for window in windows.values where window.workspaceID == workspace.id { synchronizeFileSelection(in: window) }
        persistSoon()
        for session in affected {
            recoveryTasks[session.id]?.cancel()
            await recoveryTasks[session.id]?.value
            do { try await updateRecovery(for: session) } catch { report(error) }
        }
    }

    func trashClosingDocuments(_ url: URL, expected: Data? = nil) async throws -> URL {
        func affected() -> [OutlineDocumentSession] {
            documents.values.filter { value in value.url.map { $0 == url || $0.path.hasPrefix(url.path + "/") } ?? false }
        }
        guard await confirmClosingGroup(affected) else { throw CancellationError() }
        let sessions = affected()
        for session in sessions { lockForClosing(session) }
        do {
            let receipt = try await repository.trash(url, expected: expected)
            for session in sessions {
                if let window = windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } }) { await removeDocument(session.id, from: window) }
            }
            return receipt
        } catch {
            for session in sessions { session.isClosing = false }
            throw error
        }
    }

    func delete(_ entry: OutlineWorkspaceEntry, workspace: OutlineWorkspaceSession) async {
        do {
            let url = try OutlineWorkspaceStorage(root: workspace.root, machineID: "").url(for: entry.relativePath)
            // Keep the actual Trash URL, since the system can rename collisions.
            var trashURL: URL?
            try await workspace.history.perform(.init(undo: { [weak self] in
                guard let self, let trashURL else { return }
                try await self.repository.relocate(trashURL, to: url, copy: false)
            }, redo: { [weak self] in
                guard let self else { return }
                trashURL = try await self.trashClosingDocuments(url)
            }))
            objectWillChange.send(); await refreshWorkspaceTrees(); persistSoon()
        } catch { report(error) }
    }

    func setManualOrder(_ paths: [String], parent: String, workspace: OutlineWorkspaceSession) async {
        let old = workspace.metadata.manualOrder[parent] ?? []
        do {
            try await workspace.history.perform(.init(undo: { [weak self] in
                guard let self else { return }
                workspace.metadata = try await self.repository.setOrder(old, parent: parent, root: workspace.root)
            }, redo: { [weak self] in
                guard let self else { return }
                workspace.metadata = try await self.repository.setOrder(paths, parent: parent, root: workspace.root)
            }))
            objectWillChange.send()
        } catch { report(error) }
    }

    func undoFiles(_ workspace: OutlineWorkspaceSession, redo: Bool) async {
        do {
            if redo { try await workspace.history.redo() } else { try await workspace.history.undo() }
            objectWillChange.send(); await refreshWorkspaceTrees(); persistSoon()
        } catch { report(error) }
    }

    func dropFiles(_ urls: [URL], destination drop: OutlineWorkspaceDropDestination, workspace: OutlineWorkspaceSession) async {
        guard drop.accepts(urls, root: workspace.root, tree: workspace.tree, mode: workspace.state.sortMode) else { return }
        var drop = drop
        for source in urls {
            let access = OutlineFileAccess(url: source)
            defer { withExtendedLifetime(access) {} }
            do {
                let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
                let sourcePath = try? storage.relativePath(for: source)
                let parent = drop.parent
                if workspace.state.sortMode == .manual, let sourcePath, drop.isInsertion,
                   (sourcePath as NSString).deletingLastPathComponent == parent {
                    let paths = drop.inserting(sourcePath, removing: sourcePath, tree: workspace.tree, manualOrder: workspace.metadata.manualOrder)
                    let current = workspace.tree.sorted(mode: .manual, manualOrder: workspace.metadata.manualOrder).entry(at: parent)?.children?.map(\.relativePath)
                    if paths != current { await setManualOrder(paths, parent: parent, workspace: workspace) }
                    drop = .after(sourcePath)
                    continue
                }
                try storage.validate(source.lastPathComponent)
                var destination = try storage.url(for: parent).appendingPathComponent(source.lastPathComponent)
                if source.standardizedFileURL == destination.standardizedFileURL { continue }
                var replaced: URL?
                if FileManager.default.fileExists(atPath: destination.path) {
                    let isFolder = (try? destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    let alert = NSAlert(); alert.messageText = String(localized: "An Item with This Name Already Exists")
                    alert.informativeText = destination.lastPathComponent
                    if !isFolder { alert.addButton(withTitle: String(localized: "Replace")) }
                    alert.addButton(withTitle: String(localized: "Keep Both")); alert.addButton(withTitle: String(localized: "Cancel"))
                    let result = await OutlineWorkspaceDialogs.present(alert, on: activeWindow?.nativeWindow)
                    if result == .alertFirstButtonReturn && !isFolder {
                        replaced = try await trashClosingDocuments(destination)
                    } else if (isFolder && result == .alertFirstButtonReturn) || (!isFolder && result == .alertSecondButtonReturn) {
                        destination = await repository.uniqueDestination(destination)
                    } else { continue }
                }
                let newPath = try storage.relativePath(for: destination)
                var orderParents: Set<String> = []
                var newOrders: [String: [String]] = [:]
                if workspace.state.sortMode == .manual {
                    orderParents.insert(parent)
                    newOrders[parent] = drop.inserting(newPath, removing: sourcePath, tree: workspace.tree, manualOrder: workspace.metadata.manualOrder)
                    if let sourcePath {
                        let oldParent = OutlineWorkspaceDropDestination.parent(of: sourcePath)
                        orderParents.insert(oldParent)
                        if oldParent != parent {
                            newOrders[oldParent] = workspace.tree.sorted(mode: .manual, manualOrder: workspace.metadata.manualOrder).entry(at: oldParent)?.children?.map(\.relativePath).filter { $0 != sourcePath } ?? []
                        }
                    }
                }
                let oldOrders = workspace.metadata.manualOrder.filter { orderParents.contains($0.key) }
                do {
                    if let sourcePath {
                        let replacementID = workspace.metadata.documentIDs[newPath]
                        let replacementData: Data?
                        if let replaced { replacementData = try await repository.read(replaced) } else { replacementData = nil }
                        var replacementTrash = replaced
                        var firstRun = true
                        let finalDestination = destination
                        try await workspace.history.perform(.init(undo: { [weak self] in
                            guard let self else { return }
                            if let replacementTrash, !FileManager.default.fileExists(atPath: replacementTrash.path) { throw CocoaError(.fileReadNoSuchFile) }
                            try await self.moveDroppedItem(newPath, to: sourcePath, orders: oldOrders, parents: orderParents, workspace: workspace)
                            do {
                                if let replacementTrash {
                                    try await self.repository.relocate(replacementTrash, to: finalDestination, copy: false)
                                    if let replacementID { _ = try await self.repository.documentID(finalDestination, root: workspace.root, preferredID: replacementID, replace: true) }
                                }
                            } catch {
                                try? await self.moveDroppedItem(sourcePath, to: newPath, orders: newOrders, parents: orderParents, workspace: workspace)
                                throw error
                            }
                        }, redo: { [weak self] in
                            guard let self else { return }
                            if !firstRun, let replacementData {
                                replacementTrash = try await self.trashClosingDocuments(finalDestination, expected: replacementData)
                            }
                            do { try await self.moveDroppedItem(sourcePath, to: newPath, orders: newOrders, parents: orderParents, workspace: workspace) }
                            catch {
                                if !firstRun, let replacementTrash { try? await self.repository.relocate(replacementTrash, to: finalDestination, copy: false) }
                                throw error
                            }
                            firstRun = false
                        }))
                    } else {
                        try await repository.relocate(source, to: destination, copy: true)
                        if !orderParents.isEmpty { workspace.metadata = try await repository.setOrders(newOrders, parents: orderParents, root: workspace.root) }
                    }
                } catch {
                    if let replaced { try? await repository.relocate(replaced, to: destination, copy: false) }
                    throw error
                }
                if drop.isInsertion { drop = .after(newPath) }
                await refreshWorkspaceTrees(); objectWillChange.send(); persistSoon()
            } catch { report(error) }
        }
    }

    private func moveDroppedItem(_ source: String, to destination: String, orders: [String: [String]],
                                 parents: Set<String>, workspace: OutlineWorkspaceSession) async throws {
        try await moveItem(source, to: destination, workspace: workspace)
        do {
            if !parents.isEmpty { workspace.metadata = try await repository.setOrders(orders, parents: parents, root: workspace.root) }
        } catch {
            try? await moveItem(destination, to: source, workspace: workspace)
            throw error
        }
    }
}
