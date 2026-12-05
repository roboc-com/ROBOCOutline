import Foundation

struct OutlineTextViewProjection: Equatable, Sendable {
    var string: String
    var lineIndices: [OutlineTextViewLineIndex]
    var utf16Count: Int
    private var rowIndexByBlockID: [OutlineBlockID: Int]
    private var rowIndexByLineStart: [Int: Int]
    private var rowIndexByLineEnd: [Int: Int]

    init(visibleRows: [OutlineVisibleRow]) {
        let projectionString = visibleRows.map(\.block.text).joined(separator: "\n")
        string = projectionString

        var nextUTF16Location = 0
        var nextLineIndices: [OutlineTextViewLineIndex] = []
        var nextRowIndexByBlockID: [OutlineBlockID: Int] = [:]
        var nextRowIndexByLineStart: [Int: Int] = [:]
        var nextRowIndexByLineEnd: [Int: Int] = [:]
        nextLineIndices.reserveCapacity(visibleRows.count)
        nextRowIndexByBlockID.reserveCapacity(visibleRows.count)
        nextRowIndexByLineStart.reserveCapacity(visibleRows.count)
        nextRowIndexByLineEnd.reserveCapacity(visibleRows.count)

        for (rowIndex, row) in visibleRows.enumerated() {
            let text = row.block.text
            let textUTF16Start = nextUTF16Location
            let textUTF16End = textUTF16Start + text.utf16.count
            let includesLineBreak = rowIndex < visibleRows.count - 1
            let lineUTF16End = textUTF16End + (includesLineBreak ? 1 : 0)

            nextUTF16Location = lineUTF16End

            nextLineIndices.append(OutlineTextViewLineIndex(
                blockID: row.id,
                rowIndex: rowIndex,
                text: text,
                textUTF16Range: textUTF16Start..<textUTF16End,
                lineUTF16Range: textUTF16Start..<lineUTF16End
            ))
            nextRowIndexByBlockID[row.id] = rowIndex
            nextRowIndexByLineStart[textUTF16Start] = rowIndex
            if textUTF16Start < lineUTF16End {
                nextRowIndexByLineEnd[lineUTF16End] = rowIndex
            }
        }

        lineIndices = nextLineIndices
        utf16Count = nextUTF16Location
        rowIndexByBlockID = nextRowIndexByBlockID
        rowIndexByLineStart = nextRowIndexByLineStart
        rowIndexByLineEnd = nextRowIndexByLineEnd
    }

    func lineIndex(containingUTF16Location location: Int) -> OutlineTextViewLineIndex? {
        guard let rowIndex = rowIndex(containingUTF16Location: location) else {
            return nil
        }
        return lineIndices[rowIndex]
    }

    func rowIndex(containingUTF16Location location: Int) -> Int? {
        guard !lineIndices.isEmpty else {
            return nil
        }
        let clampedLocation = max(0, min(location, utf16Count))
        var lowerBound = lineIndices.startIndex
        var upperBound = lineIndices.endIndex

        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            let line = lineIndices[middle]
            if clampedLocation < line.lineUTF16Range.lowerBound {
                upperBound = middle
            } else if clampedLocation >= line.lineUTF16Range.upperBound {
                lowerBound = middle + 1
            } else {
                return middle
            }
        }

        return min(lowerBound, lineIndices.index(before: lineIndices.endIndex))
    }

    func lineIndex(for blockID: OutlineBlockID) -> OutlineTextViewLineIndex? {
        guard let rowIndex = rowIndexByBlockID[blockID] else {
            return nil
        }
        return lineIndices[rowIndex]
    }

    func lineIndex(startingAtUTF16Location location: Int) -> OutlineTextViewLineIndex? {
        guard let rowIndex = rowIndexByLineStart[location] else {
            return nil
        }
        return lineIndices[rowIndex]
    }

    func lineIndex(endingAtUTF16Location location: Int) -> OutlineTextViewLineIndex? {
        guard let rowIndex = rowIndexByLineEnd[location] else {
            return nil
        }
        return lineIndices[rowIndex]
    }

    func isLineStart(_ location: Int) -> Bool {
        rowIndexByLineStart[location] != nil
    }

    func isLineBoundary(_ location: Int) -> Bool {
        rowIndexByLineStart[location] != nil || rowIndexByLineEnd[location] != nil
    }

    func rowRange(intersectingUTF16Range range: Range<Int>) -> Range<Int> {
        guard !lineIndices.isEmpty, !range.isEmpty,
              let firstRowIndex = rowIndex(containingUTF16Location: range.lowerBound),
              let lastRowIndex = rowIndex(containingUTF16Location: range.upperBound - 1)
        else {
            return 0..<0
        }

        return min(firstRowIndex, lastRowIndex)..<(max(firstRowIndex, lastRowIndex) + 1)
    }

    func clampedUTF16Range(_ range: NSRange) -> NSRange {
        let location = max(0, min(range.location, utf16Count))
        return NSRange(
            location: location,
            length: max(0, min(range.length, utf16Count - location))
        )
    }

    func resolvedLocation(atUTF16Location location: Int) -> OutlineTextViewResolvedLocation? {
        guard let lineIndex = lineIndex(containingUTF16Location: location) else {
            return nil
        }

        return OutlineTextViewResolvedLocation(
            blockID: lineIndex.blockID,
            rowIndex: lineIndex.rowIndex,
            offset: lineIndex.blockOffset(forUTF16Location: location)
        )
    }

    func utf16Location(for blockID: OutlineBlockID, offset: Int) -> Int? {
        guard let lineIndex = lineIndex(for: blockID) else {
            return nil
        }

        return lineIndex.utf16Location(forBlockOffset: offset)
    }

    func utf16Range(forSelectionSegments segments: [OutlineTextSelectionSegment]) -> NSRange? {
        guard let first = segments.first,
              let last = segments.last,
              let start = utf16Range(forSelectionSegment: first)?.lowerBound,
              let end = utf16Range(forSelectionSegment: last)?.upperBound,
              start <= end
        else {
            return nil
        }

        return NSRange(location: start, length: end - start)
    }

    func textSelectionSegments(
        forUTF16Range range: NSRange,
        preserving selection: OutlineTextEditorSelection? = nil
    ) -> [OutlineTextSelectionSegment] {
        if let selection, selection.preservesTextFragments,
           utf16Range(forSelectionSegments: selection.segments) == range {
            return selection.segments
        }
        let clampedRange = clampedUTF16Range(range)
        guard clampedRange.length > 0 else {
            return []
        }

        let selectionStart = clampedRange.location
        let selectionEnd = clampedRange.location + clampedRange.length
        var segments: [OutlineTextSelectionSegment] = []
        let rowRange = rowRange(intersectingUTF16Range: selectionStart..<selectionEnd)

        for lineIndex in lineIndices[rowRange] {
            guard selectionStart < lineIndex.lineUTF16Range.upperBound,
                  selectionEnd > lineIndex.lineUTF16Range.lowerBound
            else {
                continue
            }

            if selectionStart <= lineIndex.textUTF16Range.lowerBound,
               selectionEnd >= lineIndex.lineUTF16Range.upperBound {
                segments.append(.wholeRow(lineIndex.blockID))
                continue
            }

            let fragmentStartLocation = max(selectionStart, lineIndex.textUTF16Range.lowerBound)
            let fragmentEndLocation = min(selectionEnd, lineIndex.textUTF16Range.upperBound)
            let fragmentStart = lineIndex.blockOffset(forUTF16Location: fragmentStartLocation)
            let fragmentEnd = lineIndex.blockOffset(forUTF16Location: fragmentEndLocation)
            if fragmentStart < fragmentEnd {
                segments.append(.textFragment(OutlineTextSelectionFragment(
                    blockID: lineIndex.blockID,
                    range: fragmentStart..<fragmentEnd
                )))
            }
        }

        return segments
    }

    private func utf16Range(forSelectionSegment segment: OutlineTextSelectionSegment) -> Range<Int>? {
        switch segment {
        case .wholeRow(let id):
            guard let lineIndex = lineIndex(for: id) else {
                return nil
            }
            return lineIndex.lineUTF16Range
        case .textFragment(let fragment):
            guard let lineIndex = lineIndex(for: fragment.blockID) else {
                return nil
            }
            let lower = lineIndex.utf16Location(forBlockOffset: fragment.range.lowerBound)
            let upper = lineIndex.utf16Location(forBlockOffset: fragment.range.upperBound)
            return lower..<upper
        }
    }
}

struct OutlineTextViewLineIndex: Equatable, Sendable {
    var blockID: OutlineBlockID
    var rowIndex: Int
    var text: String
    var textUTF16Range: Range<Int>
    var lineUTF16Range: Range<Int>

    var textCharacterCount: Int {
        text.count
    }

    func blockOffset(forUTF16Location location: Int) -> Int {
        let clampedLocation = max(textUTF16Range.lowerBound, min(location, textUTF16Range.upperBound))
        return text.characterOffset(
            fromUTF16Location: clampedLocation - textUTF16Range.lowerBound
        )
    }

    func utf16Location(forBlockOffset offset: Int) -> Int {
        textUTF16Range.lowerBound + text.utf16Location(forCharacterOffset: offset)
    }
}

struct OutlineTextViewResolvedLocation: Equatable, Sendable {
    var blockID: OutlineBlockID
    var rowIndex: Int
    var offset: Int
}

struct OutlineTextSelectionFragment: Equatable, Sendable {
    var blockID: OutlineBlockID
    var range: Range<Int>
}

enum OutlineTextSelectionSegment: Equatable, Sendable {
    case textFragment(OutlineTextSelectionFragment)
    case wholeRow(OutlineBlockID)

    var blockID: OutlineBlockID {
        switch self {
        case .textFragment(let fragment):
            return fragment.blockID
        case .wholeRow(let id):
            return id
        }
    }
}

extension String {
    func normalizedLineEndings() -> String {
        replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    func characterOffset(fromUTF16Location location: Int) -> Int {
        let clampedLocation = max(0, min(location, utf16.count))
        var characterOffset = 0

        for index in indices {
            if index.utf16Offset(in: self) >= clampedLocation {
                return characterOffset
            }
            characterOffset += 1
        }

        return count
    }

    func utf16Location(forCharacterOffset offset: Int) -> Int {
        let clampedOffset = max(0, min(offset, count))
        let index = index(startIndex, offsetBy: clampedOffset)
        return index.utf16Offset(in: self)
    }

    func clampedUTF16Range(_ range: NSRange) -> NSRange {
        let location = max(0, min(range.location, utf16.count))
        return NSRange(
            location: location,
            length: max(0, min(range.length, utf16.count - location))
        )
    }

    func stringIndex(atUTF16Location location: Int) -> String.Index {
        let clampedLocation = max(0, min(location, utf16.count))
        let utf16Index = utf16.index(utf16.startIndex, offsetBy: clampedLocation)
        return String.Index(utf16Index, within: self) ?? endIndex
    }
}
