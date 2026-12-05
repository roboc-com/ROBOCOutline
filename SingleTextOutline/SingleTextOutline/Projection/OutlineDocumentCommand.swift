import Foundation

struct OutlineTextCursor: Equatable, Sendable {
    var blockID: OutlineBlockID
    var offset: Int
}

enum OutlineEditorStructuralCommand: Equatable, Sendable {
    case splitBlock
    case mergeBackward
    case mergeForward
    case indent
    case outdent
}

struct OutlineDocumentCommandResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var selection: OutlineTextCursor
}

struct OutlineFoldCommandResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var collapsedIDs: Set<OutlineBlockID>
    var selection: OutlineTextCursor
}

struct OutlineFoldMutationResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var collapsedIDs: Set<OutlineBlockID>
}

struct OutlineFoldPlan: Equatable, Sendable {
    var headingIDs: [OutlineBlockID]
    var collapsed: Bool
}

enum OutlineHeadingMoveDestination: Equatable, Sendable {
    case before(OutlineBlockID)
    case after(OutlineBlockID)
    case asChild(of: OutlineBlockID)
}

struct OutlineHeadingMoveResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var movedHeadingIDs: [OutlineBlockID]
    var selection: OutlineTextCursor
    var revealIDs: Set<OutlineBlockID>
}

enum OutlineTextClipboardCommand: Equatable, Sendable {
    case copy
    case cut
    case delete
    case paste

    var mutatesDocument: Bool {
        switch self {
        case .copy:
            return false
        case .cut, .delete, .paste:
            return true
        }
    }
}

struct OutlineTextSelectionDeletionResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var selection: OutlineTextCursor
    var deletedIDs: Set<OutlineBlockID>
}

struct OutlineTextPasteResult: Equatable, Sendable {
    var document: OutlineTextDocument
    var selection: OutlineTextCursor
    var revealIDs: Set<OutlineBlockID>
}

enum OutlineDocumentCommand {
    static func apply(
        _ command: OutlineEditorStructuralCommand,
        to document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        cursor: OutlineTextCursor,
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> OutlineDocumentCommandResult? {
        switch command {
        case .splitBlock:
            return splitBlock(in: document, at: cursor, collapsedIDs: collapsedIDs)
        case .mergeBackward:
            return mergeBackward(in: document, visibleRows: visibleRows, at: cursor)
        case .mergeForward:
            return mergeForward(in: document, visibleRows: visibleRows, at: cursor)
        case .indent:
            return indent(in: document, at: cursor)
        case .outdent:
            return outdent(in: document, at: cursor)
        }
    }

    static func apply(
        _ command: OutlineEditorStructuralCommand,
        to document: OutlineTextDocument,
        rowIDs: [OutlineBlockID]
    ) -> OutlineTextDocument? {
        switch command {
        case .indent:
            return indent(in: document, rowIDs: rowIDs)
        case .outdent:
            return outdent(in: document, rowIDs: rowIDs)
        case .splitBlock, .mergeBackward, .mergeForward:
            return nil
        }
    }

    static func splitBlock(
        in document: OutlineTextDocument,
        at cursor: OutlineTextCursor,
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> OutlineDocumentCommandResult? {
        var next = document
        let model = OutlineDocumentModel(textDocument: next)
        guard let index = model.index(for: cursor.blockID) else {
            return nil
        }

        let selectedBlock = next.blocks[index]
        let clampedOffset = selectedBlock.text.clampedCharacterOffset(cursor.offset)
        if selectedBlock.kind == .heading,
           clampedOffset == selectedBlock.text.count,
           collapsedIDs.contains(cursor.blockID) {
            let insertionIndex = model.section(startingAt: index).upperBound
            let newBlock = OutlineTextBlock(kind: .heading, level: selectedBlock.level, text: "")
            next.blocks.insert(newBlock, at: insertionIndex)
            next.normalizeBodyLevels()
            return OutlineDocumentCommandResult(
                document: next,
                selection: OutlineTextCursor(blockID: newBlock.id, offset: 0)
            )
        }

        let parts = selectedBlock.text.splitAtCharacterOffset(clampedOffset)
        var trailingBlock = selectedBlock
        trailingBlock.id = .generated()
        trailingBlock.text = parts.trailing
        trailingBlock.source = nil

        if selectedBlock.kind == .heading, clampedOffset == selectedBlock.text.count {
            trailingBlock.kind = .body
            trailingBlock.level = selectedBlock.level + 1
            trailingBlock.bodyDisplayIndent = selectedBlock.level + 1
        }

        next.blocks[index].text = parts.leading
        next.blocks.insert(trailingBlock, at: index + 1)
        next.normalizeBodyLevels()
        return OutlineDocumentCommandResult(
            document: next,
            selection: OutlineTextCursor(blockID: trailingBlock.id, offset: 0)
        )
    }

    static func mergeBackward(
        in document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        at cursor: OutlineTextCursor
    ) -> OutlineDocumentCommandResult? {
        guard let visibleIndex = visibleRows.firstIndex(where: { $0.id == cursor.blockID }),
              visibleIndex > visibleRows.startIndex
        else {
            return unchanged(document, cursor: cursor)
        }

        var next = document
        let previousID = visibleRows[visibleRows.index(before: visibleIndex)].id
        guard let previousIndex = next.blocks.firstIndex(where: { $0.id == previousID }),
              let currentIndex = next.blocks.firstIndex(where: { $0.id == cursor.blockID })
        else {
            return nil
        }

        let selectionOffset = next.blocks[previousIndex].text.count
        next.blocks[previousIndex].text += next.blocks[currentIndex].text
        next.blocks.remove(at: currentIndex)
        next.normalizeBodyLevels()
        return OutlineDocumentCommandResult(
            document: next,
            selection: OutlineTextCursor(blockID: previousID, offset: selectionOffset)
        )
    }

    static func mergeForward(
        in document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        at cursor: OutlineTextCursor
    ) -> OutlineDocumentCommandResult? {
        guard let visibleIndex = visibleRows.firstIndex(where: { $0.id == cursor.blockID })
        else {
            return nil
        }

        let nextVisibleIndex = visibleRows.index(after: visibleIndex)
        guard nextVisibleIndex < visibleRows.endIndex else {
            return unchanged(document, cursor: cursor)
        }

        var next = document
        let nextID = visibleRows[nextVisibleIndex].id
        guard let currentIndex = next.blocks.firstIndex(where: { $0.id == cursor.blockID }),
              let nextIndex = next.blocks.firstIndex(where: { $0.id == nextID })
        else {
            return nil
        }

        let selectionOffset = next.blocks[currentIndex].text.clampedCharacterOffset(cursor.offset)
        next.blocks[currentIndex].text += next.blocks[nextIndex].text
        next.blocks.remove(at: nextIndex)
        next.normalizeBodyLevels()
        return OutlineDocumentCommandResult(
            document: next,
            selection: OutlineTextCursor(blockID: cursor.blockID, offset: selectionOffset)
        )
    }

    static func indent(
        in document: OutlineTextDocument,
        at cursor: OutlineTextCursor
    ) -> OutlineDocumentCommandResult? {
        guard let next = indent(in: document, rowIDs: [cursor.blockID]) else {
            return nil
        }

        return OutlineDocumentCommandResult(document: next, selection: clampedCursor(cursor, in: next))
    }

    static func indent(
        in document: OutlineTextDocument,
        rowIDs: [OutlineBlockID]
    ) -> OutlineTextDocument? {
        applyRowIndentCommand(.indent, in: document, rowIDs: rowIDs)
    }

    static func outdent(
        in document: OutlineTextDocument,
        at cursor: OutlineTextCursor
    ) -> OutlineDocumentCommandResult? {
        guard let next = outdent(in: document, rowIDs: [cursor.blockID]) else {
            return nil
        }

        return OutlineDocumentCommandResult(document: next, selection: clampedCursor(cursor, in: next))
    }

    static func outdent(
        in document: OutlineTextDocument,
        rowIDs: [OutlineBlockID]
    ) -> OutlineTextDocument? {
        applyRowIndentCommand(.outdent, in: document, rowIDs: rowIDs)
    }

    static func canToggleHeading(
        in document: OutlineTextDocument,
        rowIDs: [OutlineBlockID],
        collapsedIDs: Set<OutlineBlockID>
    ) -> Bool {
        toggleHeading(in: document, rowIDs: rowIDs, collapsedIDs: collapsedIDs) != nil
    }

    static func toggleHeading(
        in document: OutlineTextDocument,
        rowIDs: [OutlineBlockID],
        collapsedIDs: Set<OutlineBlockID>
    ) -> OutlineTextDocument? {
        var seenIDs = Set<OutlineBlockID>()
        let targetIDs = rowIDs.filter { seenIDs.insert($0).inserted }
        guard !targetIDs.isEmpty else {
            return nil
        }

        let model = OutlineDocumentModel(textDocument: document)
        let targetIndices = targetIDs.compactMap { model.index(for: $0) }
        guard targetIndices.count == targetIDs.count else {
            return nil
        }

        let targetBlocks = targetIndices.map { document.blocks[$0] }
        guard let targetKind = targetBlocks.first?.kind,
              targetBlocks.allSatisfy({ $0.kind == targetKind })
        else {
            return nil
        }

        let containsCollapsedHeadingWithChildren = targetIndices.contains { index in
            document.blocks[index].kind == .heading &&
                collapsedIDs.contains(document.blocks[index].id) &&
                model.hasChildren(at: index)
        }
        guard !containsCollapsedHeadingWithChildren else {
            return nil
        }

        let replacementKind: OutlineTextBlockKind = targetKind == .heading ? .body : .heading
        var next = document
        for index in targetIndices {
            if targetKind == .body, replacementKind == .heading {
                next.blocks[index].level = max(0, next.blocks[index].bodyDisplayIndent)
                next.blocks[index].bodyDisplayIndent = 0
            } else if targetKind == .heading, replacementKind == .body {
                next.blocks[index].bodyDisplayIndent = max(0, next.blocks[index].level)
            }
            next.blocks[index].kind = replacementKind
            next.blocks[index].source = nil
        }
        next.normalizeBodyLevels()
        return next
    }

    static func toggleFold(
        in document: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>,
        at cursor: OutlineTextCursor
    ) -> OutlineFoldCommandResult? {
        setFold(
            in: document,
            collapsedIDs: collapsedIDs,
            at: cursor,
            collapsed: !collapsedIDs.contains(cursor.blockID)
        )
    }

    static func setFold(
        in document: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>,
        at cursor: OutlineTextCursor,
        collapsed: Bool
    ) -> OutlineFoldCommandResult? {
        let model = OutlineDocumentModel(textDocument: document)
        guard let index = model.index(for: cursor.blockID),
              model.hasChildren(at: index)
        else {
            return OutlineFoldCommandResult(
                document: document,
                collapsedIDs: collapsedIDs,
                selection: cursor
            )
        }

        guard let mutation = setFold(
            in: document,
            collapsedIDs: collapsedIDs,
            headingIDs: [cursor.blockID],
            collapsed: collapsed
        ) else {
            return nil
        }

        return OutlineFoldCommandResult(
            document: mutation.document,
            collapsedIDs: mutation.collapsedIDs,
            selection: clampedCursor(cursor, in: mutation.document)
        )
    }

    static func foldPlan(
        in document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        selectedRowIDs: [OutlineBlockID],
        collapsedIDs: Set<OutlineBlockID>
    ) -> OutlineFoldPlan? {
        let selectedIDs = Set(selectedRowIDs)
        guard !selectedIDs.isEmpty else {
            return nil
        }

        struct HeadingContext {
            var id: OutlineBlockID
            var level: Int
        }

        var headingStack: [HeadingContext] = []
        var candidateIDs = Set<OutlineBlockID>()
        for row in visibleRows {
            switch row.block.kind {
            case .heading:
                while let last = headingStack.last,
                      last.level >= row.block.level {
                    headingStack.removeLast()
                }
                if selectedIDs.contains(row.id), row.hasChildren {
                    candidateIDs.insert(row.id)
                }
                headingStack.append(HeadingContext(id: row.id, level: row.block.level))

            case .body:
                guard selectedIDs.contains(row.id),
                      let owner = headingStack.last(where: {
                          $0.level < row.block.bodyDisplayIndent
                      })
                else {
                    continue
                }
                candidateIDs.insert(owner.id)
            }
        }

        guard !candidateIDs.isEmpty else {
            return nil
        }

        let model = OutlineDocumentModel(textDocument: document)
        let rootHeadingIDs = normalizedHeadingSectionRoots(
            Array(candidateIDs),
            in: document,
            model: model
        )
        .filter { model.hasChildren(at: $0.index) }
        .map(\.id)

        guard let firstHeadingID = rootHeadingIDs.first else {
            return nil
        }
        return OutlineFoldPlan(
            headingIDs: rootHeadingIDs,
            collapsed: !collapsedIDs.contains(firstHeadingID)
        )
    }

    static func setFold(
        in document: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>,
        headingIDs: [OutlineBlockID],
        collapsed: Bool
    ) -> OutlineFoldMutationResult? {
        let requestedIDs = Set(headingIDs)
        guard !requestedIDs.isEmpty else {
            return nil
        }

        let model = OutlineDocumentModel(textDocument: document)
        let validIDs: Set<OutlineBlockID> = Set(document.blocks.indices.compactMap {
            index -> OutlineBlockID? in
            let block = document.blocks[index]
            guard requestedIDs.contains(block.id),
                  block.kind == .heading,
                  model.hasChildren(at: index)
            else {
                return nil
            }
            return block.id
        })
        guard validIDs == requestedIDs else {
            return nil
        }

        var nextDocument = document
        nextDocument.setHeadingCollapsed(collapsed, ids: validIDs)
        var nextCollapsedIDs = collapsedIDs
        if collapsed {
            nextCollapsedIDs.formUnion(validIDs)
        } else {
            nextCollapsedIDs.subtract(validIDs)
        }

        return OutlineFoldMutationResult(
            document: nextDocument,
            collapsedIDs: nextCollapsedIDs
        )
    }

    static func moveHeadingSections(
        in document: OutlineTextDocument,
        sourceHeadingIDs: [OutlineBlockID],
        destination: OutlineHeadingMoveDestination
    ) -> OutlineHeadingMoveResult? {
        let model = OutlineDocumentModel(textDocument: document)
        let sourceRoots = normalizedHeadingSectionRoots(sourceHeadingIDs, in: document, model: model)
        guard !sourceRoots.isEmpty,
              let target = headingMoveTarget(for: destination, in: document, model: model)
        else {
            return nil
        }

        let sourceRanges = sourceRoots.map(\.section)
        guard !sourceRanges.contains(where: { $0.contains(target.index) }) else {
            return nil
        }

        let insertionIndex = target.insertionIndex
        guard sourceRanges.allSatisfy({
            !$0.contains(insertionIndex) || $0.lowerBound == insertionIndex
        }) else {
            return nil
        }

        let movedGroups = sourceRoots.map { root -> [OutlineTextBlock] in
            var blocks = Array(document.blocks[root.section])
            shiftMovedBlocks(&blocks, rootLevel: root.level, destinationLevel: target.destinationLevel)
            return blocks
        }
        let movedBlocks = movedGroups.flatMap { $0 }

        var next = document
        for range in sourceRanges.reversed() {
            next.blocks.removeSubrange(range)
        }

        let removedBeforeInsertion = sourceRanges.reduce(0) { partialResult, range in
            range.upperBound <= insertionIndex ? partialResult + range.count : partialResult
        }
        let adjustedInsertionIndex = max(
            next.blocks.startIndex,
            min(next.blocks.endIndex, insertionIndex - removedBeforeInsertion)
        )
        next.blocks.insert(contentsOf: movedBlocks, at: adjustedInsertionIndex)
        next.normalizeBodyLevels()

        guard next != document,
              let firstMoved = movedBlocks.first
        else {
            return nil
        }

        return OutlineHeadingMoveResult(
            document: next,
            movedHeadingIDs: movedGroups.compactMap { $0.first?.id },
            selection: OutlineTextCursor(blockID: firstMoved.id, offset: 0),
            revealIDs: target.revealIDs
        )
    }
}

enum OutlineTextPasteCommand {
    static func pasteStructuredMarkdown(
        _ markdown: String,
        into document: OutlineTextDocument,
        after targetID: OutlineBlockID?
    ) -> OutlineTextPasteResult? {
        guard var pastedBlocks = structuredPasteBlocks(from: markdown) else {
            return nil
        }

        let targetIndex = targetID.flatMap { id in
            document.blocks.firstIndex { $0.id == id }
        }
        if let result = pasteBlocksIntoChildlessEmptyHeading(
            pastedBlocks,
            into: document,
            at: targetIndex
        ) {
            return result
        }

        let insertionIndex = insertionIndex(afterTargetIndex: targetIndex, in: document)
        let firstStructuralIndex = pastedBlocks.firstIndex { $0.kind == .heading } ?? pastedBlocks.startIndex
        let firstBlock = pastedBlocks[firstStructuralIndex]
        let sourceLevel = firstBlock.kind == .heading ? firstBlock.level : firstBlock.bodyDisplayIndent
        let desiredLevel = desiredPasteLevel(
            forTargetIndex: targetIndex,
            firstPastedStructuralLevel: sourceLevel,
            in: document
        )
        let delta = desiredLevel - sourceLevel
        for index in pastedBlocks.indices {
            shiftPastedBlock(&pastedBlocks[index], delta: delta)
        }

        var next = document
        next.blocks.insert(contentsOf: pastedBlocks, at: insertionIndex)
        next.normalizeBodyLevels()

        guard let lastInserted = pastedBlocks.last else {
            return nil
        }

        return OutlineTextPasteResult(
            document: next,
            selection: OutlineTextCursor(blockID: lastInserted.id, offset: lastInserted.text.count),
            revealIDs: revealIDs(forTargetIndex: targetIndex, in: document)
        )
    }

    static func pastePlainTextRowsIntoHeadingSection(
        _ text: String,
        into document: OutlineTextDocument,
        afterHeading targetID: OutlineBlockID
    ) -> OutlineTextPasteResult? {
        let normalized = text.normalizedLineEndings()
        guard normalized.contains("\n"),
              let targetIndex = document.blocks.firstIndex(where: { $0.id == targetID }),
              document.blocks[targetIndex].kind == .heading,
              var pastedBlocks = plainTextPasteBlocks(from: normalized)
        else {
            return nil
        }

        if let result = pasteBlocksIntoChildlessEmptyHeading(
            pastedBlocks,
            into: document,
            at: targetIndex
        ) {
            return result
        }

        let desiredLevel = document.blocks[targetIndex].level + 1
        let delta = desiredLevel - pastedBlocks[pastedBlocks.startIndex].level
        for index in pastedBlocks.indices {
            shiftPastedBlock(&pastedBlocks[index], delta: delta)
        }

        var next = document
        next.blocks.insert(
            contentsOf: pastedBlocks,
            at: insertionIndex(afterTargetIndex: targetIndex, in: document)
        )
        next.normalizeBodyLevels()

        guard let lastInserted = pastedBlocks.last else {
            return nil
        }

        return OutlineTextPasteResult(
            document: next,
            selection: OutlineTextCursor(blockID: lastInserted.id, offset: lastInserted.text.count),
            revealIDs: [targetID]
        )
    }

    static func pasteStructuredMarkdown(
        _ markdown: String,
        into document: OutlineTextDocument,
        replacing segments: [OutlineTextSelectionSegment],
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> OutlineTextPasteResult? {
        guard var pastedBlocks = structuredPasteBlocks(from: markdown),
              let replacement = rowReplacementTarget(
                for: segments,
                in: document,
                collapsedIDs: collapsedIDs
              )
        else {
            return nil
        }

        let firstStructuralIndex = pastedBlocks.firstIndex { $0.kind == .heading } ?? pastedBlocks.startIndex
        let firstBlock = pastedBlocks[firstStructuralIndex]
        let sourceLevel = firstBlock.kind == .heading ? firstBlock.level : firstBlock.bodyDisplayIndent
        let desiredLevel = desiredReplacementLevel(for: replacement.referenceBlock)
        let delta = desiredLevel - sourceLevel
        for index in pastedBlocks.indices {
            shiftPastedBlock(&pastedBlocks[index], delta: delta)
        }

        var next = document
        var removedIDs: Set<OutlineBlockID> = []
        for id in replacement.rowIDs.reversed() {
            guard let index = next.blocks.firstIndex(where: { $0.id == id }) else {
                continue
            }
            removedIDs.insert(id)
            next.blocks.remove(at: index)
        }

        let insertionIndex = min(replacement.startIndex, next.blocks.endIndex)
        next.blocks.insert(contentsOf: pastedBlocks, at: insertionIndex)
        next.normalizeBodyLevels()

        guard let lastInserted = pastedBlocks.last else {
            return nil
        }

        return OutlineTextPasteResult(
            document: next,
            selection: OutlineTextCursor(blockID: lastInserted.id, offset: lastInserted.text.count),
            revealIDs: removedIDs
        )
    }
}

enum OutlineTextPlainPasteCommand {
    static func pastePlainText(
        _ text: String,
        into document: OutlineTextDocument,
        visibleRows: [OutlineVisibleRow],
        collapsedIDs: Set<OutlineBlockID>,
        projection: OutlineTextViewProjection,
        selectedRange: NSRange
    ) -> OutlineTextPasteResult? {
        let clampedRange = projection.clampedUTF16Range(selectedRange)
        let replacement = text.normalizedLineEndings()
        if clampedRange.length == 0,
           let target = projection.resolvedLocation(atUTF16Location: clampedRange.location),
           let rowPaste = OutlineTextPasteCommand.pastePlainTextRowsIntoHeadingSection(
            replacement,
            into: document,
            afterHeading: target.blockID
           ) {
            return rowPaste
        }

        var projectionText = projection.string
        let lowerBound = projectionText.stringIndex(atUTF16Location: clampedRange.location)
        let upperBound = projectionText.stringIndex(atUTF16Location: clampedRange.location + clampedRange.length)
        projectionText.replaceSubrange(lowerBound..<upperBound, with: replacement)

        guard let mutation = ProjectionTextMutation.document(
            updating: document,
            visibleRows: visibleRows,
            with: projectionText,
            restoringCursorAtUTF16Location: clampedRange.location + replacement.utf16.count
        ) else {
            return nil
        }

        // Keep the restored caret visible if splitting changes its section.
        // Literal tabs never change indentation or section membership.
        var revealIDs: Set<OutlineBlockID> = []
        if !collapsedIDs.isEmpty {
            let model = OutlineDocumentModel(textDocument: mutation.document)
            if let cursorIndex = model.index(for: mutation.selection.blockID) {
                let scopeStart = min(visibleRows.first?.index ?? 0, cursorIndex)
                revealIDs.formUnion(Set(model.ancestorHeadingIDs(
                    of: cursorIndex, in: scopeStart..<model.blocks.endIndex
                )).intersection(collapsedIDs))
            }
        }
        return OutlineTextPasteResult(
            document: mutation.document,
            selection: mutation.selection,
            revealIDs: revealIDs
        )
    }
}

enum OutlineTextSelectionCommand {
    static func copyText(
        from document: OutlineTextDocument,
        segments: [OutlineTextSelectionSegment],
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> String? {
        let model = OutlineDocumentModel(textDocument: document)
        let lines = segments.flatMap { segment -> [CopiedPlainTextLine] in
            switch segment {
            case .wholeRow(let id):
                return copiedWholeRowBlocks(
                    for: id,
                    in: document,
                    model: model,
                    collapsedIDs: collapsedIDs
                ).map { block in
                    CopiedPlainTextLine(
                        indent: copiedPlainTextIndent(for: block),
                        text: block.text
                    )
                }
            case .textFragment(let fragment):
                guard let block = model.block(for: fragment.blockID) else {
                    return []
                }
                return [CopiedPlainTextLine(
                    indent: nil,
                    text: block.text.substring(in: fragment.range)
                )]
            }
        }

        guard !lines.isEmpty else {
            return nil
        }

        let baseIndent = lines.compactMap(\.indent).min() ?? 0
        return lines.map { line in
            let indent = line.indent.map { max(0, $0 - baseIndent) } ?? 0
            return String(repeating: "\t", count: indent) + line.text
        }.joined(separator: "\n")
    }

    static func copyStructuredText(
        from document: OutlineTextDocument,
        segments: [OutlineTextSelectionSegment],
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> String? {
        let model = OutlineDocumentModel(textDocument: document)
        let pieces = segments.flatMap { segment -> [String] in
            switch segment {
            case .wholeRow(let id):
                return copiedWholeRowText(
                    for: id,
                    in: document,
                    model: model,
                    collapsedIDs: collapsedIDs
                ).map { [$0] } ?? []
            case .textFragment(let fragment):
                guard let block = model.block(for: fragment.blockID) else {
                    return []
                }
                return [block.text.substring(in: fragment.range)]
            }
        }

        guard !pieces.isEmpty else {
            return nil
        }
        return pieces.joined(separator: "\n")
    }

    static func deleteSelection(
        in document: OutlineTextDocument,
        segments: [OutlineTextSelectionSegment],
        collapsedIDs: Set<OutlineBlockID> = []
    ) -> OutlineTextSelectionDeletionResult? {
        guard let focus = deletionFocus(for: segments, in: document) else {
            return nil
        }

        var next = document
        var deletedIDs: Set<OutlineBlockID> = []
        for segment in segments.reversed() {
            switch segment {
            case .wholeRow(let id):
                let rowIDs = wholeRowIDs(
                    for: id,
                    in: document,
                    collapsedIDs: collapsedIDs
                )
                for rowID in rowIDs.reversed() {
                    guard let index = next.blocks.firstIndex(where: { $0.id == rowID }) else {
                        continue
                    }
                    deletedIDs.insert(rowID)
                    next.blocks.remove(at: index)
                }
            case .textFragment(let fragment):
                guard let index = next.blocks.firstIndex(where: { $0.id == fragment.blockID }) else {
                    continue
                }
                next.blocks[index].text.removeCharacters(in: fragment.range)
            }
        }

        next.normalizeBodyLevels()
        let selection = selectionAfterDeletion(focus, in: next)
        return OutlineTextSelectionDeletionResult(
            document: next,
            selection: selection,
            deletedIDs: deletedIDs
        )
    }
}

private extension OutlineTextPasteCommand {
    struct RowReplacementTarget {
        var startIndex: Int
        var referenceBlock: OutlineTextBlock
        var rowIDs: [OutlineBlockID]
    }

    static func pasteBlocksIntoChildlessEmptyHeading(
        _ pastedBlocks: [OutlineTextBlock],
        into document: OutlineTextDocument,
        at targetIndex: Int?
    ) -> OutlineTextPasteResult? {
        guard let targetIndex,
              document.blocks.indices.contains(targetIndex),
              document.blocks[targetIndex].kind == .heading,
              document.blocks[targetIndex].text.isEmpty,
              !OutlineDocumentModel(textDocument: document).hasChildren(at: targetIndex),
              let first = pastedBlocks.first
        else {
            return nil
        }

        let target = document.blocks[targetIndex]
        // A leading body fills the heading title; the remaining rows keep their
        // relative indentation with that body's indent anchored below the heading.
        let sourceLevel = first.kind == .heading ? first.level : first.bodyDisplayIndent
        let desiredLevel = target.level + (first.kind == .body ? 1 : 0)
        var remainingBlocks = Array(pastedBlocks.dropFirst())
        for index in remainingBlocks.indices {
            shiftPastedBlock(&remainingBlocks[index], delta: desiredLevel - sourceLevel)
        }

        var next = document
        // Retain the destination ID and level, including when it is the scope root.
        next.blocks[targetIndex].text = first.text
        next.blocks.insert(contentsOf: remainingBlocks, at: targetIndex + 1)
        next.normalizeBodyLevels()

        let lastInserted = remainingBlocks.last ?? next.blocks[targetIndex]
        return OutlineTextPasteResult(
            document: next,
            selection: OutlineTextCursor(blockID: lastInserted.id, offset: lastInserted.text.count),
            revealIDs: [target.id]
        )
    }

    static func structuredPasteBlocks(from markdown: String) -> [OutlineTextBlock]? {
        guard var pasteDocument = try? MarkdownOutlineDecoder.decodeDocument(markdown) else {
            return nil
        }
        pasteDocument.normalizeBodyLevels()
        let pastedBlocks = detachedPasteBlocks(from: pasteDocument.blocks)
        return pastedBlocks.isEmpty ? nil : pastedBlocks
    }

    static func plainTextPasteBlocks(from text: String) -> [OutlineTextBlock]? {
        detachedPasteBlocks(from: PlainTextDocumentDecoder.decode(text).blocks)
    }

    static func detachedPasteBlocks(
        from blocks: [OutlineTextBlock]
    ) -> [OutlineTextBlock] {
        blocks.map { block in
            var block = block
            block.id = .generated()
            block.attributes.foldState = nil
            block.source = nil
            return block
        }
    }

    static func rowReplacementTarget(
        for segments: [OutlineTextSelectionSegment],
        in document: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>
    ) -> RowReplacementTarget? {
        let selectedRowIDs = segments.compactMap { segment -> OutlineBlockID? in
            guard case .wholeRow(let id) = segment else {
                return nil
            }
            return id
        }
        guard selectedRowIDs.count == segments.count,
              let firstID = selectedRowIDs.first,
              let startIndex = document.blocks.firstIndex(where: { $0.id == firstID })
        else {
            return nil
        }

        let rowIDs = selectedRowIDs.flatMap { id in
            OutlineTextSelectionCommand.wholeRowIDs(
                for: id,
                in: document,
                collapsedIDs: collapsedIDs
            )
        }

        return RowReplacementTarget(
            startIndex: startIndex,
            referenceBlock: document.blocks[startIndex],
            rowIDs: rowIDs
        )
    }

    static func desiredPasteLevel(
        forTargetIndex targetIndex: Int?,
        firstPastedStructuralLevel: Int,
        in document: OutlineTextDocument
    ) -> Int {
        guard let targetIndex,
              document.blocks.indices.contains(targetIndex)
        else {
            return max(0, firstPastedStructuralLevel)
        }

        switch document.blocks[targetIndex].kind {
        case .heading:
            return document.blocks[targetIndex].level + 1
        case .body:
            return document.blocks[targetIndex].bodyDisplayIndent
        }
    }

    static func insertionIndex(afterTargetIndex targetIndex: Int?, in document: OutlineTextDocument) -> Int {
        guard let targetIndex,
              document.blocks.indices.contains(targetIndex)
        else {
            return document.blocks.endIndex
        }

        if document.blocks[targetIndex].kind == .heading {
            return OutlineDocumentModel(textDocument: document)
                .section(startingAt: targetIndex)
                .upperBound
        }

        return min(targetIndex + 1, document.blocks.endIndex)
    }

    static func desiredReplacementLevel(for referenceBlock: OutlineTextBlock) -> Int {
        switch referenceBlock.kind {
        case .heading:
            return max(0, referenceBlock.level)
        case .body:
            return max(0, referenceBlock.bodyDisplayIndent)
        }
    }

    static func shiftPastedBlock(_ block: inout OutlineTextBlock, delta: Int) {
        block.level = max(0, block.level + delta)
        if block.kind == .body {
            block.bodyDisplayIndent = max(0, block.bodyDisplayIndent + delta)
        }
    }

    static func revealIDs(
        forTargetIndex targetIndex: Int?,
        in document: OutlineTextDocument
    ) -> Set<OutlineBlockID> {
        guard let targetIndex,
              document.blocks.indices.contains(targetIndex),
              document.blocks[targetIndex].kind == .heading
        else {
            return []
        }

        return [document.blocks[targetIndex].id]
    }
}

private extension OutlineDocumentCommand {
    struct HeadingSectionRoot {
        var id: OutlineBlockID
        var index: Int
        var level: Int
        var section: Range<Int>
    }

    struct HeadingMoveTarget {
        var index: Int
        var insertionIndex: Int
        var destinationLevel: Int
        var revealIDs: Set<OutlineBlockID>
    }

    static func unchanged(
        _ document: OutlineTextDocument,
        cursor: OutlineTextCursor
    ) -> OutlineDocumentCommandResult {
        OutlineDocumentCommandResult(document: document, selection: clampedCursor(cursor, in: document))
    }

    static func clampedCursor(
        _ cursor: OutlineTextCursor,
        in document: OutlineTextDocument
    ) -> OutlineTextCursor {
        guard let block = document.blocks.first(where: { $0.id == cursor.blockID }) else {
            return cursor
        }

        return OutlineTextCursor(
            blockID: cursor.blockID,
            offset: block.text.clampedCharacterOffset(cursor.offset)
        )
    }

    static func previousHeadingIndex(before index: Int, in document: OutlineTextDocument) -> Int? {
        guard index > document.blocks.startIndex else {
            return nil
        }

        return stride(from: index - 1, through: document.blocks.startIndex, by: -1)
            .first { document.blocks[$0].kind == .heading }
    }

    static func normalizedHeadingSectionRoots(
        _ sourceHeadingIDs: [OutlineBlockID],
        in document: OutlineTextDocument,
        model: OutlineDocumentModel
    ) -> [HeadingSectionRoot] {
        var seenIDs = Set<OutlineBlockID>()
        let uniqueIDs = sourceHeadingIDs.filter { seenIDs.insert($0).inserted }
        guard !uniqueIDs.isEmpty else {
            return []
        }

        let requestedIDs = Set(uniqueIDs)
        let indices = document.blocks.indices.filter { index in
            requestedIDs.contains(document.blocks[index].id)
        }
        guard indices.count == uniqueIDs.count,
              indices.allSatisfy({ document.blocks[$0].kind == .heading })
        else {
            return []
        }

        var roots: [HeadingSectionRoot] = []
        var currentRootSectionUpperBound: Int?
        for index in indices {
            if let currentRootSectionUpperBound,
               index < currentRootSectionUpperBound {
                continue
            }

            let block = document.blocks[index]
            let section = model.section(startingAt: index)
            roots.append(HeadingSectionRoot(
                id: block.id,
                index: index,
                level: block.level,
                section: section
            ))
            currentRootSectionUpperBound = section.upperBound
        }
        return roots
    }

    static func headingMoveTarget(
        for destination: OutlineHeadingMoveDestination,
        in document: OutlineTextDocument,
        model: OutlineDocumentModel
    ) -> HeadingMoveTarget? {
        let targetID: OutlineBlockID
        switch destination {
        case .before(let id), .after(let id), .asChild(of: let id):
            targetID = id
        }

        guard let targetIndex = model.index(for: targetID),
              document.blocks[targetIndex].kind == .heading
        else {
            return nil
        }

        let target = document.blocks[targetIndex]
        switch destination {
        case .before:
            return HeadingMoveTarget(
                index: targetIndex,
                insertionIndex: targetIndex,
                destinationLevel: target.level,
                revealIDs: []
            )
        case .after:
            return HeadingMoveTarget(
                index: targetIndex,
                insertionIndex: model.section(startingAt: targetIndex).upperBound,
                destinationLevel: target.level,
                revealIDs: []
            )
        case .asChild:
            return HeadingMoveTarget(
                index: targetIndex,
                insertionIndex: asChildInsertionIndex(
                    forTargetAt: targetIndex,
                    in: document,
                    model: model
                ),
                destinationLevel: target.level + 1,
                revealIDs: [target.id]
            )
        }
    }

    static func asChildInsertionIndex(
        forTargetAt targetIndex: Int,
        in document: OutlineTextDocument,
        model: OutlineDocumentModel
    ) -> Int {
        let targetSection = model.section(startingAt: targetIndex)
        var insertionIndex = targetIndex + 1
        while insertionIndex < targetSection.upperBound,
              document.blocks[insertionIndex].kind == .body {
            insertionIndex += 1
        }
        return insertionIndex
    }

    static func shiftMovedBlocks(
        _ blocks: inout [OutlineTextBlock],
        rootLevel: Int,
        destinationLevel: Int
    ) {
        let delta = destinationLevel - rootLevel
        for index in blocks.indices {
            switch blocks[index].kind {
            case .heading:
                blocks[index].level = max(0, blocks[index].level + delta)
            case .body:
                blocks[index].bodyDisplayIndent = max(0, blocks[index].bodyDisplayIndent + delta)
            }
            blocks[index].source = nil
        }
    }

    static func applyRowIndentCommand(
        _ command: OutlineEditorStructuralCommand,
        in document: OutlineTextDocument,
        rowIDs: [OutlineBlockID]
    ) -> OutlineTextDocument? {
        let targetIndices = orderedUniqueIndices(for: rowIDs, in: document)
        guard !targetIndices.isEmpty else {
            return nil
        }

        var next = document
        var coveredIndices = IndexSet()
        var changedAnyRow = false
        for index in targetIndices where !coveredIndices.contains(index) {
            let shiftedRange: Range<Int>?
            switch command {
            case .indent:
                shiftedRange = indentRow(at: index, in: &next)
            case .outdent:
                shiftedRange = outdentRow(at: index, in: &next)
            case .splitBlock, .mergeBackward, .mergeForward:
                shiftedRange = nil
            }

            if let shiftedRange {
                coveredIndices.insert(integersIn: shiftedRange)
                changedAnyRow = true
            }
        }

        guard changedAnyRow else {
            return nil
        }

        next.normalizeBodyLevels()
        return next
    }

    static func orderedUniqueIndices(
        for rowIDs: [OutlineBlockID],
        in document: OutlineTextDocument
    ) -> [Int] {
        var seenIDs = Set<OutlineBlockID>()
        let uniqueIDs = rowIDs.filter { seenIDs.insert($0).inserted }
        guard !uniqueIDs.isEmpty else {
            return []
        }

        let targetIDs = Set(uniqueIDs)
        let indices = document.blocks.indices.filter { targetIDs.contains(document.blocks[$0].id) }
        guard indices.count == uniqueIDs.count else {
            return []
        }

        return indices
    }

    static func indentRow(
        at index: Int,
        in document: inout OutlineTextDocument
    ) -> Range<Int>? {
        guard document.blocks.indices.contains(index) else {
            return nil
        }

        if document.blocks[index].kind == .body {
            document.blocks[index].bodyDisplayIndent += 1
            return index..<(index + 1)
        }

        guard let previousHeadingIndex = previousHeadingIndex(before: index, in: document) else {
            return nil
        }

        let nextLevel = document.blocks[index].level + 1
        guard nextLevel <= document.blocks[previousHeadingIndex].level + 1 else {
            return nil
        }

        return shiftHeadingSection(startingAt: index, in: &document, delta: 1)
    }

    static func outdentRow(
        at index: Int,
        in document: inout OutlineTextDocument
    ) -> Range<Int>? {
        guard document.blocks.indices.contains(index) else {
            return nil
        }

        if document.blocks[index].kind == .body {
            let minimumDisplayIndent = OutlineDocumentModel(textDocument: document)
                .minimumBodyDisplayIndentForOutdent(at: index) ?? 0
            if document.blocks[index].bodyDisplayIndent > minimumDisplayIndent {
                document.blocks[index].bodyDisplayIndent -= 1
            } else {
                document.blocks[index].level = max(0, minimumDisplayIndent - 1)
                document.blocks[index].bodyDisplayIndent = 0
                document.blocks[index].kind = .heading
                document.blocks[index].source = nil
            }
            return index..<(index + 1)
        }

        let section = OutlineDocumentModel(textDocument: document).section(startingAt: index)
        guard section.allSatisfy({ document.blocks[$0].level > 0 }) else {
            return nil
        }

        return shiftHeadingSection(startingAt: index, in: &document, delta: -1)
    }

    @discardableResult
    static func shiftHeadingSection(
        startingAt index: Int,
        in document: inout OutlineTextDocument,
        delta: Int
    ) -> Range<Int> {
        let section = OutlineDocumentModel(textDocument: document).section(startingAt: index)
        for blockIndex in section {
            switch document.blocks[blockIndex].kind {
            case .heading:
                document.blocks[blockIndex].level = max(0, document.blocks[blockIndex].level + delta)
            case .body:
                document.blocks[blockIndex].bodyDisplayIndent = max(
                    0,
                    document.blocks[blockIndex].bodyDisplayIndent + delta
                )
            }
        }
        document.normalizeBodyLevels()
        return section
    }
}

private extension OutlineTextSelectionCommand {
    struct CopiedPlainTextLine {
        var indent: Int?
        var text: String
    }

    struct DeletionFocus {
        var fallbackIndex: Int
        var fragment: FragmentFocus?
    }

    struct FragmentFocus {
        var blockID: OutlineBlockID
        var offset: Int
    }

    static func copiedPlainTextIndent(for block: OutlineTextBlock) -> Int {
        switch block.kind {
        case .heading:
            return max(0, block.level)
        case .body:
            return max(0, block.bodyDisplayIndent)
        }
    }

    static func copiedWholeRowText(
        for id: OutlineBlockID,
        in document: OutlineTextDocument,
        model: OutlineDocumentModel,
        collapsedIDs: Set<OutlineBlockID>
    ) -> String? {
        let blocks = copiedWholeRowBlocks(
            for: id,
            in: document,
            model: model,
            collapsedIDs: collapsedIDs
        )
        guard !blocks.isEmpty else {
            return nil
        }

        return MarkdownOutlineEncoder.encodeFragment(
            OutlineTextDocument(blocks: blocks)
        )
    }

    static func copiedWholeRowBlocks(
        for id: OutlineBlockID,
        in document: OutlineTextDocument,
        model: OutlineDocumentModel,
        collapsedIDs: Set<OutlineBlockID>
    ) -> [OutlineTextBlock] {
        guard let index = model.index(for: id) else {
            return []
        }

        let block = document.blocks[index]
        if shouldExpandCollapsedSection(
            at: index,
            in: document,
            model: model,
            collapsedIDs: collapsedIDs
        ) {
            let section = model.section(startingAt: index)
            return Array(document.blocks[section])
        }

        return [block]
    }

    static func wholeRowIDs(
        for id: OutlineBlockID,
        in document: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>
    ) -> [OutlineBlockID] {
        let model = OutlineDocumentModel(textDocument: document)
        guard let index = model.index(for: id) else {
            return []
        }

        guard shouldExpandCollapsedSection(
            at: index,
            in: document,
            model: model,
            collapsedIDs: collapsedIDs
        ) else {
            return [id]
        }

        return model.section(startingAt: index).map { document.blocks[$0].id }
    }

    static func shouldExpandCollapsedSection(
        at index: Int,
        in document: OutlineTextDocument,
        model: OutlineDocumentModel,
        collapsedIDs: Set<OutlineBlockID>
    ) -> Bool {
        document.blocks.indices.contains(index) &&
            document.blocks[index].kind == .heading &&
            collapsedIDs.contains(document.blocks[index].id) &&
            model.hasChildren(at: index)
    }

    static func deletionFocus(
        for segments: [OutlineTextSelectionSegment],
        in document: OutlineTextDocument
    ) -> DeletionFocus? {
        guard let firstSegment = segments.first else {
            return nil
        }

        switch firstSegment {
        case .textFragment(let fragment):
            guard let fallbackIndex = document.blocks.firstIndex(where: { $0.id == fragment.blockID }) else {
                return nil
            }
            return DeletionFocus(
                fallbackIndex: fallbackIndex,
                fragment: FragmentFocus(
                    blockID: fragment.blockID,
                    offset: fragment.range.lowerBound
                )
            )
        case .wholeRow(let id):
            guard let fallbackIndex = document.blocks.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return DeletionFocus(fallbackIndex: fallbackIndex, fragment: nil)
        }
    }

    static func selectionAfterDeletion(
        _ focus: DeletionFocus,
        in document: OutlineTextDocument
    ) -> OutlineTextCursor {
        if let fragment = focus.fragment,
           let block = document.blocks.first(where: { $0.id == fragment.blockID }) {
            return OutlineTextCursor(
                blockID: fragment.blockID,
                offset: block.text.clampedCharacterOffset(fragment.offset)
            )
        }

        let targetIndex = min(focus.fallbackIndex, document.blocks.count - 1)
        return OutlineTextCursor(blockID: document.blocks[targetIndex].id, offset: 0)
    }
}

private extension String {
    func clampedCharacterOffset(_ offset: Int) -> Int {
        max(0, min(offset, count))
    }

    func splitAtCharacterOffset(_ offset: Int) -> (leading: String, trailing: String) {
        let splitIndex = index(startIndex, offsetBy: clampedCharacterOffset(offset))
        return (String(self[..<splitIndex]), String(self[splitIndex...]))
    }

    func substring(in characterRange: Range<Int>) -> String {
        let range = clampedStringIndexRange(for: characterRange)
        return String(self[range])
    }

    mutating func removeCharacters(in characterRange: Range<Int>) {
        let range = clampedStringIndexRange(for: characterRange)
        removeSubrange(range)
    }

    private func clampedStringIndexRange(for characterRange: Range<Int>) -> Range<String.Index> {
        let lowerOffset = max(0, min(characterRange.lowerBound, count))
        let upperOffset = max(lowerOffset, min(characterRange.upperBound, count))
        let lowerIndex = index(startIndex, offsetBy: lowerOffset)
        let upperIndex = index(startIndex, offsetBy: upperOffset)
        return lowerIndex..<upperIndex
    }
}
