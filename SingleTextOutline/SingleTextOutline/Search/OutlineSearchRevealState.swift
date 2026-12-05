import Foundation

struct OutlineSearchRevealState: Equatable {
    var targetBlockID: OutlineBlockID?
    var expandedHeadingIDs: Set<OutlineBlockID> = []

    static let empty = OutlineSearchRevealState()

    func effectiveCollapsedIDs(_ collapsedIDs: Set<OutlineBlockID>) -> Set<OutlineBlockID> {
        collapsedIDs.subtracting(expandedHeadingIDs)
    }

    static func revealing(
        _ blockID: OutlineBlockID?, in model: OutlineDocumentModel,
        scope: OutlineEditorScope, collapsedIDs: Set<OutlineBlockID>
    ) -> Self {
        let range = model.resolvedEditorScope(scope, collapsedIDs: []).contentRange
        guard let index = model.index(for: blockID), range.contains(index) else { return .empty }
        return Self(
            targetBlockID: blockID,
            expandedHeadingIDs: Set(model.ancestorHeadingIDs(of: index, in: range))
                .intersection(collapsedIDs)
        )
    }

    func removingConflicts(
        with headingIDs: [OutlineBlockID], in model: OutlineDocumentModel
    ) -> Self {
        let ranges = headingIDs.compactMap { model.index(for: $0).map(model.section(startingAt:)) }
        let conflicts: (OutlineBlockID) -> Bool = { id in
            guard let index = model.index(for: id) else { return true }
            return ranges.contains { $0.contains(index) }
        }
        return Self(
            targetBlockID: targetBlockID.flatMap { conflicts($0) ? nil : $0 },
            expandedHeadingIDs: expandedHeadingIDs.filter { !conflicts($0) }
        )
    }
}
