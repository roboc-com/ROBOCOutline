import Foundation

struct OutlineSearchSession {
    enum Status { case idle, notFound, multilineQuery }

    private(set) var query = ""
    private(set) var lastQuery: String?
    private(set) var lastMatch: OutlineTextSearchMatch?
    private(set) var scope: OutlineEditorScope = .document
    private(set) var status = Status.idle
    var revealState = OutlineSearchRevealState.empty

    mutating func updateQuery(_ value: String) {
        if !OutlineTextSearch.isLiteralEqual(query, value) { invalidateContinuation() }
        query = value
        status = OutlineTextSearch.containsNewline(value) ? .multilineQuery : .idle
        if value.isEmpty { revealState = .empty }
    }

    mutating func invalidateContinuation() {
        lastQuery = nil
        lastMatch = nil
        status = .idle
    }

    mutating func finishPreservingDisplay() {
        query = ""
        invalidateContinuation()
        // Keep the current reveal as editing context; do not persist it as a fold change.
    }

    mutating func changeScope(_ scope: OutlineEditorScope) {
        self.scope = scope
        invalidateContinuation()
        revealState = .empty
    }

    mutating func execute(
        in model: OutlineDocumentModel, scope: OutlineEditorScope,
        collapsedIDs: Set<OutlineBlockID>, selection: OutlineTextEditorSelection
    ) -> OutlineTextSearchMatch? {
        if self.scope != scope { changeScope(scope) }
        guard !query.isEmpty else { return nil }
        guard !OutlineTextSearch.containsNewline(query) else {
            status = .multilineQuery
            return nil
        }
        let start: OutlineTextCursor?
        if let lastQuery, OutlineTextSearch.isLiteralEqual(query, lastQuery),
           let lastMatch, selection == lastMatch.selection {
            start = OutlineTextCursor(blockID: lastMatch.blockID, offset: lastMatch.range.upperBound)
        } else {
            start = selection.searchStart
        }
        guard let match = OutlineTextSearch.nextMatch(in: model, scope: scope, query: query, startingAt: start) else {
            status = .notFound
            return nil
        }
        lastQuery = query
        lastMatch = match
        status = .idle
        revealState = .revealing(match.blockID, in: model, scope: scope, collapsedIDs: collapsedIDs)
        return match
    }

    mutating func reconcileAfterEditing(
        in model: OutlineDocumentModel, scope: OutlineEditorScope,
        collapsedIDs: Set<OutlineBlockID>, selection: OutlineTextEditorSelection
    ) {
        invalidateContinuation()
        self.scope = scope
        guard revealState.targetBlockID != nil || !revealState.expandedHeadingIDs.isEmpty else { return }
        revealState = .revealing(selection.searchStart?.blockID, in: model, scope: scope, collapsedIDs: collapsedIDs)
    }
}

extension OutlineTextEditorSelection {
    var searchStart: OutlineTextCursor? {
        if let cursor { return cursor }
        guard let first = segments.first else { return nil }
        switch first {
        case .textFragment(let fragment):
            return OutlineTextCursor(blockID: fragment.blockID, offset: fragment.range.lowerBound)
        case .wholeRow(let id):
            return OutlineTextCursor(blockID: id, offset: 0)
        }
    }
}
