import XCTest
@testable import SingleTextOutline

final class OutlineDocumentSessionTests: XCTestCase {
    func testDestinationLookupDistinguishesMissingItemsFromPermissionFailures() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineLookup-\(UUID())")
        let denied = root.appendingPathComponent("Denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
            try? FileManager.default.removeItem(at: root)
        }
        let repository = OutlineWorkspaceRepository(machineID: "test")
        let missing = try await repository.containsItem(at: root.appendingPathComponent("Missing.robocoutline"))
        XCTAssertFalse(missing)
        let directory = try await repository.containsItem(at: denied)
        XCTAssertTrue(directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        do {
            _ = try await repository.containsItem(at: denied.appendingPathComponent("Document.robocoutline"))
            XCTFail("Permission errors must not be treated as missing files")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoPermission)
        }
    }

    func testRelatedPresenterIsReleasedAfterLookupAndSuccessfulOrFailedWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineRelatedItem-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Document.md")
        let destination = source.deletingPathExtension().appendingPathExtension("robocoutline")
        let data = Data("Original".utf8)
        try data.write(to: source)
        let repository = OutlineWorkspaceRepository(machineID: "test")
        func assertNoRelatedPresenter(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(NSFileCoordinator.filePresenters.contains { $0.primaryPresentedItemURL == source }, file: file, line: line)
        }
        let exists = try await repository.containsItem(at: destination, relatedTo: source)
        XCTAssertFalse(exists)
        assertNoRelatedPresenter()
        let bookmark = try await repository.write(data, to: destination, expected: nil, requiresNewFile: true, relatedTo: source)
        XCTAssertNotNil(bookmark)
        assertNoRelatedPresenter()
        do {
            try await repository.write(Data("New".utf8), to: destination, expected: nil, requiresNewFile: true, relatedTo: source)
            XCTFail("The existing destination must be preserved")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteFileExists)
        }
        assertNoRelatedPresenter()
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testExclusiveDocumentCreationNeverOverwritesExistingItems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineExclusiveSave-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OutlineWorkspaceRepository(machineID: "test")
        let data = Data("original".utf8)
        let file = root.appendingPathComponent("Document.robocoutline")
        try await repository.write(data, to: file, expected: nil, requiresNewFile: true)
        let directory = root.appendingPathComponent("Directory.robocoutline")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let symlink = root.appendingPathComponent("Link.robocoutline")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: root.appendingPathComponent("Missing").path)
        for occupied in [file, directory, symlink] {
            do {
                try await repository.write(Data("new".utf8), to: occupied, expected: nil, requiresNewFile: true)
                XCTFail("Exclusive creation must reject every existing item")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileWriteFileExists)
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testImportOriginalsRemainSeparateFromPrunedOutlineHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineImportBackups-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutlineLocalDocumentStore(root: root)
        let id = UUID()
        let data = Data("#Original\r\n\tTAB\r\n".utf8)
        let source = OutlineImportedSource(url: root.appendingPathComponent("Original.md"), data: data)
        let destination = root.appendingPathComponent("Converted.robocoutline")
        let backup = try await store.backupImport(source, destination: destination, documentID: id)
        let another = try await store.backupImport(source, destination: destination, documentID: id)
        XCTAssertNotEqual(backup, another)
        for index in 0..<103 { try await store.recordVersion(Data("version \(index)".utf8), documentID: id) }
        XCTAssertEqual(try Data(contentsOf: backup), data)
        XCTAssertEqual(try Data(contentsOf: another), data)
        let versions = try await store.versions(documentID: id)
        XCTAssertEqual(versions.count, 100)
    }

    func testImportRemovalRechecksSourceDestinationAndBackupBeforeTrashing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineImportValidation-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Data("original".utf8)
        let saved = Data("saved outline".utf8)
        let source = OutlineImportedSource(url: root.appendingPathComponent("Original.md"), data: original)
        let destination = root.appendingPathComponent("Saved.robocoutline")
        let backup = root.appendingPathComponent("Backup.md")
        let repository = OutlineWorkspaceRepository(machineID: "test")
        for changed in [source.url, destination, backup] {
            try original.write(to: source.url)
            try saved.write(to: destination)
            try original.write(to: backup)
            let changedData = Data("externally changed".utf8)
            try changedData.write(to: changed)
            do {
                _ = try await repository.trashImportedSource(source, savedTo: destination, savedData: saved, backup: backup)
                XCTFail("A changed source, saved document or backup must prevent removal")
            } catch {
                XCTAssertTrue(error is OutlineDocumentImportError)
            }
            XCTAssertEqual(try Data(contentsOf: source.url), changed == source.url ? changedData : original)
        }
    }

    @MainActor
    func testHistoryRestorationRemainsUnsavedAndIsUndoable() {
        let original = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Current")])
        let previous = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Previous")])
        let session = OutlineDocumentSession(document: original, url: URL(fileURLWithPath: "/tmp/current.robocoutline"))
        XCTAssertFalse(session.isDirty)
        session.restoreHistory(previous)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.document.textDocument, previous)
        session.undoManager.undo()
        XCTAssertEqual(session.document.textDocument, original)
        XCTAssertFalse(session.isDirty)
        session.undoManager.redo()
        XCTAssertEqual(session.document.textDocument, previous)
        session.close()
        XCTAssertFalse(session.undoManager.canUndo)
    }

    @MainActor
    func testExternalReloadKeepsEarlierUndoAndCanRestoreUnsavedLocalContent() {
        let original = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Saved")])
        let session = OutlineDocumentSession(document: original, url: URL(fileURLWithPath: "/tmp/reload.robocoutline"))
        let edited = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "Earlier edit")])
        session.restoreHistory(edited)
        session.didSave(edited, data: Data("Earlier edit".utf8), to: session.url!)
        let external = OutlineTextDocument(blocks: [.init(kind: .body, level: 0, text: "External")])
        session.reload(external, data: Data("External".utf8))
        XCTAssertFalse(session.isDirty)
        session.undoManager.undo()
        XCTAssertTrue(session.isDirty)
        XCTAssertTrue(session.undoManager.canRedo)
        session.undoManager.redo()
        XCTAssertEqual(session.document.textDocument, external)
        session.close()
    }

    func testVersionsKeepOnlyLatest100AndRecoveryCanBeDiscarded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineLocalStore-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutlineLocalDocumentStore(root: root)
        let id = UUID()
        for index in 0..<103 {
            try await store.recordVersion(Data("version \(index)".utf8), documentID: id)
        }
        let versions = try await store.versions(documentID: id)
        XCTAssertEqual(versions.count, 100)
        XCTAssertEqual(try Data(contentsOf: versions[0].url), Data("version 102".utf8))
        XCTAssertEqual(try Data(contentsOf: versions[99].url), Data("version 3".utf8))
        try await store.saveRecovery(.init(id: id, path: nil, workspacePath: nil, document: .empty))
        let records = try await store.recoveryRecords()
        XCTAssertEqual(records.map(\.id), [id])
        try await store.removeRecovery(id)
        let discarded = try await store.recoveryRecords()
        XCTAssertTrue(discarded.isEmpty)
    }

    func testSaveDetectsExternalChangesInsteadOfOverwritingThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineSaveConflict-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("document.robocoutline")
        let repository = OutlineWorkspaceRepository(machineID: "test")
        let original = Data("original".utf8)
        try await repository.write(original, to: url, expected: nil)
        let external = Data("external".utf8)
        try external.write(to: url)
        do {
            try await repository.write(Data("local edit".utf8), to: url, expected: original)
            XCTFail("An external modification must be preserved")
        } catch OutlineDocumentWriteError.conflict(let data) {
            XCTAssertEqual(data, external)
        }
        XCTAssertEqual(try Data(contentsOf: url), external)
    }
}
