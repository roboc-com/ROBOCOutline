import Combine
import SwiftUI
import XCTest
@testable import SingleTextOutline

@MainActor
final class OutlineWorkspaceControllerTests: XCTestCase {
    private var root: URL!
    private var localRoot: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var controller: OutlineWorkspaceController!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineController-\(UUID())", isDirectory: true)
        localRoot = root.appendingPathComponent("local-state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "OutlineControllerTests.\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertSecondButtonReturn }
        OutlineWorkspaceDialogs.saveDestinationHandler = { _ in XCTFail("Unexpected save dialog"); return nil }
        controller = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot)
    }

    override func tearDownWithError() throws {
        controller.persistenceTask?.cancel(); controller.refreshTask?.cancel()
        for task in controller.recoveryTasks.values { task.cancel() }
        for window in controller.windows.values { window.editorViewCache.removeAll() }
        for session in controller.documents.values { session.close() }
        for workspace in controller.workspaces.values { workspace.history.clear() }
        controller = nil
        OutlineWorkspaceDialogs.alertHandler = nil
        OutlineWorkspaceDialogs.saveDestinationHandler = nil
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    func testNativeFileMenuKeepsDocumentAndWindowCloseShortcuts() throws {
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.items.contains { $0.title == String(localized: "Open Folder…") } })
        XCTAssertFalse(menu.items.contains { $0.keyEquivalent.lowercased() == "n" && $0.keyEquivalentModifierMask == [.command, .option] })
        let closeItems = menu.items.filter { $0.keyEquivalent.lowercased() == "w" }
        XCTAssertTrue(closeItems.contains { $0.keyEquivalentModifierMask == .command })
        XCTAssertTrue(closeItems.contains { $0.keyEquivalentModifierMask == [.command, .shift] })
    }

    func testReopeningWorkspaceRevealsHiddenFileTreeAndPreservesTabs() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        _ = try await controller.openDocument(url, in: window)
        window.state.fileTreeVisible = false
        let hiddenState = window.state
        var shownWindowIDs: [UUID] = []
        controller.openWindow = { shownWindowIDs.append($0) }

        let reopened = try await controller.openWorkspace(root)

        var expectedState = hiddenState
        expectedState.fileTreeVisible = true
        XCTAssertTrue(reopened === workspace)
        XCTAssertTrue(controller.windows[window.id] === window)
        XCTAssertEqual(controller.windows.count, 1)
        XCTAssertEqual(controller.workspaces.count, 1)
        XCTAssertEqual(window.state, expectedState)
        XCTAssertEqual(shownWindowIDs, [window.id])
    }

    func testRestoringWorkspacePreservesHiddenFileTree() async throws {
        let storage = OutlineWorkspaceStorage(root: root, machineID: try XCTUnwrap(defaults.string(forKey: "WorkspaceMachineID")))
        var state = OutlineWorkspaceMachineState()
        state.windows = [.init(fileTreeVisible: false)]
        try storage.saveMachineState(state)

        let workspace = try await controller.openWorkspace(root, restoring: true)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        XCTAssertFalse(window.state.fileTreeVisible)

        _ = try await controller.openWorkspace(root, restoring: true)
        XCTAssertFalse(window.state.fileTreeVisible)
    }

    private func installCloudProvider(attempts: Int = 2_000) -> OutlineCloudProviderStub {
        let provider = OutlineCloudProviderStub()
        controller = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot,
            cloudFiles: OutlineCloudFileAccess(inspect: { provider.state($0) }, start: { provider.start($0) },
                                              pollInterval: 1_000_000, attempts: attempts))
        return provider
    }

    private func waitForCloud(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Cloud operation did not reach the expected state", file: file, line: line)
    }

    func testCloudFileRepeatedClicksShareDownloadAndDoubleClickPinsAfterCompletion() async throws {
        let provider = installCloudProvider()
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let entry = try XCTUnwrap(workspace.tree.entry(at: url.lastPathComponent))
        provider.set(.notDownloaded, at: url)
        var alerts = 0
        OutlineWorkspaceDialogs.alertHandler = { _ in alerts += 1; return .alertFirstButtonReturn }

        let task = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        try await waitForCloud { provider.starts(url) == 1 }
        XCTAssertEqual(window.selectedPath, entry.relativePath)
        XCTAssertEqual(controller.downloadState(for: entry, workspace: workspace), .waiting)
        let requestID = window.openRequestID
        controller.openFileEntry(entry, workspace: workspace, in: window, preview: true)
        controller.openFileEntry(entry, workspace: workspace, in: window, preview: false)
        XCTAssertEqual(window.openRequestID, requestID)
        provider.set(.downloading, at: url)
        try await waitForCloud { controller.downloadStates[url] == .downloading }
        provider.set(.available, at: url)
        await task.value

        XCTAssertEqual(provider.starts(url), 1)
        XCTAssertEqual(window.state.tabs.count, 1)
        XCTAssertFalse(try XCTUnwrap(window.state.tabs.first).isPreview)
        XCTAssertEqual(controller.documents[try XCTUnwrap(window.state.selectedDocumentID)]?.url, url)
        XCTAssertNil(window.pendingFileOpen)
        XCTAssertNil(controller.downloadStates[url])
        XCTAssertEqual(alerts, 0)
    }

    func testCloudSelectionChangeCancelsOpenWithoutStealingSelectionOnCompletion() async throws {
        let provider = installCloudProvider()
        let cloud = try fixture("Cloud")
        let local = try fixture("Local")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        provider.set(.notDownloaded, at: cloud)
        let cloudTask = try XCTUnwrap(controller.openFileEntry(try XCTUnwrap(workspace.tree.entry(at: cloud.lastPathComponent)), workspace: workspace, in: window, preview: true))
        try await waitForCloud { provider.starts(cloud) == 1 }
        let localTask = try XCTUnwrap(controller.openFileEntry(try XCTUnwrap(workspace.tree.entry(at: local.lastPathComponent)), workspace: workspace, in: window, preview: true))
        await localTask.value
        await cloudTask.value
        provider.set(.available, at: cloud)
        await controller.refreshWorkspaceTrees()

        XCTAssertEqual(window.selectedPath, local.lastPathComponent)
        XCTAssertEqual(window.state.tabs.count, 1)
        XCTAssertFalse(controller.documents.values.contains { $0.url == cloud })
        XCTAssertNil(controller.downloadStates[cloud])
    }

    func testCloudOpenCancelledBeforeTaskStartsDoesNotReplaceNewRequest() async throws {
        _ = installCloudProvider()
        let first = try fixture("First")
        let second = try fixture("Second")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let old = try XCTUnwrap(controller.openFileEntry(try XCTUnwrap(workspace.tree.entry(at: first.lastPathComponent)), workspace: workspace, in: window, preview: true))
        let current = try XCTUnwrap(controller.openFileEntry(try XCTUnwrap(workspace.tree.entry(at: second.lastPathComponent)), workspace: workspace, in: window, preview: true))
        await old.value; await current.value
        XCTAssertEqual(window.selectedPath, second.lastPathComponent)
        XCTAssertEqual(window.state.tabs.count, 1)
    }

    func testCloudTimeoutKeepsOpenIntentAndOpensAfterLaterExternalDownload() async throws {
        let provider = installCloudProvider(attempts: 3)
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let entry = try XCTUnwrap(workspace.tree.entry(at: url.lastPathComponent))
        provider.set(.notDownloaded, at: url)
        var alerts = 0
        OutlineWorkspaceDialogs.alertHandler = { _ in alerts += 1; return .alertFirstButtonReturn }
        let task = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        await task.value
        guard case .delayed(let reason) = controller.downloadStates[url] else { return XCTFail("Expected a retryable timeout") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(window.state.tabs.isEmpty)
        XCTAssertNotNil(window.pendingFileOpen)
        XCTAssertNil(window.pendingFileOpen?.task)
        XCTAssertEqual(alerts, 0)

        provider.set(.available, at: url)
        await controller.refreshWorkspaceTrees()
        await window.pendingFileOpen?.task?.value
        XCTAssertEqual(window.state.tabs.count, 1)
        XCTAssertEqual(window.selectedPath, url.lastPathComponent)
        XCTAssertNil(controller.downloadStates[url])
        XCTAssertEqual(provider.starts(url), 1)
    }

    func testCloudFailureRetryClearsErrorAndWindowCloseCancelsPendingOpen() async throws {
        let provider = installCloudProvider()
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let entry = try XCTUnwrap(workspace.tree.entry(at: url.lastPathComponent))
        provider.set(.failed("offline"), at: url)
        let first = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        await first.value
        XCTAssertEqual(controller.downloadStates[url], .failed("offline"))
        provider.set(.notDownloaded, at: url)
        let retry = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        try await waitForCloud { provider.starts(url) == 2 }
        XCTAssertTrue(controller.downloadStates[url]?.isInProgress == true)
        let closed = await controller.closeWindow(window)
        XCTAssertTrue(closed)
        await retry.value
        provider.set(.available, at: url)
        await controller.refreshWorkspaceTrees()
        XCTAssertTrue(window.state.tabs.isEmpty)
        XCTAssertNil(window.pendingFileOpen)
        XCTAssertTrue(controller.documents.isEmpty)
    }

    func testCloudSearchCancellationDoesNotCancelSharedFileOpen() async throws {
        let provider = installCloudProvider()
        let url = try fixture()
        let resolved = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == resolved.id })
        provider.set(.notDownloaded, at: url)
        let search = Task { try await self.controller.search("Saved", workspace: resolved, downloadMissing: true) }
        try await waitForCloud { provider.starts(url) == 1 }
        let open = try XCTUnwrap(controller.openFileEntry(try XCTUnwrap(resolved.tree.entry(at: url.lastPathComponent)), workspace: resolved, in: window, preview: true))
        try await waitForCloud { self.controller.downloadWaiters[url] == 2 }
        search.cancel()
        do { _ = try await search.value; XCTFail("Expected search cancellation") }
        catch is CancellationError { }
        try await waitForCloud { self.controller.downloadWaiters[url] == 1 }
        XCTAssertTrue(controller.downloadStates[url]?.isInProgress == true)
        provider.set(.available, at: url)
        await open.value
        XCTAssertEqual(provider.starts(url), 1)
        XCTAssertEqual(window.state.tabs.count, 1)
    }

    func testCloudRetryAfterExternalCompletionImmediatelyClearsFailureState() async throws {
        let provider = installCloudProvider(attempts: 2)
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let entry = try XCTUnwrap(workspace.tree.entry(at: url.lastPathComponent))
        provider.set(.failed("offline"), at: url)
        let first = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        await first.value
        XCTAssertEqual(controller.downloadStates[url], .failed("offline"))
        provider.set(.available, at: url)
        let retry = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        await retry.value
        XCTAssertEqual(window.state.tabs.count, 1)
        XCTAssertNil(controller.downloadStates[url])
        XCTAssertEqual(provider.starts(url), 1)
    }

    func testCloudUnsupportedFileDownloadsBeforeOpeningExternalApplication() async throws {
        let provider = installCloudProvider()
        let url = root.appendingPathComponent("image.png")
        try Data([1, 2, 3]).write(to: url)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let entry = try XCTUnwrap(workspace.tree.entry(at: url.lastPathComponent))
        var external: [URL] = []
        controller.openUnsupportedFile = { external.append($0) }
        provider.set(.notDownloaded, at: url)
        let task = try XCTUnwrap(controller.openFileEntry(entry, workspace: workspace, in: window, preview: true))
        try await waitForCloud { provider.starts(url) == 1 }
        XCTAssertTrue(external.isEmpty)
        XCTAssertTrue(controller.downloadStates[url]?.isInProgress == true)
        provider.set(.available, at: url)
        await task.value
        XCTAssertEqual(external, [url])
        XCTAssertTrue(window.state.tabs.isEmpty)
        XCTAssertNil(window.pendingFileOpen)
        XCTAssertNil(controller.downloadStates[url])
    }

    func testCloudSearchFailureReturnsPartialResultsAndUnsearchedCount() async throws {
        let provider = installCloudProvider(attempts: 2)
        let missing = try fixture("Cloud")
        let local = try fixture("Local")
        let workspace = try await controller.openWorkspace(root)
        provider.set(.notDownloaded, at: missing)
        let result = try await controller.search("Saved", workspace: workspace, downloadMissing: true)
        XCTAssertEqual(result.missing, 1)
        XCTAssertTrue(result.hits.contains { $0.url == local && $0.snippet == "Saved body" })
        guard case .delayed = controller.downloadStates[missing] else { return XCTFail("Expected retryable download delay") }
    }

    func testCloudSettingsPersistenceFailureUsesOneInlineNoticeAndCanRetry() async throws {
        let provider = installCloudProvider(attempts: 2)
        let workspace = try await controller.openWorkspace(root)
        let machineID = try XCTUnwrap(defaults.string(forKey: "WorkspaceMachineID"))
        let settings = OutlineWorkspaceStorage(root: root, machineID: machineID).machineURL
        provider.set(.notDownloaded, at: settings)
        var alerts = 0
        OutlineWorkspaceDialogs.alertHandler = { _ in alerts += 1; return .alertFirstButtonReturn }
        await controller.persistNow()
        await controller.persistNow()
        XCTAssertNotNil(workspace.syncError)
        XCTAssertEqual(alerts, 0)
        provider.set(.available, at: settings)
        await controller.persistNow()
        XCTAssertNil(workspace.syncError)
    }

    private func fixture(_ name: String = "Alpha") throws -> URL {
        let url = root.appendingPathComponent(name).appendingPathExtension("robocoutline")
        try Data("#\(name)\n\tSaved body".utf8).write(to: url)
        return url
    }

    private func importedFixture(_ name: String = "Imported.md") async throws -> (OutlineDocumentSession, OutlineWorkspaceWindow, URL, Data) {
        let url = root.appendingPathComponent(name).standardizedFileURL.resolvingSymlinksInPath()
        let data = Data("#Literal heading\r\n\tLiteral TAB\r\n".utf8)
        try data.write(to: url)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window, preview: true)
        return (try XCTUnwrap(opened), window, url, data)
    }

    private func importBackups() throws -> [URL] {
        let directory = localRoot.appendingPathComponent("ImportBackups")
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    private func editableNameField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.editableNameField(in: $0) }.first
    }

    private func answerRename(with name: String, initial: String, fixedSuffix: String? = nil) {
        OutlineWorkspaceDialogs.alertHandler = { alert in
            guard let field = self.editableNameField(in: alert.accessoryView) else {
                XCTFail("Unexpected alert: \(alert.messageText)")
                return .alertSecondButtonReturn
            }
            XCTAssertEqual(field.stringValue, initial)
            if let fixedSuffix {
                let labels = (alert.accessoryView as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField }.filter { !$0.isEditable }
                XCTAssertEqual(labels?.map(\.stringValue), [fixedSuffix])
            } else { XCTAssertTrue(alert.accessoryView is NSTextField) }
            field.stringValue = name
            return .alertFirstButtonReturn
        }
    }

    func testRenameDialogKeepsNameFieldReadableBesideFixedExtension() async {
        for suffix in [".md", ".robocoutline"] {
            OutlineWorkspaceDialogs.alertHandler = { alert in
                alert.layout()
                alert.window.contentView?.layoutSubtreeIfNeeded()
                guard let field = self.editableNameField(in: alert.accessoryView),
                      let stack = alert.accessoryView as? NSStackView,
                      let extensionLabel = stack.arrangedSubviews.compactMap({ $0 as? NSTextField }).first(where: { !$0.isEditable }) else {
                    XCTFail("The name field and fixed extension must both be present")
                    return .alertSecondButtonReturn
                }
                XCTAssertGreaterThanOrEqual(field.frame.width, 300)
                XCTAssertGreaterThanOrEqual(field.frame.height, 24)
                XCTAssertLessThanOrEqual(field.frame.maxX, extensionLabel.frame.minX)
                return .alertSecondButtonReturn
            }
            _ = await controller.askName(title: String(localized: "Rename"), initial: "A document with a readable filename", fixedSuffix: suffix)
        }
    }

    func testFileRenameLocksNativeExtensionAndPreservesUndo() async throws {
        let source = try fixture("Original.v1")
        let workspace = try await controller.openWorkspace(root)
        let entry = try XCTUnwrap(workspace.tree.children?.first { $0.name == source.lastPathComponent })
        answerRename(with: "Renamed.v2", initial: "Original.v1", fixedSuffix: ".robocoutline")
        await controller.rename(entry, workspace: workspace)
        let destination = root.appendingPathComponent("Renamed.v2.robocoutline")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        await controller.undoFiles(workspace, redo: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        await controller.undoFiles(workspace, redo: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testImportedRenameUpdatesReferencesUndoRedoAndAutomaticConversion() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        let baseline = session.savedDocument
        let entry = try XCTUnwrap(workspace.tree.children?.first { $0.name == source.lastPathComponent })
        let renamed = source.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        answerRename(with: "Renamed", initial: "Imported", fixedSuffix: ".md")
        await controller.rename(entry, workspace: workspace)
        XCTAssertEqual(session.title, "Renamed.md")
        XCTAssertEqual(session.importedFrom, renamed)
        XCTAssertEqual(session.importedSource?.url, renamed)
        XCTAssertEqual(session.importedSource?.data, originalData)
        XCTAssertEqual(session.savedDocument, baseline)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(window.selectedPath, "Renamed.md")
        let reference = try XCTUnwrap(session.importedSource)
        XCTAssertEqual(try OutlineFileAccess.resolve(.init(path: renamed.path, bookmark: reference.bookmark)).standardizedFileURL, renamed)
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(session.importedFrom, source)
        XCTAssertEqual(window.selectedPath, "Imported.md")
        await controller.undoFiles(workspace, redo: true)
        XCTAssertEqual(session.importedFrom, renamed)
        let reopened = try await controller.openDocument(renamed, in: window)
        XCTAssertTrue(reopened === session)
        XCTAssertEqual(window.state.tabs.count, 1)
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.deletingPathExtension().appendingPathExtension("robocoutline").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.deletingPathExtension().appendingPathExtension("robocoutline").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
        let backup = try XCTUnwrap(try importBackups().first)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("Renamed.md")), originalData)
        let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: backup.appendingPathComponent("metadata.json"))) as? [String: Any]
        XCTAssertEqual(metadata?["sourcePath"] as? String, renamed.path)
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: renamed), originalData)
    }

    func testFolderRenameFollowsImportedDescendantsAndRecoveryWithoutChangingEdits() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder.v1"), withIntermediateDirectories: true)
        let (session, window, source, _) = try await importedFixture("Folder.v1/Input.TXT")
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        let baseline = session.document.textDocument
        var edited = baseline
        edited.blocks[0].text += " edited"
        session.restoreHistory(edited)
        try await controller.localStore.saveRecovery(controller.recoveryRecord(session))
        let folder = try XCTUnwrap(workspace.tree.children?.first { $0.name == "Folder.v1" })
        answerRename(with: "Folder.v2", initial: "Folder.v1")
        await controller.rename(folder, workspace: workspace)
        let renamed = source.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Folder.v2/Input.TXT")
        XCTAssertEqual(session.importedFrom, renamed)
        XCTAssertEqual(session.importedSource?.url, renamed)
        XCTAssertEqual(session.document.textDocument, edited)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(window.selectedPath, "Folder.v2/Input.TXT")
        XCTAssertEqual(controller.capturedState(window).tabs.first?.relativePath, "Folder.v2/Input.TXT")
        let records = try await controller.localStore.recoveryRecords()
        XCTAssertEqual(records.first { $0.id == session.id }?.importedSource?.url, renamed)
        XCTAssertEqual(records.first { $0.id == session.id }?.path, renamed.path)
        session.undoManager.undo()
        XCTAssertEqual(session.document.textDocument, baseline)
        XCTAssertFalse(session.isDirty)
        session.undoManager.redo()
        XCTAssertEqual(session.document.textDocument, edited)
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(session.importedFrom, source)
        await controller.undoFiles(workspace, redo: true)
        XCTAssertEqual(session.importedFrom, renamed)
    }

    func testExtensionlessRenameCannotAddExtensionAndCollisionKeepsSourceReferences() async throws {
        let source = root.appendingPathComponent("README")
        try Data("Original".utf8).write(to: source)
        let workspace = try await controller.openWorkspace(root)
        let entry = try XCTUnwrap(workspace.tree.children?.first { $0.name == "README" })
        OutlineWorkspaceDialogs.alertHandler = { alert in
            if let field = self.editableNameField(in: alert.accessoryView) {
                field.stringValue = "README.md"
                return .alertFirstButtonReturn
            }
            return .alertSecondButtonReturn
        }
        await controller.rename(entry, workspace: workspace)
        await Task.yield()
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathExtension("md").path))
        XCTAssertFalse(workspace.history.canUndo)
        answerRename(with: "Instructions", initial: "README")
        await controller.rename(entry, workspace: workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Instructions").path))

        let (session, _, imported, originalData) = try await importedFixture()
        let taken = imported.deletingLastPathComponent().appendingPathComponent("Taken.md")
        try Data("Do not overwrite".utf8).write(to: taken)
        await controller.refreshWorkspaceTrees()
        let importedEntry = try XCTUnwrap(workspace.tree.children?.first { $0.name == imported.lastPathComponent })
        OutlineWorkspaceDialogs.alertHandler = { alert in
            if let field = self.editableNameField(in: alert.accessoryView) { field.stringValue = "Taken"; return .alertFirstButtonReturn }
            return .alertSecondButtonReturn
        }
        await controller.rename(importedEntry, workspace: workspace)
        await Task.yield()
        XCTAssertEqual(try Data(contentsOf: taken), Data("Do not overwrite".utf8))
        XCTAssertEqual(try Data(contentsOf: imported), originalData)
        XCTAssertEqual(session.importedFrom, imported)
        XCTAssertEqual(session.importedSource?.url, imported)
    }

    func testUneditedImportClosesWithoutConfirmationAndUndoReturnsToClean() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        var prompts = 0
        OutlineWorkspaceDialogs.alertHandler = { _ in prompts += 1; return .alertSecondButtonReturn }
        XCTAssertFalse(session.isDirty)
        XCTAssertTrue(try XCTUnwrap(window.state.tabs.first).isPreview)
        var edited = session.document.textDocument
        edited.blocks[0].text += " edited"
        session.restoreHistory(edited)
        XCTAssertTrue(session.isDirty)
        session.undoManager.undo()
        XCTAssertFalse(session.isDirty)
        await controller.closeTab(session.id, from: window)
        XCTAssertEqual(prompts, 0)
        XCTAssertNil(controller.documents[session.id])
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        XCTAssertTrue(try importBackups().isEmpty)
    }

    func testEditedImportCreatesPermanentBackupAndSupportsFileUndoRedo() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        let destination = source.deletingPathExtension().appendingPathExtension("robocoutline")
        var edited = session.document.textDocument
        edited.blocks[0].text += " edited"
        session.restoreHistory(edited)
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(session.url, destination)
        XCTAssertNil(session.importedFrom)
        XCTAssertNil(session.importedSource)
        XCTAssertEqual(window.selectedPath, "Imported.robocoutline")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try MarkdownOutlineDecoder.decodeDocument(String(contentsOf: destination, encoding: .utf8)).blocks.map(\.text), edited.blocks.map(\.text))
        let backup = try XCTUnwrap(try importBackups().first)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(source.lastPathComponent)), originalData)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(OutlineImportBackupMetadata.self, from: Data(contentsOf: backup.appendingPathComponent("metadata.json")))
        XCTAssertEqual(metadata.documentID, session.id)
        XCTAssertEqual(metadata.sourcePath, source.path)
        XCTAssertEqual(metadata.destinationPath, destination.path)

        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        await controller.undoFiles(workspace, redo: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    }

    func testUneditedImportSavesBesideSourceWithoutDialog() async throws {
        let directory = root.appendingPathComponent("Subfolder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (index, name) in ["Subfolder/Report.v2.TXT", "Other.MD"].enumerated() {
            let (session, window, source, originalData) = try await importedFixture(name)
            let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
            let destination = source.deletingPathExtension().appendingPathExtension("robocoutline")
            let saved = await controller.save(session)
            XCTAssertTrue(saved)
            XCTAssertEqual(session.url, destination)
            XCTAssertFalse(session.isDirty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
            let backups = try importBackups()
            XCTAssertEqual(backups.count, index + 1)
            let backup = try XCTUnwrap(backups.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent(source.lastPathComponent).path) })
            XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(source.lastPathComponent)), originalData)
            await controller.undoFiles(workspace, redo: false)
            XCTAssertEqual(try Data(contentsOf: source), originalData)
        }
    }

    func testImportNameCollisionsShowDialogAndCancelWithoutChanges() async throws {
        var prompts = 0
        for kind in ["File", "Directory", "Symlink"] {
            let (session, _, source, originalData) = try await importedFixture("\(kind).md")
            session.document.textDocument.blocks[0].text += " edited"
            let destination = source.deletingPathExtension().appendingPathExtension("robocoutline")
            switch kind {
            case "File": try Data("Existing file".utf8).write(to: destination)
            case "Directory": try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            default: try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: root.appendingPathComponent("Missing").path)
            }
            OutlineWorkspaceDialogs.saveDestinationHandler = { panel in
                prompts += 1
                XCTAssertEqual(panel.directoryURL?.standardizedFileURL.resolvingSymlinksInPath(), source.deletingLastPathComponent())
                XCTAssertEqual(panel.nameFieldStringValue, destination.lastPathComponent)
                return nil
            }
            let saved = await controller.save(session)
            XCTAssertFalse(saved)
            XCTAssertTrue(session.isDirty)
            XCTAssertNil(session.url)
            XCTAssertEqual(try Data(contentsOf: source), originalData)
            XCTAssertTrue(try importBackups().isEmpty)
            XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: destination.path))
        }
        XCTAssertEqual(prompts, 3)
    }

    func testImportCollisionSavesToDialogSelectionWithoutOverwritingDefault() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        session.document.textDocument.blocks[0].text += " edited"
        let occupied = source.deletingPathExtension().appendingPathExtension("robocoutline")
        let occupiedData = Data("Existing document".utf8)
        try occupiedData.write(to: occupied)
        let selected = root.appendingPathComponent("Selected.robocoutline")
        var prompts = 0
        OutlineWorkspaceDialogs.saveDestinationHandler = { _ in prompts += 1; return selected }
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(session.url, selected)
        XCTAssertEqual(try Data(contentsOf: occupied), occupiedData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
    }

    func testImportCollisionDuringWriteFallsBackToDialog() async throws {
        // Creating the backup directory at the candidate forces a collision
        // after the initial destination check, using the real filesystem path.
        localRoot = root.appendingPathComponent("Imported.robocoutline")
        controller = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot)
        let (session, window, source, originalData) = try await importedFixture()
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: localRoot.path))
        session.document.textDocument.blocks[0].text += " edited"
        let selected = root.appendingPathComponent("AfterCollision.robocoutline")
        var prompts = 0
        OutlineWorkspaceDialogs.saveDestinationHandler = { _ in
            prompts += 1
            XCTAssertTrue(FileManager.default.fileExists(atPath: self.localRoot.appendingPathComponent("ImportBackups").path))
            return selected
        }
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(session.url, selected)
        XCTAssertEqual(try localRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory, true)
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
    }

    func testBackupFailureDoesNotSaveOrRemoveImportSource() async throws {
        let (session, _, source, originalData) = try await importedFixture()
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        try Data("block backup directory".utf8).write(to: localRoot.appendingPathComponent("ImportBackups"))
        let destination = root.appendingPathComponent("Converted.robocoutline")
        let saved = await controller.save(session, destination: destination)
        await Task.yield()
        XCTAssertFalse(saved)
        XCTAssertFalse(session.isDirty)
        XCTAssertNil(session.url)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testFailedDestinationWriteKeepsImportAndBackup() async throws {
        let (session, _, source, originalData) = try await importedFixture()
        let destination = root.appendingPathComponent("Missing/Converted.robocoutline")
        let saved = await controller.save(session, destination: destination)
        await Task.yield()
        XCTAssertFalse(saved)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        let backup = try XCTUnwrap(try importBackups().first)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(source.lastPathComponent)), originalData)
    }

    func testExternallyChangedImportIsRetainedAfterSavingOutline() async throws {
        let (session, _, source, originalData) = try await importedFixture()
        let external = Data("External changes".utf8)
        try external.write(to: source)
        let destination = root.appendingPathComponent("Converted.robocoutline")
        let saved = await controller.save(session, destination: destination)
        await Task.yield()
        XCTAssertTrue(saved)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: source), external)
        let backup = try XCTUnwrap(try importBackups().first)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(source.lastPathComponent)), originalData)
        session.document.textDocument.blocks[0].text += " again"
        let savedAgain = await controller.save(session)
        XCTAssertTrue(savedAgain)
        XCTAssertEqual(try Data(contentsOf: source), external)
        XCTAssertEqual(try importBackups().count, 1)
    }

    func testExplicitSaveOfUneditedImportBacksUpSourceAndRejectsOverwritingIt() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        let workspace = try XCTUnwrap(controller.workspaces[try XCTUnwrap(window.workspaceID)])
        let overwritten = await controller.save(session, destination: source)
        await Task.yield()
        XCTAssertFalse(overwritten)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        let saved = await controller.save(session, destination: root.appendingPathComponent("Copy.robocoutline"))
        XCTAssertTrue(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let backup = try XCTUnwrap(try importBackups().first)
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(source.lastPathComponent)), originalData)
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
    }

    func testImportSaveCannotOverwriteAnotherOpenDocument() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        session.document.textDocument.blocks[0].text += " edited"
        let destination = try fixture("AlreadyOpen")
        let existingData = try Data(contentsOf: destination)
        _ = try await controller.openDocument(destination, in: window)
        let saved = await controller.save(session, destination: destination)
        await Task.yield()
        XCTAssertFalse(saved)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: destination), existingData)
        XCTAssertEqual(try Data(contentsOf: source), originalData)
        XCTAssertTrue(try importBackups().isEmpty)
    }

    func testRecoveryRetainsImportBaselineAndOriginalBytes() async throws {
        let (session, window, source, originalData) = try await importedFixture()
        let baseline = session.document.textDocument
        session.document.textDocument.blocks[0].text += " recovered edit"
        let record = controller.recoveryRecord(session)
        try await controller.localStore.saveRecovery(record)
        let records = try await controller.localStore.recoveryRecords()
        let persisted = try XCTUnwrap(records.first)
        XCTAssertEqual(persisted.importedSource?.data, originalData)
        XCTAssertNotNil(controller.capturedState(window).tabs.first?.bookmark)
        await controller.removeDocument(session.id, from: window)
        await controller.recover(persisted)
        let recovered = try XCTUnwrap(controller.documents[session.id])
        XCTAssertTrue(recovered.isDirty)
        XCTAssertEqual(recovered.importedFrom, source)
        XCTAssertEqual(recovered.importedSource?.data, originalData)
        XCTAssertEqual(recovered.savedDocument, baseline)
        recovered.document.textDocument = baseline
        XCTAssertFalse(recovered.isDirty)
    }

    func testImportedTextFilesKeepEveryLineAsBodyAndReopenWithoutStructure() async throws {
        let lines = ["com.roboc.outline.version=999", "#Heading", "#\tChild", "\tLiteral tab", "\\#Literal escape", ""]
        let data = Data(lines.joined(separator: "\n").utf8)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        for ext in ["md", "txt", "MD"] {
            let source = root.appendingPathComponent("Imported-\(ext).\(ext)")
            try data.write(to: source)
            let opened = try await controller.openDocument(source, in: window)
            let session = try XCTUnwrap(opened)
            XCTAssertNil(session.url)
            XCTAssertEqual(session.importedFrom, source.standardizedFileURL.resolvingSymlinksInPath())
            XCTAssertFalse(session.isDirty)
            let expected = Array(lines.dropLast())
            XCTAssertEqual(session.document.textDocument.blocks.map(\.text), expected)
            XCTAssertTrue(session.document.textDocument.blocks.allSatisfy { $0.kind == .body && $0.bodyDisplayIndent == 0 })

            let savedURL = root.appendingPathComponent("Imported-\(ext).robocoutline")
            try Data(MarkdownOutlineEncoder.encode(session.document.textDocument).utf8).write(to: savedURL)
            let reopened = try await controller.openDocument(savedURL, in: window)
            let saved = try XCTUnwrap(reopened)
            XCTAssertEqual(saved.document.textDocument.blocks.map(\.text), expected)
            XCTAssertTrue(saved.document.textDocument.blocks.allSatisfy { $0.kind == .body && $0.bodyDisplayIndent == 0 })
            XCTAssertEqual(try Data(contentsOf: source), data)
        }
    }

    func testNativeExtensionStillDecodesOutlineAndRejectsUnsupportedVersions() async throws {
        let source = root.appendingPathComponent("Native.ROBOCOUTLINE")
        try Data("com.roboc.outline.version=1\n#- Heading\n#\tChild\n\tBody".utf8).write(to: source)
        let opened = try await controller.openDocument(source)
        let session = try XCTUnwrap(opened)
        XCTAssertEqual(session.document.textDocument.blocks.map(\.kind), [.heading, .heading, .body])
        XCTAssertEqual(session.document.textDocument.blocks.map(\.text), ["Heading", "Child", "Body"])
        XCTAssertEqual(session.document.textDocument.blocks[0].attributes.foldState, .collapsed)
        XCTAssertFalse(session.isDirty)

        let unsupported = root.appendingPathComponent("Unsupported.robocoutline")
        try Data("com.roboc.outline.version=999\n#Heading".utf8).write(to: unsupported)
        do {
            _ = try await controller.openDocument(unsupported)
            XCTFail("Native documents must still validate the format version")
        } catch {
            XCTAssertEqual(error as? MarkdownOutlineDecodingError, .unsupportedFileFormatVersion("999"))
        }
    }

    func testTabAndFileSelectionSynchronizeFileHighlightAndPreserveDocumentWidths() async throws {
        let firstURL = try fixture("Alpha")
        let secondURL = try fixture("A considerably longer heading")
        let workspace = try await controller.openWorkspace(root)
        let model = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let openedFirst = try await controller.openDocument(firstURL, in: model)
        let openedSecond = try await controller.openDocument(secondURL, in: model)
        let first = try XCTUnwrap(openedFirst)
        let second = try XCTUnwrap(openedSecond)
        first.editor.navigatorWidth = 176
        second.editor.navigatorWidth = 318
        let hosting = NSHostingView(rootView: OutlineWorkspaceWindowRoot(windowID: model.id, controller: controller)
            .environmentObject(OutlineEditorFontSettings(defaults: defaults)))
        let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        native.contentView = hosting
        defer { native.contentView = nil }

        func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
        }
        func layoutAndCheck(_ width: Double, file: StaticString = #filePath, line: UInt = #line) throws {
            // Sample each layout turn, so a later deferred restore cannot hide a wrong first width.
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                hosting.layoutSubtreeIfNeeded()
                let resolver = try XCTUnwrap(descendants(OutlineSplitPositionKeeper.Resolver.self, in: hosting)
                    .first { $0.minimumWidth == 140 })
                let split = try XCTUnwrap(resolver.split)
                XCTAssertEqual(split.subviews[0].frame.width, width, accuracy: 1, file: file, line: line)
                let files = try XCTUnwrap(descendants(OutlineSplitPositionKeeper.Resolver.self, in: hosting)
                    .first { $0.minimumWidth == 180 }?.split)
                XCTAssertEqual(files.subviews[0].frame.width, 240, accuracy: 1, file: file, line: line)
            }
        }
        try layoutAndCheck(318)
        XCTAssertEqual(model.selectedPath, secondURL.lastPathComponent)
        for _ in 0..<2 {
            // File rows call openDocument, which focuses an already open document.
            _ = try await controller.openDocument(firstURL, in: model, preview: true)
            XCTAssertEqual(model.selectedPath, firstURL.lastPathComponent)
            try layoutAndCheck(176)
            _ = try await controller.openDocument(secondURL, in: model, preview: true)
            XCTAssertEqual(model.selectedPath, secondURL.lastPathComponent)
            try layoutAndCheck(318)
            for session in [first, second] {
                let tab = try XCTUnwrap(descendants(OutlineTabDragRegion.DragView.self, in: hosting)
                    .first { $0.documentID == session.id })
                let point = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: native.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.sendEvent(event)
                let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: native.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
                NSApp.sendEvent(up)
                XCTAssertEqual(model.state.selectedDocumentID, session.id)
                XCTAssertEqual(model.selectedPath, session.url?.lastPathComponent)
                try layoutAndCheck(session === first ? 176 : 318)
            }
        }
        XCTAssertEqual(first.editor.navigatorWidth, 176)
        XCTAssertEqual(second.editor.navigatorWidth, 318)
        XCTAssertEqual(model.state.fileTreeWidth, 240)
        // The press observer must exclude the close-button area of a background tab.
        let firstTab = try XCTUnwrap(descendants(OutlineTabDragRegion.DragView.self, in: hosting)
            .first { $0.documentID == first.id })
        let titlePoint = firstTab.convert(NSPoint(x: firstTab.bounds.midX, y: firstTab.bounds.midY), to: nil)
        let region = try XCTUnwrap(descendants(OutlineImmediateClickRegion.Region.self, in: hosting)
            .first { $0.bounds.contains($0.convert(titlePoint, from: nil)) })
        let closePoint = region.convert(NSPoint(x: 18, y: 16), to: nil)
        native.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: closePoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: native.windowNumber, context: nil,
                eventNumber: type == .leftMouseDown ? 1 : 2, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            NSApp.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(model.state.selectedDocumentID, second.id)
    }

    func testRepeatedSelectionDoesNotRepublishDocumentButStillRevealsItsFile() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        var changes = 0
        let token = window.$state.dropFirst().sink { _ in changes += 1 }
        defer { token.cancel() }
        window.selectedPath = nil
        controller.selectDocument(session.id, in: window)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(window.selectedPath, url.lastPathComponent)
        XCTAssertTrue(controller.focusOpenDocument(at: url, preview: true) === session)
        XCTAssertTrue(controller.focusOpenDocument(at: url, preview: false) === session)
        XCTAssertEqual(changes, 0)
    }

    func testPreviewReplacementCompletesAndExplicitSelectionCancelsOlderRequests() async throws {
        let firstURL = try fixture("Alpha")
        let secondURL = try fixture("Beta")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let firstOpened = try await controller.openDocument(firstURL, in: window, preview: true)
        let first = try XCTUnwrap(firstOpened)
        let secondOpened = try await controller.openDocument(secondURL, in: window, preview: true)
        let second = try XCTUnwrap(secondOpened)
        XCTAssertNil(controller.documents[first.id])
        XCTAssertEqual(window.state.tabs.map(\.documentID), [second.id])
        XCTAssertEqual(window.state.selectedDocumentID, second.id)
        XCTAssertTrue(try XCTUnwrap(window.state.tabs.first).isPreview)
        let pendingRequest = window.openRequestID
        controller.selectDocument(second.id, in: window)
        XCTAssertNotEqual(window.openRequestID, pendingRequest)
        controller.pin(second.id)
        XCTAssertFalse(try XCTUnwrap(window.state.tabs.first).isPreview)
    }

    func testImmediateClickRegionSelectsOnceOnPressAndKeepsDoubleClickAndExclusion() throws {
        var presses: [Int] = []
        let hosting = NSHostingView(rootView: Color.clear.frame(width: 240, height: 32)
            .background(OutlineImmediateClickRegion(excludedRect: NSRect(x: 10, y: 4, width: 16, height: 24)) { presses.append($0) }))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 240, height: 32),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        func press(_ x: CGFloat, count: Int) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
                location: NSPoint(x: x, y: 16), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
            NSApp.sendEvent(event)
        }
        try press(100, count: 1)
        XCTAssertEqual(presses, [1])
        RunLoop.main.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.05))
        XCTAssertEqual(presses, [1])
        try press(100, count: 2)
        XCTAssertEqual(presses, [1, 2])
        try press(18, count: 1)
        XCTAssertEqual(presses, [1, 2])
        try press(3, count: 1)
        try press(237, count: 1)
        XCTAssertEqual(presses, [1, 2, 1, 1])
    }

    func testEditorViewsAndProjectionAreReusedAndCacheIsReleasedOnClose() async throws {
        let firstURL = try fixture("Alpha")
        let secondURL = try fixture("Beta")
        let workspace = try await controller.openWorkspace(root)
        let model = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let openedFirst = try await controller.openDocument(firstURL, in: model)
        let openedSecond = try await controller.openDocument(secondURL, in: model)
        let first = try XCTUnwrap(openedFirst)
        let second = try XCTUnwrap(openedSecond)
        let settings = OutlineEditorFontSettings(defaults: defaults)
        let hosting = NSHostingView(rootView: OutlineWorkspaceWindowRoot(windowID: model.id, controller: controller)
            .environmentObject(settings))
        let native = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 1000, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        native.contentView = hosting
        native.makeKeyAndOrderFront(nil)
        defer { native.contentView = nil; model.editorViewCache.removeAll() }
        func layout() {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosting.layoutSubtreeIfNeeded()
        }
        layout()
        let secondEntry = model.editorViewCache.entry(for: second.editor)
        let secondScroll = try XCTUnwrap(secondEntry.scrollView)
        let secondNavigator = try XCTUnwrap(secondEntry.navigatorView)
        native.makeFirstResponder(secondScroll.documentView)
        controller.selectDocument(first.id, in: model)
        layout()
        XCTAssertFalse(native.firstResponder === secondScroll.documentView)
        let firstEntry = model.editorViewCache.entry(for: first.editor)
        let firstScroll = try XCTUnwrap(firstEntry.scrollView)
        let firstCoordinator = try XCTUnwrap(firstEntry.coordinator)
        XCTAssertNotNil(firstEntry.projection)
        controller.selectDocument(second.id, in: model)
        layout()
        XCTAssertTrue(model.editorViewCache.entry(for: second.editor).scrollView === secondScroll)
        XCTAssertTrue(model.editorViewCache.entry(for: second.editor).navigatorView === secondNavigator)
        controller.selectDocument(first.id, in: model)
        layout()
        XCTAssertTrue(model.editorViewCache.entry(for: first.editor).scrollView === firstScroll)
        XCTAssertTrue(model.editorViewCache.entry(for: first.editor).coordinator === firstCoordinator)
        XCTAssertEqual((firstScroll.documentView as? OutlineCommandTextView)?.string, "Alpha\nSaved body")
        let firstEditor = try XCTUnwrap(firstScroll.documentView as? OutlineCommandTextView)
        first.undoManager.beginUndoGrouping()
        firstEditor.insertText("X", replacementRange: NSRange(location: 0, length: 0))
        first.undoManager.endUndoGrouping()
        layout()
        XCTAssertEqual(first.document.textDocument.blocks.first?.text, "XAlpha")
        XCTAssertEqual(second.document.textDocument.blocks.first?.text, "Beta")
        first.undoManager.undo()
        layout()
        XCTAssertEqual(firstEditor.string, "Alpha\nSaved body")
        settings.apply(NSFont.monospacedSystemFont(ofSize: 18, weight: .regular))
        layout()
        XCTAssertEqual(firstEditor.editorBaseFont.pointSize, 18)
        let navigator = try XCTUnwrap(firstEntry.navigatorView)
        let headingID = try XCTUnwrap(first.document.textDocument.blocks.first?.id)
        let point = navigator.convert(NSPoint(x: 120, y: navigator.isFlipped ? 48 : navigator.bounds.height - 48), to: nil)
        controller.fileTreeFocus = workspace.id
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: native.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            NSApp.sendEvent(event)
        }
        layout()
        XCTAssertEqual(first.editor.editorScope, .headingSubtree(headingID))
        XCTAssertNil(controller.fileTreeFocus)
        // A background update must invalidate cached data before it becomes visible again.
        controller.selectDocument(second.id, in: model)
        layout()
        first.restoreHistory(.init(blocks: [.init(kind: .body, level: 0, text: "Changed while hidden")]))
        controller.selectDocument(first.id, in: model)
        layout()
        XCTAssertEqual((firstScroll.documentView as? OutlineCommandTextView)?.string, "Changed while hidden")
        first.undoManager.undo()
        layout()
        XCTAssertEqual((firstScroll.documentView as? OutlineCommandTextView)?.string, "Alpha\nSaved body")
        await controller.removeDocument(first.id, from: model)
        XCTAssertEqual(model.editorViewCache.count, 1)
        await controller.removeDocument(second.id, from: model)
        XCTAssertEqual(model.editorViewCache.count, 0)
    }

    func testEditorViewCacheEvictsOldDisplaysWithoutDiscardingDocumentState() {
        let cache = OutlineEditorViewCache(capacity: 2)
        let first = OutlineEditorSession()
        let second = OutlineEditorSession()
        let third = OutlineEditorSession()
        first.navigatorWidth = 317
        weak var old: OutlineEditorViewCache.Entry?
        autoreleasepool { old = cache.entry(for: first) }
        _ = cache.entry(for: second)
        _ = cache.entry(for: third)
        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(old)
        XCTAssertEqual(first.navigatorWidth, 317)
    }

    func testTabSelectionPreservesClosedFoldersAndClosingTabsKeepsFileSelectionInSync() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder/Inner"), withIntermediateDirectories: true)
        let firstURL = try fixture("Alpha")
        let nestedURL = try fixture("Folder/Inner/Deep")
        let thirdURL = try fixture("Third")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let firstOpened = try await controller.openDocument(firstURL, in: window)
        let nestedOpened = try await controller.openDocument(nestedURL, in: window)
        let thirdOpened = try await controller.openDocument(thirdURL, in: window)
        let first = try XCTUnwrap(firstOpened)
        let nested = try XCTUnwrap(nestedOpened)
        let third = try XCTUnwrap(thirdOpened)
        workspace.state.expandedFolders = ["Unrelated"]
        window.selectedPath = "Folder"
        controller.selectDocument(nested.id, in: window)
        XCTAssertEqual(window.selectedPath, "Folder/Inner/Deep.robocoutline")
        XCTAssertEqual(workspace.state.expandedFolders, ["Unrelated"])
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
        await controller.closeTab(third.id, from: window)
        XCTAssertEqual(window.state.selectedDocumentID, nested.id)
        XCTAssertEqual(window.selectedPath, "Folder/Inner/Deep.robocoutline")
        await controller.closeTab(nested.id, from: window)
        XCTAssertEqual(window.state.selectedDocumentID, first.id)
        XCTAssertEqual(window.selectedPath, "Alpha.robocoutline")
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Alpha.robocoutline")
        XCTAssertEqual(workspace.state.expandedFolders, ["Unrelated"])
        await controller.closeTab(first.id, from: window)
        XCTAssertNil(window.state.selectedDocumentID)
        XCTAssertNil(window.selectedPath)
    }

    func testClosingActiveTabHighlightsRemainingFileOrItsClosedFolder() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        let nestedURL = try fixture("Folder/Deep")
        let otherURL = try fixture("Other")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let nestedOpened = try await controller.openDocument(nestedURL, in: window)
        let nested = try XCTUnwrap(nestedOpened)

        for expanded in [false, true] {
            controller.setFolderExpanded(expanded, path: "Folder", in: workspace)
            let otherOpened = try await controller.openDocument(otherURL, in: window)
            let other = try XCTUnwrap(otherOpened)
            let pendingRequest = window.openRequestID
            await controller.closeTab(other.id, from: window)
            XCTAssertEqual(window.state.selectedDocumentID, nested.id)
            XCTAssertEqual(window.selectedPath, "Folder/Deep.robocoutline")
            XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath),
                expanded ? "Folder/Deep.robocoutline" : "Folder")
            XCTAssertEqual(workspace.state.expandedFolders, expanded ? ["Folder"] : [])
            XCTAssertNotEqual(window.openRequestID, pendingRequest)
        }

        await controller.closeTab(nested.id, from: window)
        XCTAssertNil(window.state.selectedDocumentID)
        XCTAssertNil(workspace.state.visibleSelectionPath(for: window.selectedPath))
    }

    func testRenderedFileHighlightFollowsRepeatedActiveTabClosures() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        let firstURL = try fixture("Folder/Alpha")
        let secondURL = try fixture("Beta")
        let thirdURL = try fixture("Folder/Gamma")
        // Keep the tree's entry data unchanged while a large ForEach reuses its rows.
        for index in 0..<250 { _ = try fixture(String(format: "Z%03d", index)) }
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let firstOpened = try await controller.openDocument(firstURL, in: window)
        let secondOpened = try await controller.openDocument(secondURL, in: window)
        let thirdOpened = try await controller.openDocument(thirdURL, in: window)
        let first = try XCTUnwrap(firstOpened)
        let second = try XCTUnwrap(secondOpened)
        var third = try XCTUnwrap(thirdOpened)
        let hosting = NSHostingView(rootView: OutlineWorkspaceSidebar(workspace: workspace, window: window, controller: controller)
            .frame(width: 300, height: 600).background(Color.white)
            .environment(\.colorScheme, .light).accentColor(.blue))
        let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        native.contentView = hosting
        defer { native.contentView = nil }

        func regions(in view: NSView) -> [OutlineImmediateClickRegion.Region] {
            ((view as? OutlineImmediateClickRegion.Region).map { [$0] } ?? [])
                + view.subviews.flatMap { regions(in: $0) }
        }
        func checkRenderedSelection(_ expected: String, file: StaticString = #filePath, line: UInt = #line) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosting.layoutSubtreeIfNeeded()
            func visibleEntries(_ entries: [OutlineWorkspaceEntry]) -> [OutlineWorkspaceEntry] {
                entries.flatMap { entry in
                    [entry] + (workspace.state.expandedFolders.contains(entry.relativePath) ? visibleEntries(entry.children ?? []) : [])
                }
            }
            let tree = workspace.tree.sorted(mode: workspace.state.sortMode, manualOrder: workspace.metadata.manualOrder)
            let entries = visibleEntries(tree.children ?? [])
            let rowRegions = regions(in: hosting)
            let rowFrames: [NSRect] = rowRegions.map { $0.convert($0.bounds, to: hosting) }
            let visibleFrames = rowFrames.filter { $0.width > 20 && $0.height > 0 }
            let frames = visibleFrames.sorted { left, right in
                if hosting.isFlipped { return left.minY < right.minY }
                return left.maxY > right.maxY
            }
            XCTAssertEqual(frames.count, entries.count, file: file, line: line)
            guard frames.count == entries.count else { return }
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds), file: file, line: line)
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let scaleX = CGFloat(bitmap.pixelsWide) / hosting.bounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / hosting.bounds.height
            var highlighted: [String] = []
            for (entry, frame) in zip(entries, frames) {
                guard hosting.bounds.contains(NSPoint(x: frame.midX, y: frame.midY)) else { continue }
                let y = hosting.isFlipped ? frame.midY : hosting.bounds.height - frame.midY
                let color = try XCTUnwrap(bitmap.colorAt(x: Int((frame.maxX - 10) * scaleX), y: Int(y * scaleY))?.usingColorSpace(.deviceRGB), file: file, line: line)
                if color.blueComponent - color.redComponent > 0.08 { highlighted.append(entry.relativePath) }
            }
            XCTAssertEqual(highlighted, [expected], file: file, line: line)
        }

        for index in 0..<12 {
            let expanded = index.isMultiple(of: 2)
            controller.setFolderExpanded(expanded, path: "Folder", in: workspace)
            controller.selectDocument(second.id, in: window)
            try checkRenderedSelection("Beta.robocoutline")
            controller.selectDocument(third.id, in: window)
            try checkRenderedSelection(expanded ? "Folder/Gamma.robocoutline" : "Folder")
            await controller.closeTab(third.id, from: window)
            XCTAssertEqual(window.state.selectedDocumentID, first.id)
            XCTAssertEqual(window.selectedPath, "Folder/Alpha.robocoutline")
            try checkRenderedSelection(expanded ? "Folder/Alpha.robocoutline" : "Folder")
            let reopened = try await controller.openDocument(thirdURL, in: window)
            third = try XCTUnwrap(reopened)
        }
    }

    func testClosingBackgroundTabPreservesExplicitFolderSelection() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        let firstURL = try fixture()
        let secondURL = try fixture("Second")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let firstOpened = try await controller.openDocument(firstURL, in: window)
        let secondOpened = try await controller.openDocument(secondURL, in: window)
        let first = try XCTUnwrap(firstOpened)
        let second = try XCTUnwrap(secondOpened)
        let folder = try XCTUnwrap(workspace.tree.children?.first { $0.relativePath == "Folder" })
        controller.selectFileEntry(folder, in: window)
        await controller.closeTab(first.id, from: window)
        XCTAssertEqual(window.state.selectedDocumentID, second.id)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
    }

    func testTreeSelectionHighlightsImmediatelyAndFolderSelectionDoesNotCreateTab() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let file = try XCTUnwrap(workspace.tree.children?.first { $0.relativePath == url.lastPathComponent })
        let folder = try XCTUnwrap(workspace.tree.children?.first { $0.relativePath == "Folder" })

        controller.selectFileEntry(file, in: window)
        XCTAssertEqual(window.selectedPath, file.relativePath)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), file.relativePath)
        XCTAssertTrue(window.state.tabs.isEmpty)
        let opened = try await controller.openDocument(url, in: window, preview: true)
        let session = try XCTUnwrap(opened)
        XCTAssertTrue(try XCTUnwrap(window.state.tabs.first).isPreview)
        XCTAssertEqual(window.selectedPath, file.relativePath)

        let tabs = window.state.tabs.map(\.documentID)
        let requestID = window.openRequestID
        controller.selectFileEntry(folder, in: window)
        XCTAssertEqual(window.selectedPath, "Folder")
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
        XCTAssertEqual(window.state.tabs.map(\.documentID), tabs)
        XCTAssertEqual(window.state.selectedDocumentID, session.id)
        XCTAssertNotEqual(window.openRequestID, requestID)
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)

        controller.selectDocument(session.id, in: window)
        XCTAssertEqual(window.selectedPath, file.relativePath)
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)
    }

    func testManualFolderExpansionProjectsHighlightWithoutChangingSelectionOrTabs() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder/Inner"), withIntermediateDirectories: true)
        let url = try fixture("Folder/Inner/Deep")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        _ = try await controller.openDocument(url, in: window, preview: true)
        let tabs = window.state.tabs.map(\.documentID)
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")

        // A descendant's remembered expansion must not hide the closed outer folder.
        controller.setFolderExpanded(true, path: "Folder/Inner", in: workspace)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
        controller.setFolderExpanded(true, path: "Folder", in: workspace)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder/Inner/Deep.robocoutline")
        controller.setFolderExpanded(false, path: "Folder/Inner", in: workspace)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder/Inner")
        controller.setFolderExpanded(false, path: "Folder", in: workspace)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
        controller.setFolderExpanded(true, path: "Folder", in: workspace)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder/Inner")
        XCTAssertEqual(window.selectedPath, "Folder/Inner/Deep.robocoutline")
        XCTAssertEqual(window.state.tabs.map(\.documentID), tabs)
    }

    func testEditingAndSavingNestedDocumentPreservesClosedFolders() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder/Inner"), withIntermediateDirectories: true)
        let url = try fixture("Folder/Inner/Deep")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window, preview: true)
        let session = try XCTUnwrap(opened)
        session.document.textDocument.blocks[0].text += " edited"
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)
        XCTAssertEqual(window.selectedPath, "Folder/Inner/Deep.robocoutline")
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
    }

    func testVisibleSelectionDistinguishesSiblingFolderNamesAndEmptySelection() {
        var state = OutlineWorkspaceMachineState()
        state.expandedFolders = ["Folder", "Folder/Inner"]
        XCTAssertEqual(state.visibleSelectionPath(for: "Folder 2/Deep.robocoutline"), "Folder 2")
        XCTAssertEqual(state.visibleSelectionPath(for: "Folder/Inner 2/Deep.robocoutline"), "Folder/Inner 2")
        XCTAssertEqual(state.visibleSelectionPath(for: "Folder/Inner"), "Folder/Inner")
        XCTAssertNil(state.visibleSelectionPath(for: nil))
        XCTAssertNil(state.visibleSelectionPath(for: ""))
    }

    func testRestoringNestedDocumentsPreservesFolderExpansionState() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder/Inner"), withIntermediateDirectories: true)
        let firstURL = try fixture("Folder/First")
        let selectedURL = try fixture("Folder/Inner/Deep")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        _ = try await controller.openDocument(firstURL, in: window)
        _ = try await controller.openDocument(selectedURL, in: window)
        workspace.state.expandedFolders = ["Folder/Inner"]
        await controller.persistNow()

        let restored = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot)
        defer {
            restored.persistenceTask?.cancel()
            for session in restored.documents.values { session.close() }
        }
        let restoredWorkspace = try await restored.openWorkspace(root, restoring: true)
        let restoredWindow = try XCTUnwrap(restored.windows.values.first { $0.workspaceID == restoredWorkspace.id })
        XCTAssertEqual(restoredWindow.state.tabs.count, 2)
        XCTAssertEqual(restoredWindow.selectedPath, "Folder/Inner/Deep.robocoutline")
        XCTAssertEqual(restoredWorkspace.state.expandedFolders, ["Folder/Inner"])
        XCTAssertEqual(restoredWorkspace.state.visibleSelectionPath(for: restoredWindow.selectedPath), "Folder")
    }

    func testWorkspaceRestorationRejectsPathsOutsideWorkspace() async throws {
        let inside = try fixture()
        let outside = root.deletingLastPathComponent().appendingPathComponent("Outside-\(UUID()).robocoutline")
        try Data("#Outside".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.robocoutline"), withDestinationURL: outside)

        let storage = OutlineWorkspaceStorage(root: root, machineID: try XCTUnwrap(defaults.string(forKey: "WorkspaceMachineID")))
        var state = OutlineWorkspaceMachineState()
        state.windows = [.init(tabs: [
            .init(documentID: UUID(), relativePath: "../\(outside.lastPathComponent)"),
            .init(documentID: UUID(), relativePath: outside.path),
            .init(documentID: UUID(), relativePath: "link.robocoutline"),
            .init(documentID: UUID(), relativePath: inside.lastPathComponent)
        ])]
        try storage.saveMachineState(state)

        let workspace = try await controller.openWorkspace(root, restoring: true)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        XCTAssertEqual(window.state.tabs.count, 1)
        XCTAssertEqual(controller.documents.values.compactMap(\.url), [inside])
    }

    func testWorkspaceRestorationDoesNotOpenUnsupportedFilesExternally() async throws {
        let unsupported = root.appendingPathComponent("payload.json")
        try Data("{}".utf8).write(to: unsupported)
        let storage = OutlineWorkspaceStorage(root: root, machineID: try XCTUnwrap(defaults.string(forKey: "WorkspaceMachineID")))
        var state = OutlineWorkspaceMachineState()
        state.windows = [.init(tabs: [.init(documentID: UUID(), relativePath: unsupported.lastPathComponent)])]
        try storage.saveMachineState(state)
        var openedExternally: [URL] = []
        controller.openUnsupportedFile = { openedExternally.append($0) }

        let workspace = try await controller.openWorkspace(root, restoring: true)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        XCTAssertTrue(openedExternally.isEmpty)
        XCTAssertTrue(window.state.tabs.isEmpty)
        XCTAssertTrue(controller.documents.isEmpty)

        _ = try await controller.openDocument(unsupported, in: window)
        XCTAssertEqual(openedExternally, [unsupported])
    }

    func testUnsavedTabClearsFileHighlightAndKeepsChosenCreationDirectory() async throws {
        let folder = root.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let saved = try XCTUnwrap(opened)
        XCTAssertEqual(window.selectedPath, "Alpha.robocoutline")
        window.selectedPath = "Folder"
        controller.newDocument(in: window)
        let id = try XCTUnwrap(window.state.selectedDocumentID)
        XCTAssertNotEqual(id, saved.id)
        XCTAssertEqual(controller.documents[id]?.suggestedDirectory?.path, folder.path)
        XCTAssertNil(window.selectedPath)
        controller.selectDocument(saved.id, in: window)
        XCTAssertEqual(window.selectedPath, "Alpha.robocoutline")
    }

    func testImportedTabHighlightsItsSourceAndOutsideWorkspaceTabClearsHighlight() async throws {
        let markdown = root.appendingPathComponent("Imported.md")
        try Data("# Imported\nBody".utf8).write(to: markdown)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let imported = try await controller.openDocument(markdown, in: window)
        XCTAssertNotNil(imported)
        XCTAssertEqual(window.selectedPath, "Imported.md")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Outside-\(UUID()).md")
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("#Outside".utf8).write(to: outside)
        _ = try await controller.openDocument(outside, in: window)
        XCTAssertNil(window.selectedPath)
        controller.selectDocument(try XCTUnwrap(imported?.id), in: window)
        XCTAssertEqual(window.selectedPath, "Imported.md")
    }

    func testFileSelectionFollowsInternalMoveWithoutChangingSelectedTab() async throws {
        let url = try fixture()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        try await controller.moveItem("Alpha.robocoutline", to: "Folder/Renamed.robocoutline", workspace: workspace)
        XCTAssertEqual(window.state.selectedDocumentID, session.id)
        XCTAssertEqual(window.selectedPath, "Folder/Renamed.robocoutline")
        XCTAssertTrue(workspace.state.expandedFolders.isEmpty)
        XCTAssertEqual(workspace.state.visibleSelectionPath(for: window.selectedPath), "Folder")
    }

    func testDocumentNavigatorWidthsSurvivePersistenceAndDetachment() async throws {
        let firstURL = try fixture("Alpha")
        let secondURL = try fixture("Beta")
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let firstOpened = try await controller.openDocument(firstURL, in: window)
        let secondOpened = try await controller.openDocument(secondURL, in: window)
        let first = try XCTUnwrap(firstOpened)
        let second = try XCTUnwrap(secondOpened)
        first.editor.navigatorWidth = 178
        second.editor.navigatorWidth = 326
        controller.detach(second.id, from: window)
        XCTAssertEqual(second.editor.navigatorWidth, 326)
        await controller.persistNow()
        let restoredController = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot)
        defer { for session in restoredController.documents.values { session.close() } }
        _ = try await restoredController.openWorkspace(root, restoring: true)
        XCTAssertEqual(restoredController.documents[first.id]?.editor.navigatorWidth, 178)
        XCTAssertEqual(restoredController.documents[second.id]?.editor.navigatorWidth, 326)
        XCTAssertEqual(restoredController.windows.values.first { $0.state.selectedDocumentID == first.id }?.selectedPath,
                       firstURL.lastPathComponent)
        XCTAssertFalse(try XCTUnwrap(restoredController.windows.values.first {
            $0.state.selectedDocumentID == second.id
        }).state.showsFileTree)
    }

    func testLegacyWindowWidthMigratesToEachDocument() async throws {
        let url = try fixture()
        let window = OutlineWorkspaceWindow()
        window.state.headingNavigatorWidth = 294
        let opened = try await controller.openDocument(url, in: window,
            position: .init(documentID: UUID()))
        let session = try XCTUnwrap(opened)
        XCTAssertEqual(session.editor.navigatorWidth, 294)
        XCTAssertEqual(controller.capturedState(window).tabs.first?.headingNavigatorWidth, 294)
    }

    func testUnsavedDocumentRecoveryRestoresNavigatorWidth() async throws {
        let id = UUID()
        controller.registry.standaloneWindows = [.init(showsFileTree: false,
            tabs: [.init(documentID: id, headingNavigatorWidth: 306)])]
        await controller.recover(.init(id: id, path: nil, workspacePath: nil, document: .empty))
        XCTAssertEqual(controller.documents[id]?.editor.navigatorWidth, 306)
    }

    func testSplitRestoresWidthSynchronouslyAndDoesNotSaveAutomaticResizes() {
        var preferredWidth = 182.0
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        split.isVertical = true
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(NSView())
        split.adjustSubviews()
        let resolver = OutlineSplitPositionKeeper.Resolver(position: Binding(
            get: { preferredWidth }, set: { preferredWidth = $0 }), minimumWidth: 140, maximumWidth: 360)
        sidebar.addSubview(resolver)
        XCTAssertEqual(sidebar.frame.width, 182, accuracy: 1)
        split.setPosition(310, ofDividerAt: 0)
        XCTAssertEqual(sidebar.frame.width, 182, accuracy: 1)
        XCTAssertEqual(preferredWidth, 182)
        preferredWidth = 325
        resolver.restore()
        XCTAssertEqual(sidebar.frame.width, 325, accuracy: 1)
        split.setFrameSize(NSSize(width: 460, height: 400))
        split.adjustSubviews()
        XCTAssertLessThanOrEqual(sidebar.frame.width, 260)
        XCTAssertEqual(preferredWidth, 325)
        split.setFrameSize(NSSize(width: 800, height: 400))
        split.adjustSubviews()
        XCTAssertEqual(sidebar.frame.width, 325, accuracy: 1)
    }

    private func splitWidthFixture(position: Binding<Double>) -> (NSWindow, NSSplitView, OutlineSplitPositionKeeper.Resolver) {
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 800, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        window.contentView = container
        let split = NSSplitView(frame: container.bounds)
        split.isVertical = true
        container.addSubview(split)
        split.addArrangedSubview(NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400)))
        split.addArrangedSubview(NSView())
        split.adjustSubviews()
        let resolver = OutlineSplitPositionKeeper.Resolver(position: position, minimumWidth: 180, maximumWidth: 440)
        split.arrangedSubviews[0].addSubview(resolver)
        return (window, split, resolver)
    }

    private func splitMouseEvent(_ type: NSEvent.EventType, in split: NSSplitView, onDivider: Bool = true) throws -> NSEvent {
        let pane = try XCTUnwrap(split.arrangedSubviews.first)
        let point = NSPoint(x: onDivider ? pane.frame.maxX + split.dividerThickness / 2 : pane.frame.midX,
                            y: split.bounds.midY)
        let window = try XCTUnwrap(split.window)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: split.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    func testSplitDividerDragSavesWidthAfterMouseUpAndLaterLayout() throws {
        var preferred = 240.0
        let (window, split, resolver) = splitWidthFixture(position: Binding(get: { preferred }, set: { preferred = $0 }))
        defer { window.contentView = nil }
        resolver.trackDivider(try splitMouseEvent(.leftMouseDown, in: split))
        split.setPosition(315, ofDividerAt: 0)
        XCTAssertEqual(preferred, 315, accuracy: 1)
        resolver.trackDivider(try splitMouseEvent(.leftMouseUp, in: split))
        resolver.restore()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 315, accuracy: 1)
        XCTAssertEqual(preferred, 315, accuracy: 1)

        // A press in the content pane must not turn automatic resizing into a drag.
        resolver.trackDivider(try splitMouseEvent(.leftMouseDown, in: split, onDivider: false))
        split.setPosition(360, ofDividerAt: 0)
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 315, accuracy: 1)
        XCTAssertEqual(preferred, 315, accuracy: 1)
    }

    func testSplitDividerTrackingFinishesWhenNativeLoopConsumesMouseUp() throws {
        var preferred = 240.0
        let (window, split, resolver) = splitWidthFixture(position: Binding(get: { preferred }, set: { preferred = $0 }))
        defer { window.contentView = nil }
        resolver.trackDivider(try splitMouseEvent(.leftMouseDown, in: split))
        _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
        split.setPosition(320, ofDividerAt: 0)
        XCTAssertEqual(preferred, 320, accuracy: 1)

        // No mouse-up reaches the monitor. Returning to default mode must finish
        // tracking and later automatic layout must restore the newly saved width.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        split.setPosition(370, ofDividerAt: 0)
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 320, accuracy: 1)
        XCTAssertEqual(preferred, 320, accuracy: 1)
    }

    func testSplitDividerClickWithoutMovementKeepsPreferredWidthWhenWindowIsNarrow() throws {
        var preferred = 400.0
        let (window, split, resolver) = splitWidthFixture(position: Binding(get: { preferred }, set: { preferred = $0 }))
        defer { window.contentView = nil }
        split.setFrameSize(NSSize(width: 460, height: 400))
        split.adjustSubviews()
        XCTAssertLessThanOrEqual(split.arrangedSubviews[0].frame.width, 260)
        resolver.trackDivider(try splitMouseEvent(.leftMouseDown, in: split))
        resolver.trackDivider(try splitMouseEvent(.leftMouseUp, in: split))
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(preferred, 400, accuracy: 1)
        split.setFrameSize(NSSize(width: 800, height: 400))
        split.adjustSubviews()
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 400, accuracy: 1)
    }

    func testWorkspaceFileTreeKeepsDraggedWidthAfterSwiftUIUpdates() async throws {
        let workspace = try await controller.openWorkspace(root)
        let model = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let hosting = NSHostingView(rootView: OutlineWorkspaceWindowRoot(windowID: model.id, controller: controller)
            .environmentObject(OutlineEditorFontSettings(defaults: defaults)))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 1000, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 30_000_000)
        func findResolver(_ view: NSView) -> OutlineSplitPositionKeeper.Resolver? {
            if let resolver = view as? OutlineSplitPositionKeeper.Resolver { return resolver }
            return view.subviews.lazy.compactMap(findResolver).first
        }
        let resolver = try XCTUnwrap(findResolver(hosting))
        let split = try XCTUnwrap(resolver.split)
        resolver.trackDivider(try splitMouseEvent(.leftMouseDown, in: split))
        split.setPosition(330, ofDividerAt: 0)
        resolver.trackDivider(try splitMouseEvent(.leftMouseUp, in: split))
        model.state.headingNavigatorVisible.toggle()
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(model.state.fileTreeWidth, 330, accuracy: 1)
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 330, accuracy: 1)
    }

    func testOpeningTwiceFocusesExistingTabAndDetachingKeepsUndoAndUnsavedContent() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let main = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: main, preview: true)
        let session = try XCTUnwrap(opened)
        let changed = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Unsaved")])
        session.restoreHistory(changed)
        controller.detach(session.id, from: main)
        let detached = try XCTUnwrap(controller.windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } })
        XCTAssertFalse(detached.state.showsFileTree)
        XCTAssertEqual(detached.workspaceID, workspace.id)
        let again = try await controller.openDocument(url, in: main)
        XCTAssertTrue(again === session)
        XCTAssertEqual(controller.documents.count, 1)
        XCTAssertEqual(detached.state.selectedDocumentID, session.id)
        XCTAssertTrue(session.isDirty)
        XCTAssertTrue(session.undoManager.canUndo)
        session.undoManager.undo()
        XCTAssertEqual(session.document.textDocument.blocks.first?.text, "Alpha")
        session.undoManager.redo()
        XCTAssertEqual(session.document.textDocument, changed)
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        await controller.closeTab(session.id, from: detached)
        XCTAssertNil(controller.documents[session.id])
        XCTAssertFalse(session.undoManager.canUndo)
    }

    func testWorkspaceSearchUsesUnsavedContentAndDoesNotWriteTheDocument() async throws {
        let url = try fixture()
        let original = try Data(contentsOf: url)
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        session.document.textDocument.blocks[1].text = "Unsaved needle"
        let results = try await controller.search("needle", workspace: workspace, downloadMissing: false)
        XCTAssertEqual(results.hits.count, 1)
        XCTAssertEqual(results.hits.first?.documentID, session.id)
        XCTAssertEqual(results.hits.first?.snippet, "Unsaved needle")
        XCTAssertEqual(try Data(contentsOf: url), original)
        await controller.openSearchHit(try XCTUnwrap(results.hits.first), in: window)
        XCTAssertEqual(session.editor.selection.segments.count, 1)
        await controller.removeDocument(session.id, from: window)
    }

    func testRestorationKeepsDetachedWindowAndCaretWithoutRestoringUndo() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let main = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: main)
        let session = try XCTUnwrap(opened)
        let block = session.document.textDocument.blocks[1]
        session.editor.selection = .init(cursor: .init(blockID: block.id, offset: 3), segments: [])
        controller.detach(session.id, from: main)
        await controller.persistNow()
        let second = OutlineWorkspaceController(defaults: defaults, localRoot: localRoot)
        defer {
            for value in second.documents.values { value.close() }
            for task in second.recoveryTasks.values { task.cancel() }
        }
        _ = try await second.openWorkspace(root, restoring: true)
        let restored = try XCTUnwrap(second.documents[session.id])
        let detached = try XCTUnwrap(second.windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } })
        XCTAssertFalse(detached.state.showsFileTree)
        XCTAssertEqual(restored.editor.selection.cursor?.offset, 3)
        XCTAssertEqual(restored.editor.selection.cursor?.blockID, restored.document.textDocument.blocks[1].id)
        XCTAssertFalse(restored.undoManager.canUndo)
    }

    func testStandaloneSearchAndHistoryIdentitySurviveClosingAndReopening() async throws {
        let url = try fixture()
        let opened = try await controller.openDocument(url)
        let session = try XCTUnwrap(opened)
        let workspace = try await controller.openWorkspace(root)
        session.document.textDocument.blocks[1].text = "Standalone unsaved needle"
        let hits = try await controller.search("needle", workspace: workspace, downloadMissing: false)
        XCTAssertEqual(hits.hits.first?.documentID, session.id)
        let saved = await controller.save(session)
        XCTAssertTrue(saved)
        let window = try XCTUnwrap(controller.windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } })
        await controller.closeTab(session.id, from: window)
        let reopened = try await controller.openDocument(url)
        XCTAssertEqual(reopened?.id, session.id)
        let versions = try await controller.localStore.versions(documentID: session.id)
        XCTAssertEqual(versions.count, 1)
    }

    func testDirtyExternalConflictKeepsBothVersionsAndCanCancelThenChooseExternal() async throws {
        let url = try fixture()
        let opened = try await controller.openDocument(url)
        let session = try XCTUnwrap(opened)
        session.document.textDocument.blocks[1].text = "My changes"
        let external = Data("#External\n\tOther changes".utf8)
        try external.write(to: url)
        OutlineWorkspaceDialogs.alertHandler = { _ in NSApplication.ModalResponse(rawValue: 1003) }
        await controller.refreshExternalChanges()
        XCTAssertEqual(session.document.textDocument.blocks[1].text, "My changes")
        XCTAssertEqual(session.externalData, external)
        XCTAssertTrue(session.isDirty)
        let versions = try await controller.localStore.versions(documentID: session.id)
        XCTAssertEqual(versions.count, 2)
        let preserved = try versions.map { try Data(contentsOf: $0.url) }
        XCTAssertTrue(preserved.contains(external))
        XCTAssertTrue(preserved.contains(Data(MarkdownOutlineEncoder.encode(session.document.textDocument).utf8)))
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertSecondButtonReturn }
        await controller.reviewConflicts(session)
        XCTAssertEqual(session.document.textDocument.blocks.first?.text, "External")
        XCTAssertFalse(session.isDirty)
    }

    func testCloseCancellationPreservesEditsAndExplicitDiscardRemovesRecovery() async throws {
        let opened = try await controller.openDocument(try fixture())
        let session = try XCTUnwrap(opened)
        let window = try XCTUnwrap(controller.windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } })
        session.document.textDocument.blocks[1].text = "Unsaved"
        try await controller.localStore.saveRecovery(controller.recoveryRecord(session))
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertThirdButtonReturn }
        await controller.closeTab(session.id, from: window)
        XCTAssertNotNil(controller.documents[session.id])
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertSecondButtonReturn }
        await controller.closeTab(session.id, from: window)
        XCTAssertNil(controller.documents[session.id])
        let records = try await controller.localStore.recoveryRecords()
        XCTAssertTrue(records.isEmpty)
    }

    func testTerminationRechecksEarlierDocumentWhenAnotherWindowChangesIt() async throws {
        let firstOpened = try await controller.openDocument(try fixture("First"))
        let first = try XCTUnwrap(firstOpened)
        let secondOpened = try await controller.openDocument(try fixture("Second"))
        let second = try XCTUnwrap(secondOpened)
        first.document.textDocument.blocks[1].text = "Dirty first"
        second.document.textDocument.blocks[1].text = "Dirty second"
        var prompts = 0
        OutlineWorkspaceDialogs.alertHandler = { _ in
            prompts += 1
            if prompts == 2 {
                first.document.textDocument.blocks[1].text += " changed again"
                second.document.textDocument.blocks[1].text += " changed again"
            }
            return .alertSecondButtonReturn
        }
        let approved = await controller.requestTermination()
        XCTAssertTrue(approved)
        XCTAssertTrue(controller.isTerminating)
        XCTAssertGreaterThanOrEqual(prompts, 3)
    }

    func testUntitledRecoveryReturnsToItsWorkspaceWindow() async throws {
        let workspace = try await controller.openWorkspace(root)
        let main = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let id = UUID()
        controller.recoveryWindows[id] = main.id
        let content = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Recovered")])
        await controller.recover(.init(id: id, path: nil, workspacePath: root.path, document: content))
        XCTAssertTrue(main.state.tabs.contains { $0.documentID == id })
        XCTAssertTrue(try XCTUnwrap(controller.documents[id]).isDirty)
    }

    private func dropWorkspace(_ paths: [String]) async throws -> OutlineWorkspaceSession {
        let directory = root.appendingPathComponent("DropWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for path in paths {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
        return try await controller.openWorkspace(directory)
    }

    private func dropOrder(_ workspace: OutlineWorkspaceSession, parent: String = "") -> [String] {
        workspace.tree.sorted(mode: workspace.state.sortMode, manualOrder: workspace.metadata.manualOrder).entry(at: parent)?.children?.map(\.relativePath) ?? []
    }

    func testDropZonesSeparateFolderCenterFromSiblingInsertionAndRespectSortMode() {
        let folder = OutlineWorkspaceEntry(relativePath: "Parent/Folder", name: "Folder", isDirectory: true, isDownloaded: true, children: [])
        let file = OutlineWorkspaceEntry(relativePath: "Parent/File.txt", name: "File.txt", isDirectory: false, isDownloaded: true, children: nil)
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: folder, y: 2, height: 28, mode: .manual), .before(folder.relativePath))
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: folder, y: 14, height: 28, mode: .manual), .into(folder.relativePath))
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: folder, y: 26, height: 28, mode: .manual), .after(folder.relativePath))
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: file, y: 4, height: 28, mode: .manual), .before(file.relativePath))
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: file, y: 24, height: 28, mode: .manual), .after(file.relativePath))
        for mode in [OutlineWorkspaceSortMode.name, .foldersFirst] {
            XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: folder, y: 2, height: 28, mode: mode), .into(folder.relativePath))
            XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: file, y: 24, height: 28, mode: mode), .into("Parent"))
        }
        XCTAssertEqual(OutlineWorkspaceDropDestination.resolve(entry: nil, y: 10, height: 60, mode: .manual), .atEnd(""))
    }

    func testDropValidationRejectsSelfDescendantsMetadataAndDisabledReordering() async throws {
        let workspace = try await dropWorkspace(["Folder/Sub/A.txt", "B.txt"])
        workspace.state.sortMode = .manual
        let folder = workspace.root.appendingPathComponent("Folder")
        let b = workspace.root.appendingPathComponent("B.txt")
        for destination: OutlineWorkspaceDropDestination in [.into("Folder"), .into("Folder/Sub"), .before("Folder/Sub/A.txt"), .before("Folder")] {
            XCTAssertFalse(destination.accepts([folder], root: workspace.root, tree: workspace.tree, mode: .manual))
        }
        XCTAssertFalse(OutlineWorkspaceDropDestination.into("").accepts([b], root: workspace.root, tree: workspace.tree, mode: .manual))
        XCTAssertFalse(OutlineWorkspaceDropDestination.into("").accepts([workspace.root], root: workspace.root, tree: workspace.tree, mode: .manual))
        XCTAssertFalse(OutlineWorkspaceDropDestination.into("").accepts([workspace.root.appendingPathComponent(".robocoutline/workspace.json")], root: workspace.root, tree: workspace.tree, mode: .manual))
        XCTAssertFalse(OutlineWorkspaceDropDestination.before("B.txt").accepts([folder], root: workspace.root, tree: workspace.tree, mode: .name))
        await controller.dropFiles([folder], destination: .into("Folder/Sub"), workspace: workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Sub/A.txt").path))
        XCTAssertFalse(workspace.history.canUndo)
    }

    func testDropAfterAndRootTailReorderWithoutMovingFilesAndSupportUndoRedo() async throws {
        let workspace = try await dropWorkspace(["A.txt", "B.txt", "C.txt"])
        workspace.state.sortMode = .manual
        let a = workspace.root.appendingPathComponent("A.txt")
        await controller.dropFiles([a], destination: .after("B.txt"), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace), ["B.txt", "A.txt", "C.txt"])
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(dropOrder(workspace), ["A.txt", "B.txt", "C.txt"])
        await controller.undoFiles(workspace, redo: true)
        XCTAssertEqual(dropOrder(workspace), ["B.txt", "A.txt", "C.txt"])
        await controller.dropFiles([workspace.root.appendingPathComponent("B.txt")], destination: .atEnd(""), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace), ["A.txt", "C.txt", "B.txt"])
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(dropOrder(workspace), ["B.txt", "A.txt", "C.txt"])
        XCTAssertEqual(try Data(contentsOf: a), Data("A.txt".utf8))
    }

    func testCrossFolderInsertionAndOrderAreOneUndoRedoOperation() async throws {
        let workspace = try await dropWorkspace(["Source/A.txt", "Source/D.txt", "Folder/B.txt", "Folder/C.txt"])
        workspace.state.sortMode = .manual
        let original = ["Source": ["Source/D.txt", "Source/A.txt"], "Folder": ["Folder/C.txt", "Folder/B.txt"]]
        workspace.metadata = try await controller.repository.setOrders(original, parents: ["Source", "Folder"], root: workspace.root)
        let source = workspace.root.appendingPathComponent("Source/A.txt")
        let moved = workspace.root.appendingPathComponent("Folder/A.txt")
        for (destination, expected): (OutlineWorkspaceDropDestination, [String]) in [
            (.before("Folder/B.txt"), ["Folder/C.txt", "Folder/A.txt", "Folder/B.txt"]),
            (.after("Folder/C.txt"), ["Folder/C.txt", "Folder/A.txt", "Folder/B.txt"]),
            (.into("Folder"), ["Folder/C.txt", "Folder/B.txt", "Folder/A.txt"])
        ] {
            await controller.dropFiles([source], destination: destination, workspace: workspace)
            XCTAssertEqual(dropOrder(workspace, parent: "Folder"), expected)
            XCTAssertEqual(dropOrder(workspace, parent: "Source"), ["Source/D.txt"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertEqual(try Data(contentsOf: moved), Data("Source/A.txt".utf8))
            await controller.undoFiles(workspace, redo: false)
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
            XCTAssertEqual(workspace.metadata.manualOrder, original)
            await controller.undoFiles(workspace, redo: true)
            XCTAssertEqual(dropOrder(workspace, parent: "Folder"), expected)
            await controller.undoFiles(workspace, redo: false)
            XCTAssertEqual(workspace.metadata.manualOrder, original)
        }
    }

    func testNameSortedDropMovesIntoParentWithoutChangingManualOrder() async throws {
        let workspace = try await dropWorkspace(["Source/A.txt", "Folder/B.txt", "Folder/C.txt"])
        let original = ["Folder": ["Folder/C.txt", "Folder/B.txt"]]
        workspace.metadata = try await controller.repository.setOrders(original, parents: ["Folder"], root: workspace.root)
        workspace.state.sortMode = .name
        let file = try XCTUnwrap(workspace.tree.entry(at: "Folder/B.txt"))
        let destination = OutlineWorkspaceDropDestination.resolve(entry: file, y: 2, height: 28, mode: .name)
        await controller.dropFiles([workspace.root.appendingPathComponent("Source/A.txt")], destination: destination, workspace: workspace)
        XCTAssertEqual(dropOrder(workspace, parent: "Folder"), ["Folder/A.txt", "Folder/B.txt", "Folder/C.txt"])
        XCTAssertEqual(workspace.metadata.manualOrder, original)
    }

    func testCrossFolderDropUndoRestoresUnsetOrdersAndNestedFolderMetadata() async throws {
        let workspace = try await dropWorkspace(["Source/Nested/A.txt", "Source/Nested/B.txt", "Target/C.txt"])
        workspace.state.sortMode = .manual
        let original = ["Source/Nested": ["Source/Nested/B.txt", "Source/Nested/A.txt"]]
        workspace.metadata = try await controller.repository.setOrders(original, parents: ["Source/Nested"], root: workspace.root)
        let source = workspace.root.appendingPathComponent("Source/Nested")
        await controller.dropFiles([source], destination: .after("Target/C.txt"), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace, parent: "Target"), ["Target/C.txt", "Target/Nested"])
        XCTAssertEqual(workspace.metadata.manualOrder["Target/Nested"], ["Target/Nested/B.txt", "Target/Nested/A.txt"])
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(workspace.metadata.manualOrder, original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("A.txt").path))
    }

    func testDropCollisionKeepsInsertionAtTheAnchorAndReplacementUndoRestoresOrder() async throws {
        let workspace = try await dropWorkspace(["Source/B.txt", "Target/A.txt", "Target/B.txt", "Target/C.txt"])
        workspace.state.sortMode = .manual
        let source = workspace.root.appendingPathComponent("Source/B.txt")
        // Keep Both inserts the renamed copy before the original anchor.
        await controller.dropFiles([source], destination: .before("Target/B.txt"), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace, parent: "Target"), ["Target/A.txt", "Target/B 2.txt", "Target/B.txt", "Target/C.txt"])
        await controller.undoFiles(workspace, redo: false)
        XCTAssertTrue(workspace.metadata.manualOrder.isEmpty)
        // Replace removes the anchor itself, but its original slot must remain the insertion point.
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertFirstButtonReturn }
        await controller.dropFiles([source], destination: .before("Target/B.txt"), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace, parent: "Target"), ["Target/A.txt", "Target/B.txt", "Target/C.txt"])
        let target = workspace.root.appendingPathComponent("Target/B.txt")
        XCTAssertEqual(try Data(contentsOf: target), Data("Source/B.txt".utf8))
        await controller.undoFiles(workspace, redo: false)
        XCTAssertEqual(try Data(contentsOf: target), Data("Target/B.txt".utf8))
        XCTAssertTrue(workspace.metadata.manualOrder.isEmpty)
        await controller.undoFiles(workspace, redo: true)
        XCTAssertEqual(try Data(contentsOf: target), Data("Source/B.txt".utf8))
        XCTAssertEqual(dropOrder(workspace, parent: "Target"), ["Target/A.txt", "Target/B.txt", "Target/C.txt"])
    }

    func testDropFeedbackClearsOnExitAndIgnoresAnOlderRowsExit() async throws {
        let workspace = try await dropWorkspace(["A.txt", "B.txt", "C.txt"])
        workspace.state.sortMode = .manual
        let feedback = OutlineWorkspaceDropFeedback()
        let providers = [NSItemProvider(object: workspace.root.appendingPathComponent("A.txt") as NSURL)]
        feedback.update(.before("B.txt"), owner: "B.txt", providers: providers, workspace: workspace)
        try await waitForCloud { feedback.destination != nil }
        XCTAssertEqual(feedback.destination, .before("B.txt"))
        feedback.update(.after("C.txt"), owner: "C.txt", providers: providers, workspace: workspace)
        feedback.exit(owner: "B.txt")
        XCTAssertEqual(feedback.destination, .after("C.txt"))
        feedback.exit(owner: "C.txt")
        try await waitForCloud { feedback.destination == nil }
        feedback.update(.before("A.txt"), owner: "A.txt", providers: providers, workspace: workspace)
        XCTAssertNil(feedback.destination)
        feedback.update(.before("B.txt"), owner: "B.txt", providers: providers, workspace: workspace)
        feedback.clear()
        XCTAssertNil(feedback.destination)
    }

    func testDropFeedbackKeepsHighlightWhenProvidersAreRewrappedDuringOneDrag() async throws {
        let workspace = try await dropWorkspace(["A.txt", "B.txt", "Folder/C.txt"])
        workspace.state.sortMode = .manual
        let feedback = OutlineWorkspaceDropFeedback()
        let source = workspace.root.appendingPathComponent("A.txt")
        feedback.update(.into("Folder"), owner: "Folder", providers: [NSItemProvider(object: source as NSURL)], workspace: workspace, dragChangeCount: 1)
        try await waitForCloud { feedback.destination == .into("Folder") }
        var emissions: [OutlineWorkspaceDropDestination?] = []
        let observation = feedback.$destination.dropFirst().sink { emissions.append($0) }
        defer { observation.cancel() }
        for _ in 0..<20 {
            feedback.update(.into("Folder"), owner: "Folder", providers: [NSItemProvider(object: source as NSURL)], workspace: workspace, dragChangeCount: 1)
        }
        XCTAssertTrue(emissions.isEmpty, "Stationary folder feedback must not clear or republish when item providers are recreated")
        feedback.update(.before("B.txt"), owner: "B.txt", providers: [NSItemProvider(object: source as NSURL)], workspace: workspace, dragChangeCount: 1)
        XCTAssertEqual(emissions, [.before("B.txt")])
        emissions.removeAll()
        for _ in 0..<20 {
            feedback.update(.before("B.txt"), owner: "B.txt", providers: [NSItemProvider(object: source as NSURL)], workspace: workspace, dragChangeCount: 1)
        }
        XCTAssertTrue(emissions.isEmpty, "Stationary insertion feedback must not blink either")
        feedback.clear()
    }

    func testDropFeedbackCoalescesExitAndReentryWithoutPublishingAnEmptyDestination() async throws {
        let workspace = try await dropWorkspace(["A.txt", "B.txt", "C.txt"])
        workspace.state.sortMode = .manual
        let feedback = OutlineWorkspaceDropFeedback()
        let providers = [NSItemProvider(object: workspace.root.appendingPathComponent("A.txt") as NSURL)]
        feedback.update(.before("B.txt"), owner: "B.txt", providers: providers, workspace: workspace, dragChangeCount: 1)
        try await waitForCloud { feedback.destination != nil }
        var emissions: [OutlineWorkspaceDropDestination?] = []
        let observation = feedback.$destination.dropFirst().sink { emissions.append($0) }
        defer { observation.cancel() }
        feedback.exit(owner: "B.txt")
        feedback.update(.before("B.txt"), owner: "B.txt", providers: providers, workspace: workspace, dragChangeCount: 1)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(emissions.isEmpty)
        feedback.exit(owner: "B.txt")
        feedback.update(.after("C.txt"), owner: "C.txt", providers: providers, workspace: workspace, dragChangeCount: 1)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(emissions, [.after("C.txt")])
        feedback.exit(owner: "C.txt")
        try await waitForCloud { feedback.destination == nil }
    }

    func testDropFeedbackLoadsNewSourceForTheNextDragWithoutAnEarlierDrop() async throws {
        let workspace = try await dropWorkspace(["A.txt", "B.txt"])
        workspace.state.sortMode = .manual
        let feedback = OutlineWorkspaceDropFeedback()
        feedback.update(.before("B.txt"), owner: "B.txt", providers: [NSItemProvider(object: workspace.root.appendingPathComponent("A.txt") as NSURL)], workspace: workspace, dragChangeCount: 1)
        try await waitForCloud { feedback.destination == .before("B.txt") }
        feedback.exit(owner: "B.txt")
        try await waitForCloud { feedback.destination == nil }
        // Reenter with a different source after cancelling the previous drag outside the sidebar.
        feedback.update(.before("A.txt"), owner: "A.txt", providers: [NSItemProvider(object: workspace.root.appendingPathComponent("B.txt") as NSURL)], workspace: workspace, dragChangeCount: 2)
        try await waitForCloud { feedback.destination == .before("A.txt") }
        feedback.clear()
    }

    func testExternalFilesKeepTheirDragOrderWhenInsertedAfterAnAnchor() async throws {
        let workspace = try await dropWorkspace(["A.txt", "Z.txt"])
        workspace.state.sortMode = .manual
        let first = root.appendingPathComponent("First.txt")
        let second = root.appendingPathComponent("Second.txt")
        try Data("first".utf8).write(to: first); try Data("second".utf8).write(to: second)
        await controller.dropFiles([first, second], destination: .after("A.txt"), workspace: workspace)
        XCTAssertEqual(dropOrder(workspace), ["A.txt", "First.txt", "Second.txt", "Z.txt"])
        XCTAssertEqual(try Data(contentsOf: first), Data("first".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("second".utf8))
    }

    func testCopyKeepsOriginalAndReplacementMoveCanUndoBothFiles() async throws {
        let source = try fixture("Alpha")
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        let displaced = Data("#Displaced".utf8)
        try displaced.write(to: destination)
        let workspace = try await controller.openWorkspace(root)
        let target = OutlineWorkspaceEntry(relativePath: "Folder", name: "Folder", isDirectory: true, isDownloaded: true, children: [])
        OutlineWorkspaceDialogs.alertHandler = { _ in .alertFirstButtonReturn }
        await controller.dropFiles([source], destination: .into(target.relativePath), workspace: workspace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data("#Alpha\n\tSaved body".utf8))
        await controller.undoFiles(workspace, redo: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), displaced)
        await controller.undoFiles(workspace, redo: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        await controller.undoFiles(workspace, redo: false)
        let changedReplacement = Data("#Externally modified replacement".utf8)
        try changedReplacement.write(to: destination)
        do { try await workspace.history.redo(); XCTFail("Redo must not discard an externally modified replacement") }
        catch OutlineDocumentWriteError.conflict { }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), changedReplacement)
        let externalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("CopyFixture-\(UUID())")
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }
        let external = externalRoot.appendingPathComponent("Copied.txt")
        try Data("keep original".utf8).write(to: external)
        await controller.dropFiles([external], destination: .into(""), workspace: workspace)
        XCTAssertEqual(try Data(contentsOf: external), Data("keep original".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Copied.txt")), Data("keep original".utf8))
    }

    func testFilePresenterFollowsCoordinatedRenameWithoutLosingUndoOrCreatingAnotherTab() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        session.restoreHistory(.init(blocks: [.init(kind: .body, level: 0, text: "Unsaved")]))
        let moved = root.appendingPathComponent("Renamed.robocoutline")
        try await controller.repository.relocate(url, to: moved, copy: false)
        for _ in 0..<200 where session.url != moved { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(session.url, moved)
        XCTAssertTrue(session.isDirty)
        XCTAssertTrue(session.undoManager.canUndo)
        let again = try await controller.openDocument(moved, in: window)
        XCTAssertTrue(again === session)
        XCTAssertEqual(window.state.tabs.count, 1)
    }

    func testInternalRenameAndPresenterNotificationDoNotEraseTheDocumentIdentity() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        try await controller.moveItem(url.lastPathComponent, to: "InternalRename.robocoutline", workspace: workspace)
        let moved = root.appendingPathComponent("InternalRename.robocoutline")
        try await Task.sleep(nanoseconds: 50_000_000)
        // Duplicate move notifications are idempotent even after a path is rewritten.
        _ = try await controller.repository.updatePaths(from: url.lastPathComponent, to: moved.lastPathComponent, root: root)
        let id = try await controller.repository.documentID(moved, root: root)
        XCTAssertEqual(id, session.id)
        XCTAssertEqual(session.url, moved)
    }

    func testCopiedWorkspaceHasIndependentWindowsAndDocumentSessions() async throws {
        let url = try fixture()
        let original = try await controller.openWorkspace(root)
        let firstWindow = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == original.id })
        let opened = try await controller.openDocument(url, in: firstWindow)
        let first = try XCTUnwrap(opened)
        let copiedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("CopiedWorkspace-\(UUID())")
        defer { try? FileManager.default.removeItem(at: copiedRoot) }
        try FileManager.default.copyItem(at: root, to: copiedRoot)
        let copy = try await controller.openWorkspace(copiedRoot)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(controller.workspaces.count, 2)
        let secondWindow = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == copy.id })
        let copyOpened = try await controller.openDocument(copiedRoot.appendingPathComponent(url.lastPathComponent), in: secondWindow)
        XCTAssertNotEqual(copyOpened?.id, first.id)
        XCTAssertEqual(controller.documents.count, 2)
    }

    func testExternalReloadOnlyWhenCleanAndExternalDeletionKeepsTabAndText() async throws {
        let url = try fixture()
        let workspace = try await controller.openWorkspace(root)
        let window = try XCTUnwrap(controller.windows.values.first { $0.workspaceID == workspace.id })
        let opened = try await controller.openDocument(url, in: window)
        let session = try XCTUnwrap(opened)
        try Data("#External\n\tChanged".utf8).write(to: url)
        await controller.refreshExternalChanges()
        XCTAssertEqual(session.document.textDocument.blocks.first?.text, "External")
        XCTAssertFalse(session.isDirty)
        try FileManager.default.removeItem(at: url)
        await controller.refreshExternalChanges()
        XCTAssertTrue(session.isDeleted)
        XCTAssertEqual(session.document.textDocument.blocks.first?.text, "External")
        XCTAssertTrue(window.state.tabs.contains { $0.documentID == session.id })
        await controller.removeDocument(session.id, from: window)
    }
}

/// Cloud availability can change independently of app requests, just as with a
/// transfer completed by Finder. The lock also protects calls from the I/O actor.
private final class OutlineCloudProviderStub: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [URL: OutlineCloudFileState] = [:]
    private var requests: [URL: Int] = [:]

    func state(_ url: URL) -> OutlineCloudFileState {
        lock.lock(); defer { lock.unlock() }
        return states[url.standardizedFileURL] ?? .available
    }
    func set(_ state: OutlineCloudFileState, at url: URL) {
        lock.lock(); defer { lock.unlock() }
        states[url.standardizedFileURL] = state
    }
    func start(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        requests[url.standardizedFileURL, default: 0] += 1
    }
    func starts(_ url: URL) -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests[url.standardizedFileURL] ?? 0
    }
}
