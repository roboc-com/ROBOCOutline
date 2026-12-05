import Foundation

struct ProjectionTextEdit: Equatable, Sendable {
    var affectedRange: NSRange
    var replacementText: String
}

enum ProjectionTextMutationInput: Equatable, Sendable {
    case incremental(ProjectionTextEdit)
    case fullText(String)
}

struct ProjectionTextMutationResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var changedBlockID: OutlineBlockID?
    var isIncrementalTextEdit: Bool
}

enum ProjectionTextMutation {
    private static let insertionDeletionCost = 20
    private static let unrelatedSubstitutionCost = 21

    private enum LineDiffOperation: Equatable {
        case update(oldOffset: Int, text: String)
        case delete(oldOffset: Int)
        case insert(oldOffset: Int, text: String)
    }

    static func document(
        updating document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        with projectionText: String
    ) -> OutlineTextDocument {
        var next = document
        apply(
            newLines: lines(in: projectionText, visibleRowCount: visibleRows.count),
            visibleRows: visibleRows,
            to: &next
        )
        next.normalizeBodyLevels()
        return next
    }

    static func document(
        updating document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        with projectionText: String,
        restoringCursorAtUTF16Location location: Int
    ) -> OutlineDocumentCommandResult? {
        let normalized = projectionText.normalizedLineEndings()
        let newLines = lines(in: normalized, visibleRowCount: visibleRows.count)
        var next = document
        let rowIDs = apply(newLines: newLines, visibleRows: visibleRows, to: &next)
        next.normalizeBodyLevels()

        // Track the input line through the mutation. Rebuilding a full-document
        // projection loses the editor scope and can expose previously hidden rows.
        var rowIndex = 0
        var localUTF16Location = 0
        for codeUnit in normalized.utf16.prefix(max(0, location)) {
            if codeUnit == 0x0A {
                rowIndex += 1
                localUTF16Location = 0
            } else {
                localUTF16Location += 1
            }
        }
        guard !rowIDs.isEmpty,
              let block = next.blocks.first(where: {
                $0.id == rowIDs[min(rowIndex, rowIDs.count - 1)]
              })
        else {
            return nil
        }

        let offset: Int
        if rowIndex >= rowIDs.count {
            // The mutation may consume the final newline without creating a row.
            offset = block.text.count
        } else {
            let sourceLine = newLines[rowIndex]
            let sourceOffset = sourceLine.characterOffset(fromUTF16Location: localUTF16Location)
            // Count literal tabs as text while mapping the input line to the
            // updated row. No tab prefix is consumed as outline indentation.
            let removedPrefixCount = sourceLine.count - block.text.count
            offset = max(0, min(sourceOffset - removedPrefixCount, block.text.count))
        }
        return OutlineDocumentCommandResult(
            document: next,
            selection: OutlineTextCursor(blockID: block.id, offset: offset)
        )
    }

    static func canApplyIncrementally(
        _ edit: ProjectionTextEdit,
        projection: OutlineTextViewProjection
    ) -> Bool {
        guard !edit.replacementText.contains("\n"),
              !edit.replacementText.contains("\r"),
              !edit.replacementText.contains("\t")
        else {
            return false
        }

        let clampedRange = projection.clampedUTF16Range(edit.affectedRange)
        guard clampedRange == edit.affectedRange,
              let lineIndex = projection.lineIndex(
                containingUTF16Location: clampedRange.location
              )
        else {
            return false
        }

        return clampedRange.location >= lineIndex.textUTF16Range.lowerBound &&
            NSMaxRange(clampedRange) <= lineIndex.textUTF16Range.upperBound
    }

    static func apply(
        _ input: ProjectionTextMutationInput,
        updating document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        projection: OutlineTextViewProjection
    ) -> ProjectionTextMutationResult {
        switch input {
        case .incremental(let edit):
            if let result = applyIncrementalTextEdit(
                edit,
                updating: document,
                visibleRows: visibleRows,
                projection: projection
            ) {
                return result
            }
            return ProjectionTextMutationResult(
                document: document,
                changedBlockID: nil,
                isIncrementalTextEdit: false
            )
        case .fullText(let text):
            return ProjectionTextMutationResult(
                document: self.document(
                    updating: document,
                    visibleRows: visibleRows,
                    with: text
                ),
                changedBlockID: nil,
                isIncrementalTextEdit: false
            )
        }
    }

    private static func applyIncrementalTextEdit(
        _ edit: ProjectionTextEdit,
        updating document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        projection: OutlineTextViewProjection
    ) -> ProjectionTextMutationResult? {
        guard canApplyIncrementally(edit, projection: projection),
              let lineIndex = projection.lineIndex(
                containingUTF16Location: edit.affectedRange.location
              ),
              visibleRows.indices.contains(lineIndex.rowIndex)
        else {
            return nil
        }

        let row = visibleRows[lineIndex.rowIndex]
        guard document.blocks.indices.contains(row.index),
              document.blocks[row.index].id == row.id
        else {
            return nil
        }

        let localRange = NSRange(
            location: edit.affectedRange.location - lineIndex.textUTF16Range.lowerBound,
            length: edit.affectedRange.length
        )
        let nextText = NSMutableString(string: row.block.text)
        nextText.replaceCharacters(in: localRange, with: edit.replacementText)
        let replacementText = nextText as String
        guard replacementText != row.block.text else {
            return ProjectionTextMutationResult(
                document: document,
                changedBlockID: nil,
                isIncrementalTextEdit: true
            )
        }

        var next = document
        updateBlock(
            &next.blocks[row.index],
            withProjectionText: replacementText,
            baseDisplayIndent: row.block.bodyDisplayIndent
        )
        return ProjectionTextMutationResult(
            document: next,
            changedBlockID: row.id,
            isIncrementalTextEdit: true
        )
    }

    @discardableResult
    private static func apply(
        newLines: [String],
        visibleRows: [OutlineVisibleRow],
        to document: inout OutlineTextDocument
    ) -> [OutlineBlockID] {
        let oldLines = visibleRows.map(\.block.text)

        guard newLines != oldLines else {
            return visibleRows.map(\.id)
        }

        if newLines.count == oldLines.count {
            updateExistingRows(newLines, visibleRows: visibleRows, in: &document)
            return visibleRows.map(\.id)
        }

        return replaceChangedRows(oldLines: oldLines, newLines: newLines, visibleRows: visibleRows, in: &document)
    }

    private static func updateExistingRows(
        _ newLines: [String],
        visibleRows: [OutlineVisibleRow],
        in document: inout OutlineTextDocument
    ) {
        for (text, row) in zip(newLines, visibleRows) {
            guard document.blocks.indices.contains(row.index),
                  document.blocks[row.index].id == row.id
            else {
                continue
            }
            updateBlock(&document.blocks[row.index], withProjectionText: text, baseDisplayIndent: row.block.bodyDisplayIndent)
        }
    }

    private static func replaceChangedRows(
        oldLines: [String],
        newLines: [String],
        visibleRows: [OutlineVisibleRow],
        in document: inout OutlineTextDocument
    ) -> [OutlineBlockID] {
        var prefixCount = 0
        while prefixCount < oldLines.count,
              prefixCount < newLines.count,
              oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < oldLines.count - prefixCount,
              suffixCount < newLines.count - prefixCount,
              oldLines[oldLines.count - suffixCount - 1] == newLines[newLines.count - suffixCount - 1] {
            suffixCount += 1
        }

        let oldRange = prefixCount..<(oldLines.count - suffixCount)
        let newRange = prefixCount..<(newLines.count - suffixCount)
        let replacementTexts = Array(newLines[newRange])
        let replacementIDs = replaceVisibleRows(
            in: &document,
            oldRange: oldRange,
            replacementTexts: replacementTexts,
            visibleRows: visibleRows
        )
        document.ensureEditableBodyRow()
        return visibleRows[..<oldRange.lowerBound].map(\.id) +
            replacementIDs + visibleRows[oldRange.upperBound...].map(\.id)
    }

    private static func replaceVisibleRows(
        in document: inout OutlineTextDocument,
        oldRange: Range<Int>,
        replacementTexts: [String],
        visibleRows: [OutlineVisibleRow]
    ) -> [OutlineBlockID] {
        let oldRows = Array(visibleRows[oldRange.clamped(to: visibleRows.indices)])
        let template = templateBlock(for: oldRange, visibleRows: visibleRows)
        let operations = diffOperations(oldRows: oldRows, replacementTexts: replacementTexts)
        var pendingInsertions: [String] = []
        var pendingInsertionOffset: Int?
        var replacementIDs: [OutlineBlockID] = []
        replacementIDs.reserveCapacity(replacementTexts.count)

        func flushInsertions(at oldOffset: Int) {
            guard !pendingInsertions.isEmpty else {
                return
            }

            let extraBlocks = pendingInsertions.map { text in
                let bodyLine = bodyLine(from: text, baseDisplayIndent: template.bodyDisplayIndent)
                return OutlineTextBlock(
                    kind: template.kind,
                    level: template.level,
                    text: template.kind == .body ? bodyLine.text : text,
                    bodyDisplayIndent: template.kind == .body ? bodyLine.bodyDisplayIndent : nil
                )
            }
            let insertionIndex = insertionIndex(
                forOldOffset: oldOffset,
                oldRows: oldRows,
                oldRange: oldRange,
                visibleRows: visibleRows,
                document: document
            )
            document.blocks.insert(contentsOf: extraBlocks, at: insertionIndex)
            replacementIDs.append(contentsOf: extraBlocks.map(\.id))
            pendingInsertions.removeAll()
            pendingInsertionOffset = nil
        }

        for operation in operations {
            switch operation {
            case .insert(let oldOffset, let text):
                if let pendingInsertionOffset, pendingInsertionOffset != oldOffset {
                    flushInsertions(at: pendingInsertionOffset)
                }
                pendingInsertionOffset = oldOffset
                pendingInsertions.append(text)
            case .update(let oldOffset, let text):
                flushInsertions(at: oldOffset)
                updateVisibleRow(oldRows[oldOffset], text: text, in: &document)
                replacementIDs.append(oldRows[oldOffset].id)
            case .delete(let oldOffset):
                flushInsertions(at: oldOffset)
                removeVisibleRow(oldRows[oldOffset], from: &document)
            }
        }

        if let pendingInsertionOffset {
            flushInsertions(at: pendingInsertionOffset)
        }
        return replacementIDs
    }

    private static func diffOperations(
        oldRows: [OutlineVisibleRow],
        replacementTexts: [String]
    ) -> [LineDiffOperation] {
        let oldCount = oldRows.count
        let newCount = replacementTexts.count
        var costs = Array(
            repeating: Array(repeating: Int.max / 4, count: newCount + 1),
            count: oldCount + 1
        )
        costs[0][0] = 0

        for oldIndex in 0...oldCount {
            for newIndex in 0...newCount {
                let baseCost = costs[oldIndex][newIndex]
                guard baseCost < Int.max / 4 else {
                    continue
                }

                if oldIndex < oldCount, newIndex < newCount {
                    let cost = baseCost + substitutionCost(
                        from: oldRows[oldIndex].block.text,
                        to: replacementTexts[newIndex]
                    )
                    if cost < costs[oldIndex + 1][newIndex + 1] {
                        costs[oldIndex + 1][newIndex + 1] = cost
                    }
                }

                if oldIndex < oldCount {
                    let cost = baseCost + insertionDeletionCost
                    if cost < costs[oldIndex + 1][newIndex] {
                        costs[oldIndex + 1][newIndex] = cost
                    }
                }

                if newIndex < newCount {
                    let cost = baseCost + insertionDeletionCost
                    if cost < costs[oldIndex][newIndex + 1] {
                        costs[oldIndex][newIndex + 1] = cost
                    }
                }
            }
        }

        var operations: [LineDiffOperation] = []
        var oldIndex = oldCount
        var newIndex = newCount
        while oldIndex > 0 || newIndex > 0 {
            var deferredUpdate: LineDiffOperation?
            if oldIndex > 0, newIndex > 0 {
                let cost = substitutionCost(
                    from: oldRows[oldIndex - 1].block.text,
                    to: replacementTexts[newIndex - 1]
                )
                if costs[oldIndex][newIndex] == costs[oldIndex - 1][newIndex - 1] + cost {
                    let operation = LineDiffOperation.update(
                        oldOffset: oldIndex - 1,
                        text: replacementTexts[newIndex - 1]
                    )
                    if cost < unrelatedSubstitutionCost {
                        // When similar duplicate lines tie, preserve the later edited row.
                        operations.append(operation)
                        oldIndex -= 1
                        newIndex -= 1
                        continue
                    }
                    deferredUpdate = operation
                }
            }

            if oldIndex > 0,
               costs[oldIndex][newIndex] == costs[oldIndex - 1][newIndex] + insertionDeletionCost {
                operations.append(.delete(oldOffset: oldIndex - 1))
                oldIndex -= 1
                continue
            }

            if let deferredUpdate {
                operations.append(deferredUpdate)
                oldIndex -= 1
                newIndex -= 1
                continue
            }

            if newIndex > 0,
               costs[oldIndex][newIndex] == costs[oldIndex][newIndex - 1] + insertionDeletionCost {
                operations.append(.insert(oldOffset: oldIndex, text: replacementTexts[newIndex - 1]))
                newIndex -= 1
                continue
            }
        }

        return operations.reversed()
    }

    private static func substitutionCost(from oldText: String, to newText: String) -> Int {
        if oldText == newText {
            return 0
        }

        if oldText.isEmpty || newText.isEmpty {
            return unrelatedSubstitutionCost
        }

        let prefixCount = commonPrefixCount(oldText, newText)
        let suffixCount = commonSuffixCount(oldText, newText)
        let oldCount = oldText.count
        let newCount = newText.count
        var bestCost = unrelatedSubstitutionCost

        func candidateCost(
            sharedCharacterCount: Int,
            exactContainmentCost: Int,
            partialCostAdjustment: Int
        ) -> Int? {
            guard sharedCharacterCount > 0 else {
                return nil
            }

            if sharedCharacterCount == oldCount || sharedCharacterCount == newCount {
                return exactContainmentCost
            }

            let sharedOldRatio = Double(sharedCharacterCount) / Double(oldCount)
            let sharedNewRatio = Double(sharedCharacterCount) / Double(newCount)
            if sharedOldRatio >= 0.75 || sharedNewRatio >= 0.75 {
                return max(2, 10 - min(sharedCharacterCount, 8)) + partialCostAdjustment
            }

            if sharedOldRatio >= 0.5, sharedNewRatio >= 0.5 {
                return 10 + partialCostAdjustment
            }

            return nil
        }

        if let prefixCost = candidateCost(
            sharedCharacterCount: prefixCount,
            exactContainmentCost: 1,
            partialCostAdjustment: 0
        ) {
            bestCost = min(bestCost, prefixCost)
        }

        if let suffixCost = candidateCost(
            sharedCharacterCount: suffixCount,
            exactContainmentCost: 2,
            partialCostAdjustment: 1
        ) {
            bestCost = min(bestCost, suffixCost)
        }

        return bestCost
    }

    private static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (left, right) in zip(lhs, rhs) {
            guard left == right else {
                break
            }
            count += 1
        }
        return count
    }

    private static func commonSuffixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (left, right) in zip(lhs.reversed(), rhs.reversed()) {
            guard left == right else {
                break
            }
            count += 1
        }
        return count
    }

    private static func updateVisibleRow(
        _ row: OutlineVisibleRow,
        text: String,
        in document: inout OutlineTextDocument
    ) {
        guard let index = document.blocks.firstIndex(where: { $0.id == row.id }) else {
            return
        }

        updateBlock(&document.blocks[index], withProjectionText: text, baseDisplayIndent: row.block.bodyDisplayIndent)
    }

    private static func removeVisibleRow(
        _ row: OutlineVisibleRow,
        from document: inout OutlineTextDocument
    ) {
        guard let index = document.blocks.firstIndex(where: { $0.id == row.id }) else {
            return
        }

        document.blocks.remove(at: index)
    }

    private static func insertionIndex(
        forOldOffset oldOffset: Int,
        oldRows: [OutlineVisibleRow],
        oldRange: Range<Int>,
        visibleRows: [OutlineVisibleRow],
        document: OutlineTextDocument
    ) -> Int {
        if oldRows.indices.contains(oldOffset),
           let index = document.blocks.firstIndex(where: { $0.id == oldRows[oldOffset].id }) {
            return index
        }

        if oldOffset > 0,
           oldRows.indices.contains(oldOffset - 1),
           let previousIndex = document.blocks.firstIndex(where: { $0.id == oldRows[oldOffset - 1].id }) {
            let previousRow = oldRows[oldOffset - 1]
            if previousRow.isCollapsed, previousRow.hasChildren {
                return OutlineDocumentModel(textDocument: document)
                    .section(startingAt: previousIndex)
                    .upperBound
            }
            return min(previousIndex + 1, document.blocks.count)
        }

        return documentStartIndex(for: oldRange, visibleRows: visibleRows, document: document)
    }

    private static func templateBlock(
        for oldRange: Range<Int>,
        visibleRows: [OutlineVisibleRow]
    ) -> (kind: OutlineTextBlockKind, level: Int, bodyDisplayIndent: Int) {
        if oldRange.isEmpty,
           oldRange.lowerBound > 0,
           visibleRows.indices.contains(oldRange.lowerBound - 1) {
            let previousRow = visibleRows[oldRange.lowerBound - 1]
            if previousRow.isCollapsed,
               previousRow.hasChildren,
               visibleRows.indices.contains(oldRange.lowerBound) {
                let followingBlock = visibleRows[oldRange.lowerBound].block
                return (
                    followingBlock.kind,
                    followingBlock.level,
                    followingBlock.bodyDisplayIndent
                )
            }
            return insertionTemplate(after: previousRow.block)
        }

        if visibleRows.indices.contains(oldRange.lowerBound) {
            let block = visibleRows[oldRange.lowerBound].block
            return (block.kind, block.level, block.bodyDisplayIndent)
        }

        if oldRange.lowerBound > 0, visibleRows.indices.contains(oldRange.lowerBound - 1) {
            return insertionTemplate(after: visibleRows[oldRange.lowerBound - 1].block)
        }

        return (.body, 0, 0)
    }

    private static func insertionTemplate(
        after previous: OutlineTextBlock
    ) -> (kind: OutlineTextBlockKind, level: Int, bodyDisplayIndent: Int) {
        switch previous.kind {
        case .heading:
            return (.body, previous.level + 1, previous.level + 1)
        case .body:
            return (.body, previous.level, previous.bodyDisplayIndent)
        }
    }

    private static func documentStartIndex(
        for oldRange: Range<Int>,
        visibleRows: [OutlineVisibleRow],
        document: OutlineTextDocument
    ) -> Int {
        if visibleRows.indices.contains(oldRange.lowerBound) {
            return visibleRows[oldRange.lowerBound].index
        }

        if oldRange.lowerBound > 0, visibleRows.indices.contains(oldRange.lowerBound - 1) {
            return min(visibleRows[oldRange.lowerBound - 1].index + 1, document.blocks.count)
        }

        return 0
    }

    private static func lines(in text: String, visibleRowCount: Int) -> [String] {
        let normalized = text.normalizedLineEndings()
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n"), lines.count > visibleRowCount {
            lines.removeLast()
        }
        return lines
    }

    private static func updateBlock(
        _ block: inout OutlineTextBlock,
        withProjectionText text: String,
        baseDisplayIndent: Int
    ) {
        guard block.kind == .body else {
            block.text = text
            return
        }

        let bodyLine = bodyLine(from: text, baseDisplayIndent: baseDisplayIndent)
        block.text = bodyLine.text
        block.bodyDisplayIndent = bodyLine.bodyDisplayIndent
    }

    private static func bodyLine(
        from text: String,
        baseDisplayIndent: Int
    ) -> (text: String, bodyDisplayIndent: Int) {
        // Projection text is editor content, not the serialized outline format.
        // Indent commands change metadata explicitly; literal tabs stay text.
        (text, max(0, baseDisplayIndent))
    }
}
