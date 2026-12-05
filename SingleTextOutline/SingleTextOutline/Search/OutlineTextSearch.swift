import Foundation

struct OutlineTextSearchMatch: Equatable {
    var blockID: OutlineBlockID
    var range: Range<Int>

    var selection: OutlineTextEditorSelection {
        OutlineTextEditorSelection(
            cursor: nil,
            segments: [.textFragment(OutlineTextSelectionFragment(blockID: blockID, range: range))],
            preservesTextFragments: true
        )
    }
}

enum OutlineTextSearch {
    static func isLiteralEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.elementsEqual(rhs.utf16)
    }

    static func containsNewline(_ query: String) -> Bool {
        query.unicodeScalars.contains { CharacterSet.newlines.contains($0) }
    }

    static func nextMatch(
        in model: OutlineDocumentModel,
        scope: OutlineEditorScope,
        query: String,
        startingAt cursor: OutlineTextCursor?
    ) -> OutlineTextSearchMatch? {
        guard !query.isEmpty, !containsNewline(query) else { return nil }
        let range = model.resolvedEditorScope(scope, collapsedIDs: []).contentRange
        guard !range.isEmpty else { return nil }
        let cursorIndex = model.index(for: cursor?.blockID)
        let startIndex = cursorIndex.flatMap { range.contains($0) ? $0 : nil } ?? range.lowerBound
        let startOffset = cursorIndex == startIndex ? max(0, cursor?.offset ?? 0) : 0

        for index in startIndex..<range.upperBound {
            if let match = firstMatch(
                in: model.blocks[index], query: query,
                minimumOffset: index == startIndex ? startOffset : 0
            ) { return match }
        }
        for index in range.lowerBound...startIndex {
            if let match = firstMatch(
                in: model.blocks[index], query: query, minimumOffset: 0,
                beforeOffset: index == startIndex ? startOffset : nil
            ) { return match }
        }
        return nil
    }

    private static func firstMatch(
        in block: OutlineTextBlock, query: String, minimumOffset: Int, beforeOffset: Int? = nil
    ) -> OutlineTextSearchMatch? {
        let text = block.text
        // Exact Character boundaries prevent selecting part of a combining sequence or emoji.
        var boundaries = Dictionary(uniqueKeysWithValues: text.indices.enumerated().map {
            ($0.element.utf16Offset(in: text), $0.offset)
        })
        boundaries[text.utf16.count] = text.count
        let source = text as NSString
        var location = text.utf16Location(forCharacterOffset: minimumOffset)
        while location < source.length {
            let candidate = source.range(
                of: query, options: .literal,
                range: NSRange(location: location, length: source.length - location)
            )
            guard candidate.location != NSNotFound else { return nil }
            if let lower = boundaries[candidate.location],
               let upper = boundaries[NSMaxRange(candidate)] {
                if let beforeOffset, lower >= beforeOffset { return nil }
                return OutlineTextSearchMatch(blockID: block.id, range: lower..<upper)
            }
            location = candidate.location + 1
        }
        return nil
    }
}
