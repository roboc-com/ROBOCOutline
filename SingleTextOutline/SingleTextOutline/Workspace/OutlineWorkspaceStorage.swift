import Foundation

/// All shared metadata access passes through file coordination. Call from a
/// background executor for provider-backed folders; this type owns no UI state.
final class OutlineWorkspaceStorage {
    private struct Header: Decodable { let version: Int? }
    static let directoryName = ".robocoutline"
    let root: URL
    let machineID: String
    private(set) var recoveredFiles: [URL] = []
    private let files: FileManager
    private let encoder: JSONEncoder

    init(root: URL, machineID: String, files: FileManager = .default) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.machineID = machineID
        self.files = files
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    func takeRecoveredFiles() -> [URL] {
        defer { recoveredFiles.removeAll() }
        return recoveredFiles
    }

    var metadataDirectory: URL { root.appendingPathComponent(Self.directoryName, isDirectory: true) }
    var commonURL: URL { metadataDirectory.appendingPathComponent("workspace.json") }
    var machineURL: URL { metadataDirectory.appendingPathComponent("machines", isDirectory: true).appendingPathComponent(machineID).appendingPathExtension("json") }

    func loadMetadata() throws -> OutlineWorkspaceMetadata {
        let result: OutlineWorkspaceMetadata = try load(commonURL, fallback: OutlineWorkspaceMetadata())
        guard result.version == 1 else { throw OutlineWorkspaceStorageError.unsupportedVersion(result.version) }
        return result
    }

    func loadMachineState() throws -> OutlineWorkspaceMachineState {
        let result: OutlineWorkspaceMachineState = try load(machineURL, fallback: OutlineWorkspaceMachineState())
        guard result.version == 1 else { throw OutlineWorkspaceStorageError.unsupportedVersion(result.version) }
        return result
    }

    /// Read-modify-write one shared file under the same coordination scope so
    /// another process's unrelated document IDs and sort orders are preserved.
    func updateMetadata(_ mutation: (inout OutlineWorkspaceMetadata) throws -> Void) throws -> OutlineWorkspaceMetadata {
        try files.createDirectory(at: metadataDirectory, withIntermediateDirectories: true)
        return try coordinatedWrite(commonURL) { url in
            var value: OutlineWorkspaceMetadata = try self.loadUncoordinated(url, fallback: OutlineWorkspaceMetadata())
            guard value.version == 1 else { throw OutlineWorkspaceStorageError.unsupportedVersion(value.version) }
            try mutation(&value)
            try self.encoder.encode(value).write(to: url, options: .atomic)
            return value
        }
    }

    func saveMachineState(_ state: OutlineWorkspaceMachineState) throws {
        try files.createDirectory(at: machineURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinatedWrite(machineURL) { url in
            if self.files.fileExists(atPath: url.path) {
                let current: OutlineWorkspaceMachineState = try self.loadUncoordinated(url, fallback: .init())
                guard current.version == 1 else { throw OutlineWorkspaceStorageError.unsupportedVersion(current.version) }
            }
            try self.encoder.encode(state).write(to: url, options: .atomic)
        }
    }

    func url(for relativePath: String) throws -> URL {
        guard !relativePath.hasPrefix("/") else { throw OutlineWorkspaceStorageError.outsideWorkspace }
        let value = canonicalURL(root.appendingPathComponent(relativePath).standardizedFileURL)
        guard value == root || value.path.hasPrefix(root.path + "/") else { throw OutlineWorkspaceStorageError.outsideWorkspace }
        guard value != metadataDirectory, !value.path.hasPrefix(metadataDirectory.path + "/") else {
            throw OutlineWorkspaceStorageError.outsideWorkspace
        }
        return value
    }

    func relativePath(for url: URL) throws -> String {
        let value = canonicalURL(url.standardizedFileURL)
        if value == root { return "" }
        guard value.path.hasPrefix(root.path + "/") else { throw OutlineWorkspaceStorageError.outsideWorkspace }
        let path = String(value.path.dropFirst(root.path.count + 1))
        _ = try self.url(for: path)
        return path
    }

    private func canonicalURL(_ url: URL) -> URL {
        if files.fileExists(atPath: url.path) { return url.resolvingSymlinksInPath() }
        let parent = url.deletingLastPathComponent()
        guard parent.path != url.path else { return url }
        // Foundation can leave an entire URL unresolved when its last component
        // does not yet exist. Resolve existing parents before allowing creation.
        return canonicalURL(parent).appendingPathComponent(url.lastPathComponent)
    }

    func tree() throws -> OutlineWorkspaceEntry {
        func read(_ folder: URL, relative: String) throws -> OutlineWorkspaceEntry {
            let keys = OutlineCloudFileState.resourceKeys.union([.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            let children = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            var entries: [OutlineWorkspaceEntry] = []
            for child in children where child.lastPathComponent != Self.directoryName {
                let info = try child.resourceValues(forKeys: keys)
                let path = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                let directory = info.isDirectory == true && info.isSymbolicLink != true && info.isPackage != true
                if directory {
                    entries.append(try read(child, relative: path))
                } else {
                    entries.append(.init(relativePath: path, name: child.lastPathComponent, isDirectory: false,
                        cloudState: OutlineCloudFileState.from(info), children: nil))
                }
            }
            return .init(relativePath: relative, name: folder.lastPathComponent, isDirectory: true, isDownloaded: true, children: entries)
        }
        return try read(root, relative: "")
    }

    func createFolder(named name: String, in parent: String) throws -> URL {
        try validate(name)
        let folder = try url(for: parent).appendingPathComponent(name, isDirectory: true)
        return try coordinatedWrite(folder) { target in
            guard !self.files.fileExists(atPath: target.path) else { throw OutlineWorkspaceStorageError.destinationExists }
            try self.files.createDirectory(at: target, withIntermediateDirectories: false)
            return target
        }
    }

    func validate(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0"), name != Self.directoryName else {
            throw OutlineWorkspaceStorageError.invalidName
        }
    }

    private func load<T: Codable>(_ url: URL, fallback: T) throws -> T {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Repair may move and recreate the file, so even this load needs write
        // coordination. Healthy files are read without rewriting them.
        return try coordinatedWrite(url) { target in
            let value = try self.loadUncoordinated(target, fallback: fallback)
            if !self.files.fileExists(atPath: target.path) {
                try self.encoder.encode(value).write(to: target, options: .atomic)
            }
            return value
        }
    }

    private func loadUncoordinated<T: Decodable>(_ url: URL, fallback: T) throws -> T {
        guard files.fileExists(atPath: url.path) else { return fallback }
        if try !OutlineCloudFileState.read(url).isAvailable {
            throw OutlineWorkspaceStorageError.notDownloaded
        }
        let data = try Data(contentsOf: url)
        do {
            let version = try JSONDecoder().decode(Header.self, from: data).version ?? 1
            guard version == 1 else { throw OutlineWorkspaceStorageError.unsupportedVersion(version) }
            return try JSONDecoder().decode(T.self, from: data)
        }
        catch is DecodingError {
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(UUID().uuidString).json")
            try files.moveItem(at: url, to: backup)
            recoveredFiles.append(backup)
            return fallback
        }
    }

    private func coordinatedWrite<T>(_ url: URL, body: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { target in
            result = Result { try body(target) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
