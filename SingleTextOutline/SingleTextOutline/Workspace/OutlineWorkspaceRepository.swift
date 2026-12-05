import Foundation

struct OutlineWorkspaceLoaded {
    var metadata: OutlineWorkspaceMetadata
    var machine: OutlineWorkspaceMachineState
    var tree: OutlineWorkspaceEntry
    var repairedFiles: [URL]
}

enum OutlineDocumentWriteError: Error {
    case conflict(Data?)
}

/// Provider I/O runs on this actor rather than in a View or on the main actor.
actor OutlineWorkspaceRepository {
    let machineID: String
    private var stores: [String: OutlineWorkspaceStorage] = [:]
    private let files = FileManager.default
    private let cloudFiles: OutlineCloudFileAccess

    init(machineID: String, cloudFiles: OutlineCloudFileAccess = OutlineCloudFileAccess()) {
        self.machineID = machineID; self.cloudFiles = cloudFiles
    }

    private func prepareExistingCloudFile(_ url: URL) async throws {
        if let state = try? cloudFiles.state(url), !state.isAvailable { try await download(url) }
    }

    func open(_ root: URL) async throws -> OutlineWorkspaceLoaded {
        let storage = store(root)
        for url in [storage.commonURL, storage.machineURL] {
            try await prepareExistingCloudFile(url)
        }
        let metadata = try storage.loadMetadata()
        let state = try storage.loadMachineState()
        return .init(metadata: metadata, machine: state, tree: try storage.tree(), repairedFiles: storage.takeRecoveredFiles())
    }

    func refresh(_ root: URL) throws -> (OutlineWorkspaceMetadata, OutlineWorkspaceEntry, [URL]) {
        let storage = store(root)
        let metadata = try storage.loadMetadata(), tree = try storage.tree()
        return (metadata, tree, storage.takeRecoveredFiles())
    }

    func documentID(_ url: URL, root: URL, preferredID: UUID? = nil, replace: Bool = false) async throws -> UUID {
        let storage = store(root)
        try await prepareExistingCloudFile(storage.commonURL)
        try Task.checkCancellation()
        let path = try storage.relativePath(for: url)
        let metadata = try storage.updateMetadata {
            if replace || $0.documentIDs[path] == nil { $0.documentIDs[path] = preferredID ?? UUID() }
        }
        return metadata.documentIDs[path]!
    }

    func saveState(_ state: OutlineWorkspaceMachineState, root: URL) async throws {
        let storage = store(root)
        try await prepareExistingCloudFile(storage.machineURL)
        try Task.checkCancellation()
        try storage.saveMachineState(state)
    }

    func setOrder(_ paths: [String], parent: String, root: URL) throws -> OutlineWorkspaceMetadata {
        let storage = store(root)
        _ = try storage.url(for: parent)
        for path in paths { _ = try storage.url(for: path) }
        return try storage.updateMetadata { $0.manualOrder[parent] = paths }
    }

    /// Update both affected folders together without overwriting unrelated shared metadata.
    func setOrders(_ orders: [String: [String]], parents: Set<String>, root: URL) throws -> OutlineWorkspaceMetadata {
        let storage = store(root)
        for parent in parents { _ = try storage.url(for: parent) }
        for paths in orders.values { for path in paths { _ = try storage.url(for: path) } }
        return try storage.updateMetadata { value in
            for parent in parents { value.manualOrder[parent] = orders[parent] }
        }
    }

    func createFolder(_ name: String, parent: String, root: URL) throws {
        _ = try store(root).createFolder(named: name, in: parent)
    }

    func read(_ url: URL) throws -> Data {
        if try !cloudFiles.state(url).isAvailable {
            throw OutlineWorkspaceStorageError.notDownloaded
        }
        try Task.checkCancellation()
        var error: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { target in
            result = Result { try Data(contentsOf: target) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    func cloudState(_ url: URL) throws -> OutlineCloudFileState { try cloudFiles.state(url) }

    func download(_ url: URL, progress: OutlineCloudFileAccess.Progress = { _ in }) async throws {
        try await cloudFiles.download(url, progress: progress)
    }

    func containsItem(at url: URL, relatedTo primaryURL: URL? = nil) throws -> Bool {
        try withRelatedPresenter(at: url, primaryURL: primaryURL) { _ in
            do {
                _ = try files.attributesOfItem(atPath: url.path)
                return true
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return false
            }
        }
    }

    private func withRelatedPresenter<Value>(at url: URL, primaryURL: URL?,
                                            operation: (OutlineDocumentFilePresenter?) throws -> Value) rethrows -> Value {
        let presenter = primaryURL.map { OutlineDocumentFilePresenter(url: url, primaryURL: $0, onMove: { _ in }, onChange: {}) }
        if let presenter { NSFileCoordinator.addFilePresenter(presenter) }
        defer { if let presenter { NSFileCoordinator.removeFilePresenter(presenter) } }
        return try operation(presenter)
    }

    @discardableResult
    func write(_ data: Data, to url: URL, expected: Data?, requiresNewFile: Bool = false, relatedTo primaryURL: URL? = nil) throws -> Data? {
        try withRelatedPresenter(at: url, primaryURL: primaryURL) { presenter in
            var error: NSError?
            var result: Result<Data?, Error>?
            NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
                result = Result {
                    if requiresNewFile {
                        // Exclusive creation also rejects an item that appeared after
                        // the destination check, including directories and symlinks.
                        try data.write(to: target, options: .withoutOverwriting)
                    } else {
                        let current = self.files.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
                        guard current == expected else { throw OutlineDocumentWriteError.conflict(current) }
                        try data.write(to: target, options: .atomic)
                    }
                    // Capture independent access while the related-item sandbox
                    // extension is active, before the primary source is trashed.
                    return primaryURL == nil ? nil : try target.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                }
            }
            if let error { throw error }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return try result.get()
        }
    }

    func relocate(_ source: URL, to destination: URL, copy: Bool) throws {
        var error: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        func relocate(_ old: URL, _ new: URL) {
            result = Result {
                guard !self.files.fileExists(atPath: new.path) else { throw OutlineWorkspaceStorageError.destinationExists }
                if copy { try self.files.copyItem(at: old, to: new) }
                else {
                    coordinator.item(at: old, willMoveTo: new)
                    try self.files.moveItem(at: old, to: new)
                    coordinator.item(at: old, didMoveTo: new)
                }
            }
        }
        if copy {
            coordinator.coordinate(readingItemAt: source, options: [], writingItemAt: destination, options: [], error: &error, byAccessor: relocate)
        } else {
            coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: destination, options: [], error: &error, byAccessor: relocate)
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    func trash(_ url: URL, expected: Data? = nil) throws -> URL {
        var error: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { target in
            result = Result {
                if let expected, try Data(contentsOf: target) != expected { throw OutlineDocumentWriteError.conflict(try Data(contentsOf: target)) }
                return try self.trashItem(target)
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    func trashImportedSource(_ source: OutlineImportedSource, savedTo destination: URL,
                             savedData: Data, backup: URL) throws -> URL {
        guard source.url.standardizedFileURL.resolvingSymlinksInPath() != destination.standardizedFileURL.resolvingSymlinksInPath()
        else { throw OutlineDocumentImportError.invalidDestination }
        var error: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(readingItemAt: destination, options: [], writingItemAt: source.url,
                                       options: .forDeleting, error: &error) { saved, original in
            result = Result {
                try Task.checkCancellation()
                guard try Data(contentsOf: saved) == savedData else { throw OutlineDocumentImportError.destinationChanged }
                guard try Data(contentsOf: backup) == source.data else { throw OutlineDocumentImportError.invalidBackup }
                guard try Data(contentsOf: original) == source.data else { throw OutlineDocumentImportError.sourceNotRemoved(source.url) }
                return try self.trashItem(original)
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private func trashItem(_ url: URL) throws -> URL {
        var moved: NSURL?
        try files.trashItem(at: url, resultingItemURL: &moved)
        guard let moved else { throw CocoaError(.fileWriteUnknown) }
        return moved as URL
    }

    func uniqueDestination(_ url: URL) -> URL {
        var candidate = url
        var index = 2
        while files.fileExists(atPath: candidate.path) {
            let ext = url.pathExtension
            let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            let name = "\(stem) \(index)" + (ext.isEmpty ? "" : ".\(ext)")
            candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            index += 1
        }
        return candidate
    }

    func updatePaths(from old: String, to new: String, root: URL) throws -> OutlineWorkspaceMetadata {
        try store(root).updateMetadata { value in
            func moved(_ path: String) -> String {
                path == old ? new : (path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path)
            }
            // Destination metadata belongs to a displaced item, not the source.
            if value.documentIDs.keys.contains(where: { $0 == old || $0.hasPrefix(old + "/") }) {
                value.documentIDs = value.documentIDs.filter { path, _ in
                    !(path == new || path.hasPrefix(new + "/")) || path == old || path.hasPrefix(old + "/")
                }
            }
            value.documentIDs = Dictionary(value.documentIDs.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
            value.manualOrder = Dictionary(value.manualOrder.map { (moved($0.key), $0.value.map(moved)) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func store(_ root: URL) -> OutlineWorkspaceStorage {
        let key = root.standardizedFileURL.resolvingSymlinksInPath().path
        if let existing = stores[key] { return existing }
        let value = OutlineWorkspaceStorage(root: root, machineID: machineID)
        stores[key] = value
        return value
    }
}
