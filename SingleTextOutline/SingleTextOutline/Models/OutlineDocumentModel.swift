import Foundation

struct OutlineDocumentModel: Equatable, Sendable {
    var textDocument: OutlineTextDocument

    var blocks: [OutlineTextBlock] {
        textDocument.blocks
    }

    func index(for id: OutlineBlockID?) -> Int? {
        guard let id else {
            return nil
        }
        return blocks.firstIndex { $0.id == id }
    }

    func block(for id: OutlineBlockID?) -> OutlineTextBlock? {
        guard let index = index(for: id) else {
            return nil
        }
        return blocks[index]
    }

    func section(startingAt index: Int) -> Range<Int> {
        guard blocks.indices.contains(index) else {
            return 0..<0
        }

        let block = blocks[index]
        guard block.kind == .heading else {
            return index..<(index + 1)
        }

        var endIndex = index + 1
        while endIndex < blocks.count {
            let candidate = blocks[endIndex]
            if visualIndentLevel(of: candidate) <= block.level {
                break
            }
            endIndex += 1
        }

        return index..<endIndex
    }

    func hasChildren(at index: Int) -> Bool {
        guard blocks.indices.contains(index), blocks[index].kind == .heading else {
            return false
        }
        let nextIndex = index + 1
        return blocks.indices.contains(nextIndex)
            && visualIndentLevel(of: blocks[nextIndex]) > blocks[index].level
    }

    func ancestorHeadingIDs(of index: Int, in range: Range<Int>) -> [OutlineBlockID] {
        guard range.contains(index), range.lowerBound >= blocks.startIndex,
              range.upperBound <= blocks.endIndex else { return [] }
        let ends = headingSectionEndIndices(in: range)
        return (range.lowerBound..<index).compactMap { candidate in
            blocks[candidate].kind == .heading && ends[candidate - range.lowerBound] > index
                ? blocks[candidate].id : nil
        }
    }

    func minimumBodyDisplayIndentForOutdent(at index: Int) -> Int? {
        guard blocks.indices.contains(index), blocks[index].kind == .body else {
            return nil
        }

        let bodyDisplayIndent = visualIndentLevel(of: blocks[index])
        guard bodyDisplayIndent > 0 else {
            return 0
        }

        guard index > blocks.startIndex else {
            return 0
        }

        for candidateIndex in stride(from: index - 1, through: blocks.startIndex, by: -1) {
            let candidate = blocks[candidateIndex]
            if candidate.kind == .heading,
               visualIndentLevel(of: candidate) < bodyDisplayIndent {
                return visualIndentLevel(of: candidate) + 1
            }
        }

        return 0
    }

    func normalizedEditorScope(_ scope: OutlineEditorScope) -> OutlineEditorScope {
        switch scope {
        case .document:
            return .document
        case .headingSubtree(let id):
            guard let index = index(for: id),
                  blocks[index].kind == .heading
            else {
                return .document
            }
            return scope
        }
    }

    func resolvedEditorScope(
        _ scope: OutlineEditorScope,
        collapsedIDs: Set<OutlineBlockID>
    ) -> OutlineResolvedEditorScope {
        switch normalizedEditorScope(scope) {
        case .document:
            let range = blocks.startIndex..<blocks.endIndex
            return OutlineResolvedEditorScope(
                scope: .document,
                rootHeadingID: nil,
                rootHeadingLevel: nil,
                contentRange: range,
                visualLevelBase: 0,
                rows: visibleRows(
                    in: range,
                    collapsedIDs: collapsedIDs,
                    visualLevelBase: 0
                )
            )
        case .headingSubtree(let id):
            guard let headingIndex = index(for: id),
                  blocks[headingIndex].kind == .heading
            else {
                return resolvedEditorScope(.document, collapsedIDs: collapsedIDs)
            }

            let heading = blocks[headingIndex]
            let range = section(startingAt: headingIndex)
            return OutlineResolvedEditorScope(
                scope: .headingSubtree(id),
                rootHeadingID: id,
                rootHeadingLevel: heading.level,
                contentRange: range,
                visualLevelBase: heading.level,
                rows: visibleRows(
                    in: range,
                    collapsedIDs: collapsedIDs,
                    visualLevelBase: heading.level
                )
            )
        }
    }

    func visibleRows(
        scope: OutlineEditorScope,
        collapsedIDs: Set<OutlineBlockID>
    ) -> [OutlineVisibleRow] {
        resolvedEditorScope(scope, collapsedIDs: collapsedIDs).rows
    }

    func visibleRows(collapsedIDs: Set<OutlineBlockID>) -> [OutlineVisibleRow] {
        visibleRows(
            in: blocks.startIndex..<blocks.endIndex,
            collapsedIDs: collapsedIDs,
            visualLevelBase: 0
        )
    }

    private func visibleRows(
        in range: Range<Int>,
        collapsedIDs: Set<OutlineBlockID>,
        visualLevelBase: Int
    ) -> [OutlineVisibleRow] {
        var rows: [OutlineVisibleRow] = []
        rows.reserveCapacity(min(range.count, 4_096))
        let sectionEndIndices = headingSectionEndIndices(in: range)
        var index = range.lowerBound
        var hasSeenHeading = false

        while index < range.upperBound {
            let block = blocks[index]
            let sectionEndIndex = block.kind == .heading
                ? sectionEndIndices[index - range.lowerBound]
                : index + 1
            let hasChildren = block.kind == .heading && sectionEndIndex > index + 1
            let isCollapsed = hasChildren && collapsedIDs.contains(block.id)
            rows.append(OutlineVisibleRow(
                block: block,
                index: index,
                hasChildren: hasChildren,
                isCollapsed: isCollapsed,
                isNestedUnderHeading: block.kind == .body && hasSeenHeading,
                visualLevelBase: visualLevelBase
            ))

            if block.kind == .heading {
                hasSeenHeading = true
            }

            if block.kind == .heading, hasChildren, isCollapsed {
                index = sectionEndIndex
            } else {
                index += 1
            }
        }

        return rows
    }

    private func headingSectionEndIndices(in range: Range<Int>) -> [Int] {
        guard !range.isEmpty else {
            return []
        }

        var sectionEndIndices = Array(repeating: range.upperBound, count: range.count)
        var candidateIndices: [Int] = []
        candidateIndices.reserveCapacity(min(range.count, 4_096))

        for index in range.reversed() {
            let level = visualIndentLevel(of: blocks[index])
            while let candidateIndex = candidateIndices.last,
                  visualIndentLevel(of: blocks[candidateIndex]) > level {
                candidateIndices.removeLast()
            }

            if blocks[index].kind == .heading {
                sectionEndIndices[index - range.lowerBound] =
                    candidateIndices.last ?? range.upperBound
            }
            candidateIndices.append(index)
        }

        return sectionEndIndices
    }

    private func visualIndentLevel(of block: OutlineTextBlock) -> Int {
        switch block.kind {
        case .heading:
            return max(0, block.level)
        case .body:
            return max(0, block.bodyDisplayIndent)
        }
    }
}
