import Foundation

struct OutlineVisibleRow: Identifiable, Equatable, Sendable {
    var block: OutlineTextBlock
    var index: Int
    var hasChildren: Bool
    var isCollapsed: Bool
    var isNestedUnderHeading: Bool
    var visualLevelBase: Int = 0

    var id: OutlineBlockID {
        block.id
    }

    var visualIndentLevel: Int {
        switch block.kind {
        case .heading:
            max(0, block.level - visualLevelBase)
        case .body:
            max(0, block.bodyDisplayIndent - visualLevelBase)
        }
    }

    var showsDisclosureGlyph: Bool {
        block.kind == .heading && hasChildren
    }
}
