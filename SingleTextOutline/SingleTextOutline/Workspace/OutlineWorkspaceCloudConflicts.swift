import Foundation

struct OutlineCloudConflict: Sendable {
    var id: String
    var data: Data
}

extension OutlineWorkspaceRepository {
    func cloudConflicts(at url: URL) throws -> [OutlineCloudConflict] {
        try (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map { version in
            let id = try NSKeyedArchiver.archivedData(withRootObject: version.persistentIdentifier, requiringSecureCoding: false).base64EncodedString()
            return .init(id: id, data: try read(version.url))
        }
    }

    func resolveCloudConflict(at url: URL, id: String) throws {
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { target in
            result = Result {
                for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: target) ?? [] {
                    let key = try NSKeyedArchiver.archivedData(withRootObject: version.persistentIdentifier, requiringSecureCoding: false).base64EncodedString()
                    guard key == id else { continue }
                    version.isResolved = true
                    try version.remove()
                }
            }
        }
        if let error { throw error }
        try result?.get()
    }
}

extension OutlineWorkspaceController {
    func reviewConflicts(_ session: OutlineDocumentSession) async {
        session.dismissedCloudConflicts = []
        if let external = session.externalData { _ = await resolveConflict(session, external: external) }
        await refreshExternalChanges()
    }

    func reviewCloudConflicts(_ session: OutlineDocumentSession, current: Data) async throws {
        guard let url = session.url else { return }
        let versions = try await repository.cloudConflicts(at: url)
        for version in versions where !session.dismissedCloudConflicts.contains(version.id) {
            session.dismissedCloudConflicts.insert(version.id)
            guard documents[session.id] === session, session.url == url else { return }
            _ = await resolveConflict(session, external: version.data, cloud: version, current: try await repository.read(url))
        }
    }
}
