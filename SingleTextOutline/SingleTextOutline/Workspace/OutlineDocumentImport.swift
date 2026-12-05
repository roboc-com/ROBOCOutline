import Foundation

struct OutlineImportedSource: Codable, Equatable, Sendable {
    var url: URL
    var data: Data
    var bookmark: Data? = nil
}

struct OutlineImportBackupMetadata: Codable {
    var documentID: UUID
    var sourcePath: String
    var destinationPath: String
    var createdAt: Date
}

enum OutlineDocumentImportError: LocalizedError {
    case invalidDestination
    case invalidBackup
    case destinationChanged
    case sourceNotRemoved(URL)

    var errorDescription: String? {
        switch self {
        case .invalidDestination:
            return String(localized: "Choose a .robocoutline file separate from the imported source.")
        case .invalidBackup:
            return String(localized: "The import backup could not be verified. The original file has been kept.")
        case .destinationChanged:
            return String(localized: "The destination file changed. The original file has been kept. Please save again.")
        case .sourceNotRemoved:
            return String(localized: "The outline was saved, but the original file changed or could not be moved to the Trash. Check the original file and its import backup.")
        }
    }

    var failureReason: String? {
        if case .sourceNotRemoved(let url) = self { return url.path }
        return nil
    }
}

extension OutlineWorkspaceController {
    func isDocumentOpen(at url: URL, excluding documentID: UUID) -> Bool {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        return documents.values.contains {
            $0.id != documentID && $0.url?.standardizedFileURL.resolvingSymlinksInPath() == canonical
        }
    }

    func chooseSaveDestination(for session: OutlineDocumentSession) async -> URL? {
        let importedDestination = session.importedSource?.url.deletingPathExtension().appendingPathExtension("robocoutline")
        let name = session.url?.lastPathComponent ?? importedDestination?.lastPathComponent
            ?? (session.importedFrom?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")) + ".robocoutline"
        let window = windows.values.first { $0.state.tabs.contains { $0.documentID == session.id } }
        let workspace = window?.workspaceID.flatMap { workspaces[$0] }
        let directory = importedDestination?.deletingLastPathComponent() ?? session.suggestedDirectory ?? workspace?.root
        return await OutlineWorkspaceDialogs.saveDestination(named: name, directory: directory, on: window?.nativeWindow ?? activeWindow?.nativeWindow)
    }

    /// The saved outline and byte-for-byte backup must both survive before the
    /// source can leave its original location. File-tree Undo restores the source.
    func removeImportedSource(_ source: OutlineImportedSource, savedTo destination: URL,
                              savedData: Data, backup: URL) async throws {
        let repository = repository
        let workspace = workspaces.values.first {
            (try? OutlineWorkspaceStorage(root: $0.root, machineID: "").relativePath(for: source.url)) != nil
        }
        var trashURL: URL?
        let remove = {
            trashURL = try await repository.trashImportedSource(source, savedTo: destination,
                                                               savedData: savedData, backup: backup)
        }
        if let workspace {
            try await workspace.history.perform(.init(undo: {
                guard let trashURL else { return }
                try await repository.relocate(trashURL, to: source.url, copy: false)
            }, redo: remove))
            objectWillChange.send()
        } else {
            try await remove()
        }
    }
}
