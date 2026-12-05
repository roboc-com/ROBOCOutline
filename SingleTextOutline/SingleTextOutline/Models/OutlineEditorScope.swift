import Foundation

enum OutlineEditorScope: Hashable, Sendable {
    case document
    case headingSubtree(OutlineBlockID)

    var rootHeadingID: OutlineBlockID? {
        switch self {
        case .document:
            return nil
        case .headingSubtree(let id):
            return id
        }
    }
}

struct OutlineResolvedEditorScope: Equatable, Sendable {
    var scope: OutlineEditorScope
    var rootHeadingID: OutlineBlockID?
    var rootHeadingLevel: Int?
    var contentRange: Range<Int>
    var visualLevelBase: Int
    var rows: [OutlineVisibleRow]

    var isHeadingScope: Bool {
        rootHeadingID != nil
    }

    func containsBlock(_ id: OutlineBlockID, in document: OutlineTextDocument) -> Bool {
        contentRange.contains { index in
            document.blocks.indices.contains(index) && document.blocks[index].id == id
        }
    }
}
