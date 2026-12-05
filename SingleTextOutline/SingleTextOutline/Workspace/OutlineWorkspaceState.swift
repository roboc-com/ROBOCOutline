import Foundation

enum OutlineWorkspaceSortMode: Int, Codable, CaseIterable, Identifiable {
    case foldersFirst, name, manual
    var id: Int { rawValue }
}

struct OutlineWorkspaceMetadata: Codable, Equatable {
    var version = 1
    var id = UUID()
    var manualOrder: [String: [String]] = [:]
    var documentIDs: [String: UUID] = [:]
}

struct OutlineWorkspaceTabState: Codable, Equatable {
    var documentID: UUID
    var relativePath: String?
    var bookmark: Data?
    var cursorBlockID: String?
    var cursorOffset = 0
    var cursorLine = 0
    var scopeBlockID: String?
    var scopeLine: Int?
    var headingNavigatorWidth: Double?
    var isPreview = false
}

struct OutlineWorkspaceWindowState: Codable, Equatable, Identifiable {
    var id = UUID()
    var showsFileTree = true
    var tabs: [OutlineWorkspaceTabState] = []
    var selectedDocumentID: UUID?
    var frame: String?
    var fileTreeVisible = true
    var headingNavigatorVisible = true
    var fileTreeWidth: Double = 240
    var headingNavigatorWidth: Double = 220
}

struct OutlineWorkspaceMachineState: Codable, Equatable {
    var version = 1
    var expandedFolders: Set<String> = []
    var sortMode = OutlineWorkspaceSortMode.foldersFirst
    var windows: [OutlineWorkspaceWindowState] = []

    /// Project a selection onto the visible tree without expanding its ancestors.
    func visibleSelectionPath(for selectedPath: String?) -> String? {
        guard let selectedPath, !selectedPath.isEmpty else { return nil }
        var ancestor = ""
        for component in selectedPath.split(separator: "/").dropLast() {
            ancestor = ancestor.isEmpty ? String(component) : ancestor + "/" + component
            if !expandedFolders.contains(ancestor) { return ancestor }
        }
        return selectedPath
    }
}

enum OutlineDocumentDisplayName {
    static func name(for fileName: String) -> String {
        let path = fileName as NSString
        guard path.pathExtension.lowercased() == "robocoutline" else { return fileName }
        return path.deletingPathExtension
    }
}

struct OutlineWorkspaceEntry: Equatable, Identifiable, Sendable {
    var relativePath: String
    var name: String
    var isDirectory: Bool
    var cloudState: OutlineCloudFileState
    var isDownloaded: Bool { cloudState.isAvailable }
    var children: [OutlineWorkspaceEntry]?
    var id: String { relativePath }
    var displayName: String { isDirectory ? name : OutlineDocumentDisplayName.name(for: name) }

    init(relativePath: String, name: String, isDirectory: Bool, isDownloaded: Bool, children: [Self]?) {
        self.init(relativePath: relativePath, name: name, isDirectory: isDirectory,
                  cloudState: isDownloaded ? .available : .notDownloaded, children: children)
    }

    init(relativePath: String, name: String, isDirectory: Bool, cloudState: OutlineCloudFileState, children: [Self]?) {
        self.relativePath = relativePath; self.name = name; self.isDirectory = isDirectory
        self.cloudState = cloudState; self.children = children
    }

    mutating func updateCloudState(_ state: OutlineCloudFileState, at path: String) {
        if relativePath == path { cloudState = state; return }
        guard let index = children?.firstIndex(where: { path == $0.relativePath || path.hasPrefix($0.relativePath + "/") }) else { return }
        children?[index].updateCloudState(state, at: path)
    }

    func entry(at path: String) -> Self? {
        if relativePath == path { return self }
        return children?.first(where: { path == $0.relativePath || path.hasPrefix($0.relativePath + "/") })?.entry(at: path)
    }

    func sorted(mode: OutlineWorkspaceSortMode, manualOrder: [String: [String]], parent: String = "") -> Self {
        var value = self
        if let children {
            let ranks = Dictionary((manualOrder[relativePath] ?? []).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
            value.children = children.map { $0.sorted(mode: mode, manualOrder: manualOrder, parent: relativePath) }.sorted { a, b in
                if mode == .foldersFirst, a.isDirectory != b.isDirectory { return a.isDirectory }
                if mode == .manual {
                    let left = ranks[a.relativePath] ?? Int.max
                    let right = ranks[b.relativePath] ?? Int.max
                    if left != right { return left < right }
                }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        return value
    }
}

enum OutlineWorkspaceStorageError: LocalizedError {
    case unsupportedVersion(Int)
    case outsideWorkspace
    case invalidName
    case extensionChangeNotAllowed
    case documentBusy
    case destinationExists
    case notDownloaded

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): return "\(String(localized: "Unsupported folder data version.")) \(version)"
        case .outsideWorkspace: return String(localized: "The item is outside this folder.")
        case .invalidName: return String(localized: "Enter a valid file or folder name.")
        case .extensionChangeNotAllowed: return String(localized: "The file extension cannot be changed.")
        case .documentBusy: return String(localized: "Wait for the document operation to finish before renaming or moving it.")
        case .destinationExists: return String(localized: "An item with that name already exists.")
        case .notDownloaded: return String(localized: "The file has not finished downloading.")
        }
    }
}

extension OutlineWorkspaceWindowState {
    private enum CodingKeys: String, CodingKey {
        case id, showsFileTree, tabs, selectedDocumentID, frame
        case fileTreeVisible, headingNavigatorVisible, fileTreeWidth, headingNavigatorWidth
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        showsFileTree = try values.decode(Bool.self, forKey: .showsFileTree)
        tabs = try values.decodeIfPresent([OutlineWorkspaceTabState].self, forKey: .tabs) ?? []
        selectedDocumentID = try values.decodeIfPresent(UUID.self, forKey: .selectedDocumentID)
        frame = try values.decodeIfPresent(String.self, forKey: .frame)
        fileTreeVisible = try values.decodeIfPresent(Bool.self, forKey: .fileTreeVisible) ?? true
        headingNavigatorVisible = try values.decodeIfPresent(Bool.self, forKey: .headingNavigatorVisible) ?? true
        fileTreeWidth = try values.decodeIfPresent(Double.self, forKey: .fileTreeWidth) ?? 240
        headingNavigatorWidth = try values.decodeIfPresent(Double.self, forKey: .headingNavigatorWidth) ?? 220
    }
}
