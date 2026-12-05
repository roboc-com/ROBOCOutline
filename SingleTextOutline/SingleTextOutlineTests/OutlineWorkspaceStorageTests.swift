import XCTest
@testable import SingleTextOutline

final class OutlineWorkspaceStorageTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OutlineWorkspaceTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testMachineStateIsSeparateWhileManualOrderAndIdentityAreShared() throws {
        let first = OutlineWorkspaceStorage(root: root, machineID: "mac-a")
        let second = OutlineWorkspaceStorage(root: root, machineID: "mac-b")
        let id = try first.loadMetadata().id
        _ = try first.updateMetadata { $0.manualOrder[""] = ["b", "a"] }
        let documentID = UUID()
        _ = try second.updateMetadata { $0.documentIDs["a"] = documentID }
        var state = OutlineWorkspaceMachineState()
        state.expandedFolders = ["folder"]
        state.sortMode = .manual
        try first.saveMachineState(state)
        XCTAssertEqual(try first.loadMachineState(), state)
        XCTAssertEqual(try second.loadMachineState(), OutlineWorkspaceMachineState())
        let common = try first.loadMetadata()
        XCTAssertEqual(common.id, id)
        XCTAssertEqual(common.documentIDs["a"], documentID)
        XCTAssertEqual(common.manualOrder[""], ["b", "a"])
    }

    func testCorruptMetadataIsPreservedAndOnlyThatFileIsReinitialized() throws {
        let storage = OutlineWorkspaceStorage(root: root, machineID: "mac-a")
        _ = try storage.loadMetadata()
        var state = OutlineWorkspaceMachineState()
        state.expandedFolders = ["folder"]
        try storage.saveMachineState(state)
        let document = root.appendingPathComponent("notes.robocoutline")
        let text = Data("#Unchanged".utf8)
        try text.write(to: document)
        try Data("{bad json".utf8).write(to: storage.commonURL)
        _ = try storage.loadMetadata()
        XCTAssertEqual(storage.recoveredFiles.count, 1)
        XCTAssertEqual(try Data(contentsOf: storage.recoveredFiles[0]), Data("{bad json".utf8))
        XCTAssertEqual(try storage.loadMachineState(), state)
        XCTAssertEqual(try Data(contentsOf: document), text)
        XCTAssertNoThrow(try JSONDecoder().decode(OutlineWorkspaceMetadata.self, from: Data(contentsOf: storage.commonURL)))
    }

    func testFutureSchemaIsNeverQuarantinedOrOverwritten() throws {
        let storage = OutlineWorkspaceStorage(root: root, machineID: "mac-a")
        _ = try storage.loadMetadata()
        let future = Data("{\"version\":999,\"newField\":true}".utf8)
        try future.write(to: storage.commonURL)
        XCTAssertThrowsError(try storage.loadMetadata())
        XCTAssertThrowsError(try storage.updateMetadata { $0.manualOrder[""] = [] })
        XCTAssertTrue(storage.recoveredFiles.isEmpty)
        XCTAssertEqual(try Data(contentsOf: storage.commonURL), future)
    }

    func testTreeIncludesOtherFilesAndExcludesManagementData() throws {
        let storage = OutlineWorkspaceStorage(root: root, machineID: "mac-a")
        _ = try storage.loadMetadata()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("folder"), withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("image.png"))
        try Data().write(to: root.appendingPathComponent("notes.robocoutline"))
        let tree = try storage.tree()
        XCTAssertEqual(Set(tree.children!.map(\.name)), ["folder", "image.png", "notes.robocoutline"])
    }

    func testOlderWindowStateUsesDefaultPaneWidths() throws {
        let id = UUID()
        let data = Data("{\"id\":\"\(id)\",\"showsFileTree\":true,\"tabs\":[]}".utf8)
        let state = try JSONDecoder().decode(OutlineWorkspaceWindowState.self, from: data)
        XCTAssertEqual(state.id, id)
        XCTAssertEqual(state.fileTreeWidth, 240)
        XCTAssertEqual(state.headingNavigatorWidth, 220)
        XCTAssertEqual(try JSONDecoder().decode(OutlineWorkspaceWindowState.self, from: JSONEncoder().encode(state)), state)
    }

    func testTabNavigatorWidthsRoundTripAndOlderTabsRemainReadable() throws {
        let id = UUID()
        let older = Data("{\"documentID\":\"\(id)\",\"cursorOffset\":0,\"cursorLine\":0,\"isPreview\":false}".utf8)
        let tab = try JSONDecoder().decode(OutlineWorkspaceTabState.self, from: older)
        XCTAssertNil(tab.headingNavigatorWidth)
        let state = OutlineWorkspaceWindowState(tabs: [
            .init(documentID: id, headingNavigatorWidth: 176),
            .init(documentID: UUID(), headingNavigatorWidth: 318)
        ])
        let restored = try JSONDecoder().decode(OutlineWorkspaceWindowState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
    }

    func testSortModesIgnoreManualRanksUnlessManualIsSelected() {
        let tree = OutlineWorkspaceEntry(relativePath: "", name: "root", isDirectory: true, isDownloaded: true, children: [
            .init(relativePath: "z", name: "z", isDirectory: true, isDownloaded: true, children: []),
            .init(relativePath: "a", name: "a", isDirectory: false, isDownloaded: true, children: nil),
            .init(relativePath: "b", name: "b", isDirectory: false, isDownloaded: true, children: nil)
        ])
        let order = ["": ["b", "a", "z"]]
        XCTAssertEqual(tree.sorted(mode: .foldersFirst, manualOrder: order).children?.map(\.name), ["z", "a", "b"])
        XCTAssertEqual(tree.sorted(mode: .name, manualOrder: order).children?.map(\.name), ["a", "b", "z"])
        XCTAssertEqual(tree.sorted(mode: .manual, manualOrder: order).children?.map(\.name), ["b", "a", "z"])
    }

    func testPathsCannotEscapeTheWorkspaceOrAddressManagementFiles() throws {
        let storage = OutlineWorkspaceStorage(root: root, machineID: "mac-a")
        XCTAssertThrowsError(try storage.url(for: "../outside"))
        XCTAssertThrowsError(try storage.url(for: "/tmp/outside"))
        XCTAssertThrowsError(try storage.url(for: ".robocoutline/workspace.json"))
        let outside = root.deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertThrowsError(try storage.url(for: "link/outside"))
        XCTAssertThrowsError(try storage.createFolder(named: "../bad", in: ""))
    }
}
