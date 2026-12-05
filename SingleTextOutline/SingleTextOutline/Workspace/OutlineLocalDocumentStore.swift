import Foundation

/// Device-local data is deliberately outside the workspace's provider folder.
actor OutlineLocalDocumentStore {
    let root: URL
    private let files = FileManager.default

    init(root: URL) { self.root = root }

    /// Import originals are retained independently of the bounded outline history.
    func backupImport(_ source: OutlineImportedSource, destination: URL, documentID: UUID) throws -> URL {
        let date = Date()
        let name = String(format: "%020.0f", date.timeIntervalSince1970 * 1_000_000) + "-" + UUID().uuidString
        let directory = root.appendingPathComponent("ImportBackups", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent(source.url.lastPathComponent)
        try source.data.write(to: original, options: .atomic)
        let metadata = OutlineImportBackupMetadata(documentID: documentID, sourcePath: source.url.path,
                                                  destinationPath: destination.path, createdAt: date)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(metadata).write(to: directory.appendingPathComponent("metadata.json"), options: .atomic)
        guard try Data(contentsOf: original) == source.data else { throw OutlineDocumentImportError.invalidBackup }
        return original
    }

    func saveRecovery(_ record: OutlineRecoveryRecord) throws {
        let target = root.appendingPathComponent("Recovery", isDirectory: true).appendingPathComponent(record.id.uuidString).appendingPathExtension("json")
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: target, options: .atomic)
    }

    func preserveConflict(documentID: UUID, local: Data, external: Data?) throws {
        // Conflict snapshots are visible through the same bounded history UI.
        try recordVersion(local, documentID: documentID)
        if let external { try recordVersion(external, documentID: documentID) }
    }

    func removeRecovery(_ id: UUID) throws {
        let target = root.appendingPathComponent("Recovery", isDirectory: true).appendingPathComponent(id.uuidString).appendingPathExtension("json")
        if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
    }

    func recoveryRecords() throws -> [OutlineRecoveryRecord] {
        let directory = root.appendingPathComponent("Recovery", isDirectory: true)
        guard files.fileExists(atPath: directory.path) else { return [] }
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }.map {
            try JSONDecoder().decode(OutlineRecoveryRecord.self, from: Data(contentsOf: $0))
        }
    }

    func recordVersion(_ data: Data, documentID: UUID) throws {
        let directory = historyDirectory(documentID)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = String(format: "%020.0f", Date().timeIntervalSince1970 * 1_000_000) + "-" + UUID().uuidString
        let url = directory.appendingPathComponent(name).appendingPathExtension("robocoutline")
        try data.write(to: url, options: .atomic)
        for version in try versions(documentID: documentID).dropFirst(100) {
            try files.removeItem(at: version.url)
        }
    }

    func versions(documentID: UUID) throws -> [OutlineSavedVersion] {
        let directory = historyDirectory(documentID)
        guard files.fileExists(atPath: directory.path) else { return [] }
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "robocoutline" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.map {
                .init(id: $0.lastPathComponent, date: try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast, url: $0)
            }
    }

    func readVersion(_ version: OutlineSavedVersion) throws -> OutlineTextDocument {
        guard version.url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/History/") else {
            throw CocoaError(.fileReadNoPermission)
        }
        let data = try Data(contentsOf: version.url)
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return try MarkdownOutlineDecoder.decodeDocument(text)
    }

    private func historyDirectory(_ id: UUID) -> URL {
        root.appendingPathComponent("History", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
