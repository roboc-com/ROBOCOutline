import Foundation

struct OutlineWorkspaceSearchHit: Identifiable {
    var id = UUID()
    var documentID: UUID?
    var url: URL?
    var title: String
    var line: Int?
    var snippet: String
    var query: String
}

extension OutlineWorkspaceController {
    func search(_ query: String, workspace: OutlineWorkspaceSession, downloadMissing: Bool) async throws -> (hits: [OutlineWorkspaceSearchHit], missing: Int) {
        guard !query.isEmpty else { return ([], 0) }
        var hits: [OutlineWorkspaceSearchHit] = []
        var searched: Set<String> = []
        var missing = 0
        func appendMatches(_ value: OutlineTextDocument, id: UUID?, url: URL?, title: String) {
            for (line, block) in value.blocks.enumerated() {
                if block.text.range(of: query, options: .literal) != nil {
                    hits.append(.init(documentID: id, url: url, title: title, line: line, snippet: block.text, query: query))
                }
            }
        }
        var openedIDs = Set(windows.values.filter { $0.workspaceID == workspace.id }.flatMap { $0.state.tabs.map(\.documentID) })
        let storage = OutlineWorkspaceStorage(root: workspace.root, machineID: "")
        for document in documents.values {
            if let url = document.url, (try? storage.relativePath(for: url)) != nil { openedIDs.insert(document.id) }
        }
        for id in openedIDs {
            guard let document = documents[id] else { continue }
            if let url = document.url { searched.insert(url.standardizedFileURL.path) }
            if document.title.localizedStandardContains(query) {
                hits.append(.init(documentID: id, url: document.url, title: document.title, line: nil, snippet: "", query: query))
            }
            appendMatches(document.document.textDocument, id: id, url: document.url, title: document.title)
        }
        func flattened(_ entry: OutlineWorkspaceEntry) -> [OutlineWorkspaceEntry] {
            entry.isDirectory ? (entry.children ?? []).flatMap(flattened) : [entry]
        }
        for entry in flattened(workspace.tree) {
            try Task.checkCancellation()
            let url = workspace.root.appendingPathComponent(entry.relativePath)
            if searched.contains(url.standardizedFileURL.path) { continue }
            if entry.name.localizedStandardContains(query) {
                hits.append(.init(documentID: nil, url: url, title: entry.relativePath, line: nil, snippet: "", query: query))
            }
            guard url.pathExtension.lowercased() == "robocoutline" else { continue }
            do {
                let data = try await readFile(url, downloadMissing: downloadMissing)
                guard let text = String(data: data, encoding: .utf8) else { missing += 1; continue }
                appendMatches(try MarkdownOutlineDecoder.decodeDocument(text), id: nil, url: url, title: entry.relativePath)
            } catch is CancellationError { throw CancellationError() }
            catch { missing += 1 }
        }
        return (hits, missing)
    }

    func openSearchHit(_ hit: OutlineWorkspaceSearchHit, in window: OutlineWorkspaceWindow) async {
        do {
            let session: OutlineDocumentSession?
            if let id = hit.documentID, let current = documents[id] { focus(id); session = current }
            else if let url = hit.url { session = try await openDocument(url, in: window, preview: true) }
            else { return }
            guard let session, let line = hit.line, !session.document.textDocument.blocks.isEmpty else { return }
            let model = OutlineDocumentModel(textDocument: session.document.textDocument)
            let block = model.blocks[min(line, model.blocks.count - 1)]
            guard let match = OutlineTextSearch.nextMatch(in: model, scope: .document, query: hit.query, startingAt: .init(blockID: block.id, offset: 0)) else { return }
            session.editor.editorScope = .document
            session.editor.navigatorSelectionIDs = []
            session.editor.searchSession.revealState = .revealing(match.blockID, in: model, scope: .document, collapsedIDs: session.editor.collapsedIDs)
            session.editor.selection = match.selection
            session.editor.selectionRestoreRevision += 1
            session.editor.editorFocusRequestRevision += 1
        } catch { report(error) }
    }
}
