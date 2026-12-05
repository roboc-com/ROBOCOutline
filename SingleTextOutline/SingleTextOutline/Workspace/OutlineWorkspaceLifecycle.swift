import AppKit
import SwiftUI

extension OutlineWorkspaceController {
    func persistSoon() {
        guard started, !isTerminating, NSClassFromString("XCTestCase") == nil else { return }
        persistenceTask?.cancel()
        persistenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.persistNow()
        }
    }

    func capturedState(_ window: OutlineWorkspaceWindow) -> OutlineWorkspaceWindowState {
        var state = window.state
        state.frame = window.nativeWindow.map { NSStringFromRect($0.frame) } ?? state.frame
        for index in state.tabs.indices {
            guard let session = documents[state.tabs[index].documentID] else { continue }
            state.tabs[index].headingNavigatorWidth = session.editor.navigatorWidth
            let cursor = session.editor.selection.cursor
            state.tabs[index].cursorBlockID = cursor?.blockID.rawValue
            state.tabs[index].cursorOffset = cursor?.offset ?? 0
            state.tabs[index].cursorLine = session.document.textDocument.blocks.firstIndex { $0.id == cursor?.blockID } ?? 0
            state.tabs[index].scopeBlockID = session.editor.editorScope.rootHeadingID?.rawValue
            state.tabs[index].scopeLine = session.document.textDocument.blocks.firstIndex { $0.id == session.editor.editorScope.rootHeadingID }
            let location = session.url ?? session.importedFrom
            state.tabs[index].bookmark = location.flatMap { OutlineFileAccess.bookmark($0) }
            if let root = window.workspaceID.flatMap({ workspaces[$0]?.root }), let url = location {
                state.tabs[index].relativePath = try? OutlineWorkspaceStorage(root: root, machineID: "").relativePath(for: url)
            }
        }
        return state
    }

    func persistNow() async {
        for workspace in workspaces.values {
            var state = workspace.state
            state.windows = windows.values.filter { $0.workspaceID == workspace.id }.map(capturedState)
            do {
                try await repository.saveState(state, root: workspace.root)
                workspace.syncError = nil
            } catch is CancellationError { }
            catch {
                // State persistence is retried after later UI changes. Keep one
                // actionable notice rather than queueing a sheet on every retry.
                workspace.syncError = (error as? OutlineCloudDownloadError)?.reason ?? error.localizedDescription
            }
        }
        registry.standaloneWindows = windows.values.filter { $0.workspaceID == nil && !$0.state.tabs.isEmpty }.map(capturedState)
        do { defaults.set(try JSONEncoder().encode(registry), forKey: "WorkspaceRegistry") }
        catch { report(error) }
    }

    func restorePosition(_ position: OutlineWorkspaceTabState, session: OutlineDocumentSession) {
        if let width = position.headingNavigatorWidth, width.isFinite {
            session.editor.navigatorWidth = min(max(width, 140), 360)
        }
        let blocks = session.document.textDocument.blocks
        guard !blocks.isEmpty else { return }
        let block = position.cursorBlockID.flatMap { id in blocks.first { $0.id.rawValue == id } } ?? blocks[min(max(position.cursorLine, 0), blocks.count - 1)]
        session.editor.selection = .init(cursor: .init(blockID: block.id, offset: min(max(position.cursorOffset, 0), block.text.count)), segments: [])
        let scopeHeading = position.scopeBlockID.flatMap { id in blocks.first { $0.id.rawValue == id && $0.kind == .heading } }
            ?? position.scopeLine.flatMap { blocks.indices.contains($0) && blocks[$0].kind == .heading ? blocks[$0] : nil }
        if let scopeHeading { session.editor.editorScope = .headingSubtree(scopeHeading.id) }
        session.editor.selectionRestoreRevision += 1
    }

    func resolveUnavailable(_ reference: OutlineWorkspaceReference, action: Int) async {
        if action == 2 {
            registry.workspaces.removeAll { $0.path == reference.path }
            unavailable.removeAll { $0.path == reference.path }
            await persistNow(); return
        }
        do {
            let url: URL
            if action == 1 {
                let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
                guard await OutlineWorkspaceDialogs.present(panel, on: activeWindow?.nativeWindow) == .OK, let selected = panel.url else { return }
                url = selected
            } else { url = try OutlineFileAccess.resolve(reference) }
            _ = try await openWorkspace(url, restoring: true)
            registry.workspaces.removeAll { $0.path == reference.path && $0.path != url.path }
            unavailable.removeAll { $0.path == reference.path }
            await persistNow()
        } catch { report(error) }
    }

    func save(_ session: OutlineDocumentSession, chooseDestination: Bool = false, destination: URL? = nil) async -> Bool {
        guard !session.isSaving, !session.isRelocating, documents[session.id] === session, !closingDocuments.contains(session.id) else { return false }
        pin(session.id)
        session.isSaving = true
        defer { session.isSaving = false }
        let sourceAccess = fileAccess[session.id]
        defer { withExtendedLifetime(sourceAccess) {} }
        var target = destination ?? session.url
        var requiresNewFile = false
        if destination == nil, !chooseDestination, session.url == nil, let source = session.importedSource {
            let candidate = source.url.deletingPathExtension().appendingPathExtension("robocoutline")
            let exists: Bool
            do { exists = try await repository.containsItem(at: candidate, relatedTo: source.url) }
            catch { report(error); return false }
            if exists || isDocumentOpen(at: candidate, excluding: session.id) {
                target = await chooseSaveDestination(for: session)
            } else {
                target = candidate
                requiresNewFile = true
            }
        } else if destination == nil && (target == nil || session.isDeleted || chooseDestination) {
            target = await chooseSaveDestination(for: session)
        }
        guard let target, documents[session.id] === session, !closingDocuments.contains(session.id) else { return false }
        if isDocumentOpen(at: target, excluding: session.id) {
            report(CocoaError(.fileWriteFileExists)); return false
        }
        let importedSource = session.importedSource
        do {
            if let source = importedSource {
                guard target.pathExtension.lowercased() == "robocoutline",
                      target.standardizedFileURL.resolvingSymlinksInPath() != source.url.standardizedFileURL.resolvingSymlinksInPath()
                else { throw OutlineDocumentImportError.invalidDestination }
            }
            let snapshot = session.document.textDocument
            let data = Data(MarkdownOutlineEncoder.encode(snapshot).utf8)
            let backup: URL?
            if let source = importedSource {
                backup = try await localStore.backupImport(source, destination: target, documentID: session.id)
            } else { backup = nil }
            let expected: Data?
            if requiresNewFile { expected = nil }
            else if target == session.url, !session.isDeleted { expected = session.diskData }
            else { expected = try? await repository.read(target) }
            if let expected, expected != data { try await localStore.recordVersion(expected, documentID: session.id) }
            var targetAccess: OutlineFileAccess?
            do {
                let bookmark = try await repository.write(data, to: target, expected: expected, requiresNewFile: requiresNewFile,
                                                          relatedTo: requiresNewFile ? importedSource?.url : nil)
                if let bookmark {
                    let accessURL = try OutlineFileAccess.resolve(.init(path: target.path, bookmark: bookmark))
                    targetAccess = OutlineFileAccess(url: accessURL)
                }
            } catch let error as CocoaError where requiresNewFile && error.code == .fileWriteFileExists {
                session.isSaving = false
                return await save(session, chooseDestination: true)
            }
            session.didSave(snapshot, data: data, to: target)
            try await localStore.recordIdentity(session.id, url: target)
            if let workspace = windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } })?.workspaceID.flatMap({ workspaces[$0] }),
               (try? OutlineWorkspaceStorage(root: workspace.root, machineID: "").relativePath(for: target)) != nil {
                _ = try await repository.documentID(target, root: workspace.root, preferredID: session.id)
            }
            observeFile(session)
            reconcileLocation(session)
            if !session.isDirty {
                recoveryTasks[session.id]?.cancel()
                await recoveryTasks[session.id]?.value
                try await localStore.removeRecovery(session.id)
            }
            fileAccess[session.id] = targetAccess ?? OutlineFileAccess(url: target)
            if let source = importedSource, let backup {
                do { try await removeImportedSource(source, savedTo: target, savedData: data, backup: backup) }
                catch { report(OutlineDocumentImportError.sourceNotRemoved(source.url)) }
            }
            persistSoon()
            await refreshWorkspaceTrees()
            return true
        } catch OutlineDocumentWriteError.conflict(let external) {
            if importedSource != nil { report(OutlineDocumentImportError.destinationChanged); return false }
            session.externalData = external
            session.isSaving = false
            return await resolveConflict(session, external: external)
        } catch { report(error); return false }
    }

    func resolveConflict(_ session: OutlineDocumentSession, external: Data?, cloud: OutlineCloudConflict? = nil, current: Data? = nil) async -> Bool {
        guard documents[session.id] === session, !resolvingConflicts.contains(session.id) else { return false }
        resolvingConflicts.insert(session.id)
        defer { resolvingConflicts.remove(session.id) }
        let alert = NSAlert()
        alert.messageText = String(localized: "This File Was Changed Outside the App")
        alert.informativeText = session.title
        alert.addButton(withTitle: String(localized: "Use My Changes"))
        alert.addButton(withTitle: String(localized: "Use External Changes"))
        alert.addButton(withTitle: String(localized: "Save My Changes As…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        do {
            // Preserve both variants locally before either can be replaced.
            try await localStore.preserveConflict(documentID: session.id, local: Data(MarkdownOutlineEncoder.encode(session.document.textDocument).utf8), external: external)
            switch await OutlineWorkspaceDialogs.present(alert, on: windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } })?.nativeWindow ?? activeWindow?.nativeWindow) {
            case .alertFirstButtonReturn:
                guard let url = session.url, let external else { return await save(session, chooseDestination: true) }
                let snapshot = session.document.textDocument
                let data = Data(MarkdownOutlineEncoder.encode(snapshot).utf8)
                try await localStore.recordVersion(external, documentID: session.id)
                try await repository.write(data, to: url, expected: cloud == nil ? external : current)
                session.didSave(snapshot, data: data, to: url)
                if let cloud { try await repository.resolveCloudConflict(at: url, id: cloud.id); session.dismissedCloudConflicts.remove(cloud.id) }
                persistSoon(); return true
            case .alertSecondButtonReturn:
                guard let external, let text = String(data: external, encoding: .utf8) else { return false }
                if let cloud, let url = session.url {
                    try await repository.write(external, to: url, expected: current)
                    try await repository.resolveCloudConflict(at: url, id: cloud.id)
                    session.dismissedCloudConflicts.remove(cloud.id)
                }
                session.reload(try MarkdownOutlineDecoder.decodeDocument(text), data: external)
                try await localStore.removeRecovery(session.id)
                return true
            case .alertThirdButtonReturn: return await save(session, chooseDestination: true)
            default: return false
            }
        } catch { report(error); return false }
    }

    func confirmClosing(_ session: OutlineDocumentSession) async -> Bool {
        while session.isSaving || session.isRelocating { try? await Task.sleep(nanoseconds: 50_000_000) }
        while session.isDirty {
            let alert = NSAlert(); alert.messageText = String(localized: "Save Changes Before Closing?")
            alert.informativeText = session.title
            alert.addButton(withTitle: String(localized: "Save"))
            alert.addButton(withTitle: String(localized: "Don't Save"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            switch await OutlineWorkspaceDialogs.present(alert, on: windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } })?.nativeWindow ?? activeWindow?.nativeWindow) {
            case .alertFirstButtonReturn: if !(await save(session)) { return false }
            case .alertSecondButtonReturn: return true
            default: return false
            }
        }
        return true
    }

    func closeTab(_ id: UUID, from window: OutlineWorkspaceWindow) async {
        guard let session = documents[id], await confirmClosing(session) else { return }
        await removeDocument(id, from: window)
        if window.state.tabs.isEmpty && !window.state.showsFileTree { window.nativeWindow?.close() }
        persistSoon()
    }

    func removeDocument(_ id: UUID, from window: OutlineWorkspaceWindow, cancelPendingOpen: Bool = true) async {
        guard let original = documents[id], window.state.tabs.contains(where: { $0.documentID == id }) else { return }
        if cancelPendingOpen, window.state.selectedDocumentID == id { window.openRequestID = UUID() }
        lockForClosing(original)
        closingDocuments.insert(id)
        if let presenter = presenters.removeValue(forKey: id) { NSFileCoordinator.removeFilePresenter(presenter) }
        subscriptions[id] = nil
        recoveryTasks[id]?.cancel()
        await recoveryTasks[id]?.value
        do { try await localStore.removeRecovery(id) } catch { report(error) }
        guard documents[id] === original, window.state.tabs.contains(where: { $0.documentID == id }) else { return }
        recoveryTasks[id] = nil
        window.editorViewCache.remove(original.editor)
        documents[id]?.close(); documents[id] = nil; fileAccess[id] = nil
        window.state.tabs.removeAll { $0.documentID == id }
        if window.state.selectedDocumentID == id {
            selectDocument(window.state.tabs.first?.documentID, in: window, cancelPendingOpen: cancelPendingOpen)
        }
    }

    func confirmClosingGroup(_ candidates: () -> [OutlineDocumentSession]) async -> Bool {
        var reviewed: [UUID: OutlineTextDocument] = [:]
        while true {
            for session in candidates() where reviewed[session.id] != session.document.textDocument {
                let before = session.document.textDocument
                guard await confirmClosing(session) else { return false }
                reviewed[session.id] = session.isDirty ? before : session.document.textDocument
            }
            if candidates().allSatisfy({ reviewed[$0.id] == $0.document.textDocument }) { return true }
        }
    }

    func lockForClosing(_ session: OutlineDocumentSession) {
        session.isClosing = true
        windows.values.first(where: { $0.state.tabs.contains { $0.documentID == session.id } })?.nativeWindow?.makeFirstResponder(nil)
    }

    func closeWindow(_ window: OutlineWorkspaceWindow) async -> Bool {
        guard await confirmClosingGroup({ window.state.tabs.compactMap { documents[$0.documentID] } }) else { return false }
        window.isClosed = true
        for session in window.state.tabs.compactMap({ documents[$0.documentID] }) { lockForClosing(session) }
        for tab in window.state.tabs { await removeDocument(tab.documentID, from: window) }
        return true
    }

    func didCloseWindow(_ id: UUID) {
        guard !isTerminating, let model = windows.removeValue(forKey: id) else { return }
        model.isClosed = true
        model.editorViewCache.removeAll()
        if let workspaceID = model.workspaceID, !windows.values.contains(where: { $0.workspaceID == workspaceID }), let workspace = workspaces.removeValue(forKey: workspaceID) {
            workspace.history.clear()
            if let presenter = workspacePresenters.removeValue(forKey: workspaceID) { NSFileCoordinator.removeFilePresenter(presenter) }
            registry.workspaces.removeAll { $0.path == workspace.root.path }
        }
        persistSoon()
    }

    func requestTermination() async -> Bool {
        guard !isTerminating else { return false }
        isTerminating = true
        var approved = false
        defer {
            if !approved {
                isTerminating = false
                for session in documents.values where session.isDirty {
                    recoveryTasks[session.id] = Task { [weak self, weak session] in
                        guard let self, let session else { return }
                        try? await self.localStore.saveRecovery(self.recoveryRecord(session))
                    }
                }
            }
        }
        var reviewed: [UUID: OutlineTextDocument] = [:]
        while true {
            // Sheets leave other windows usable. Recheck any document edited while
            // another window was being reviewed, including a previous Don't Save.
            for session in Array(documents.values) where reviewed[session.id] != session.document.textDocument {
                let before = session.document.textDocument
                guard await confirmClosing(session) else { return false }
                reviewed[session.id] = session.isDirty ? before : session.document.textDocument
            }
            guard documents.values.allSatisfy({ reviewed[$0.id] == $0.document.textDocument }) else { continue }
            persistenceTask?.cancel()
            await persistNow()
            guard documents.values.allSatisfy({ reviewed[$0.id] == $0.document.textDocument }) else { continue }
            for task in recoveryTasks.values { task.cancel() }
            for task in recoveryTasks.values { await task.value }
            guard documents.values.allSatisfy({ reviewed[$0.id] == $0.document.textDocument }) else { continue }
            for id in documents.keys { try? await localStore.removeRecovery(id) }
            guard documents.values.allSatisfy({ reviewed[$0.id] == $0.document.textDocument }) else { continue }
            refreshTask?.cancel()
            approved = true
            // The process exits immediately after the delegate replies.
            return true
        }
    }

    func recover(_ record: OutlineRecoveryRecord) async {
        if let existing = documents[record.id] {
            if let source = record.importedSource, existing.url == nil {
                existing.didImport(source, baseline: PlainTextDocumentDecoder.decode(String(decoding: source.data, as: UTF8.self)))
            }
            existing.restoreHistory(record.document); focus(existing.id); return
        }
        let workspace = record.workspacePath.flatMap { path in workspaces.values.first { $0.root.path == path } }
        let target = recoveryWindows[record.id].flatMap { windows[$0] }
            ?? workspace.flatMap { ws in windows.values.first { $0.workspaceID == ws.id } }
            ?? OutlineWorkspaceWindow()
        let session = OutlineDocumentSession(id: record.id, document: record.document)
        if let path = record.path { session.importedFrom = URL(fileURLWithPath: path) }
        if let source = record.importedSource {
            let baseline = PlainTextDocumentDecoder.decode(String(decoding: source.data, as: UTF8.self))
            session.didImport(source, baseline: baseline)
            let accessURL = (try? OutlineFileAccess.resolve(.init(path: source.url.path, bookmark: source.bookmark))) ?? source.url
            fileAccess[session.id] = OutlineFileAccess(url: accessURL)
        }
        register(session)
        var tab = OutlineWorkspaceTabState(documentID: session.id)
        let savedWindows = registry.standaloneWindows + workspaces.values.flatMap { $0.state.windows }
        if let savedWindow = savedWindows.first(where: { $0.tabs.contains { $0.documentID == session.id } }),
           let savedTab = savedWindow.tabs.first(where: { $0.documentID == session.id }) {
            tab = savedTab
            tab.headingNavigatorWidth = savedTab.headingNavigatorWidth ?? savedWindow.headingNavigatorWidth
            tab.isPreview = false
            restorePosition(tab, session: session)
        }
        target.state.tabs.append(tab)
        selectDocument(session.id, in: target)
        show(target)
    }

    func refreshWorkspaceTrees() async {
        for workspace in workspaces.values {
            do {
                let (metadata, tree, repaired) = try await repository.refresh(workspace.root)
                if !repaired.isEmpty { notifyRepairs(repaired) }
                if metadata != workspace.metadata { workspace.metadata = metadata }
                if tree != workspace.tree { workspace.tree = tree }
                reconcileDownloads(in: workspace)
            } catch let error as OutlineWorkspaceStorageError {
                if case .unsupportedVersion = error, reportedWorkspaceErrors.insert(workspace.root.path).inserted { report(error) }
            } catch { /* Keep the last tree during temporary provider unavailability. */ }
        }
    }

    func refreshExternalChanges() async {
        guard !isRefreshing, !isTerminating else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await refreshWorkspaceTrees()
        for session in Array(documents.values) {
            guard let url = session.url, !session.isSaving, !closingDocuments.contains(session.id) else { continue }
            do {
                let data = try await repository.read(url)
                guard documents[session.id] === session, !closingDocuments.contains(session.id) else { continue }
                if data != session.diskData, data != session.externalData {
                    if session.isDirty {
                        session.externalData = data
                        _ = await resolveConflict(session, external: data)
                    } else if let text = String(data: data, encoding: .utf8) {
                        session.reload(try MarkdownOutlineDecoder.decodeDocument(text), data: data)
                    }
                }
                if documents[session.id] === session, session.url == url {
                    try await reviewCloudConflicts(session, current: try await repository.read(url))
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                if FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) { session.isDeleted = true }
            } catch { /* An unavailable provider is not evidence of deletion. */ }
        }
    }
}

extension OutlineWorkspaceController {
    func pin(_ id: UUID) {
        for window in windows.values {
            if let index = window.state.tabs.firstIndex(where: { $0.documentID == id && $0.isPreview }) {
                window.state.tabs[index].isPreview = false
                persistSoon()
            }
        }
    }
    func acceptTabDrop(_ providers: [NSItemProvider], into target: OutlineWorkspaceWindow) -> Bool {
        for provider in providers {
            provider.loadDataRepresentation(forTypeIdentifier: OutlineTabDragRegion.type) { data, _ in
                guard let data, let text = String(data: data, encoding: .utf8), let id = UUID(uuidString: text) else { return }
                Task { @MainActor in
                    guard let source = self.windows.values.first(where: { $0.state.tabs.contains { $0.documentID == id } }), source !== target, source.workspaceID == target.workspaceID,
                        let index = source.state.tabs.firstIndex(where: { $0.documentID == id }) else { return }
                    var tab = source.state.tabs.remove(at: index); tab.isPreview = false
                    if let session = self.documents[id] { source.editorViewCache.remove(session.editor) }
                    self.selectDocument(source.state.tabs.first?.documentID, in: source)
                    target.state.tabs.append(tab)
                    self.selectDocument(id, in: target)
                    self.show(target); self.persistSoon()
                    if source.state.tabs.isEmpty && !source.state.showsFileTree { source.nativeWindow?.close() }
                }
            }
        }
        return !providers.isEmpty
    }
    func closeActiveWorkspace() async {
        guard let id = activeWindow?.workspaceID else { return }
        guard await confirmClosingGroup({
            windows.values.filter { $0.workspaceID == id }.flatMap { $0.state.tabs }.compactMap { documents[$0.documentID] }
        }) else { return }
        let matching = windows.values.filter { $0.workspaceID == id }
        for window in matching {
            window.isClosed = true
            for session in window.state.tabs.compactMap({ documents[$0.documentID] }) { lockForClosing(session) }
        }
        for window in matching {
            for tab in window.state.tabs { await removeDocument(tab.documentID, from: window) }
            window.bridge?.closing = true
            window.nativeWindow?.close()
        }
    }
}
