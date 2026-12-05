import XCTest
@testable import SingleTextOutline

final class OutlineTextSearchTests: XCTestCase {
    func testFinishingSearchKeepsRevealAndDiscardsContinuation() throws {
        let rows = [block("A", heading: true), block("hit hit", level: 1)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        var session = OutlineSearchSession()
        session.updateQuery("hit")
        let hit = try XCTUnwrap(session.execute(in: model, scope: .document,
            collapsedIDs: [rows[0].id], selection: .empty))
        let reveal = session.revealState
        session.finishPreservingDisplay()
        XCTAssertEqual(session.query, "")
        XCTAssertNil(session.lastMatch)
        XCTAssertNil(session.lastQuery)
        XCTAssertEqual(session.status, .idle)
        XCTAssertEqual(session.revealState, reveal)
        session.updateQuery("hit")
        XCTAssertEqual(session.execute(in: model, scope: .document,
            collapsedIDs: [rows[0].id], selection: hit.selection), hit)
    }

    private func block(_ text: String, heading: Bool = false, level: Int = 0) -> OutlineTextBlock {
        OutlineTextBlock(kind: heading ? .heading : .body, level: level, text: text)
    }

    private func match(_ text: String, _ query: String, offset: Int = 0) -> OutlineTextSearchMatch? {
        let row = block(text)
        return OutlineTextSearch.nextMatch(
            in: OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: [row])),
            scope: .document, query: query, startingAt: OutlineTextCursor(blockID: row.id, offset: offset)
        )
    }

    func testLiteralSubstringsAndWhitespace() {
        XCTAssertEqual(match("東京都 東京", "東京")?.range, 0..<2)
        XCTAssertEqual(match(" a  b ", "  ")?.range, 2..<4)
        XCTAssertNil(match("Tokyo Ａ カ", "tokyo"))
        XCTAssertNil(match("Tokyo Ａ カ", "A"))
        XCTAssertNil(match("Tokyo Ａ カ", "か"))
        XCTAssertNil(match("abc", ""))
        XCTAssertNil(match("abc", "a\nb"))
    }

    func testUnicodeNormalizationIsNotEquivalent() {
        XCTAssertNil(match("é", "e\u{301}"))
        XCTAssertNil(match("e\u{301}", "é"))
        XCTAssertFalse(OutlineTextSearch.isLiteralEqual("é", "e\u{301}"))
        XCTAssertEqual(match("e\u{301}é", "e\u{301}")?.range, 0..<1)
    }

    func testRejectsPartialGraphemesAndContinuesToValidCandidate() {
        XCTAssertNil(match("e\u{301}", "e"))
        XCTAssertNil(match("e\u{301}", "\u{301}"))
        XCTAssertNil(match("👨‍👩‍👧‍👦", "👩"))
        XCTAssertNil(match("👍🏽", "👍"))
        XCTAssertEqual(match("e\u{301} e", "e")?.range, 2..<3)
        XCTAssertEqual(match("😀👨‍👩‍👧‍👦東京", "👨‍👩‍👧‍👦東京")?.range, 1..<4)
    }

    func testStartPositionAndWrapAcrossStart() {
        XCTAssertEqual(match("abc abc", "abc", offset: 4)?.range, 4..<7)
        XCTAssertEqual(match("abc abc", "abc", offset: 6)?.range, 0..<3)
        XCTAssertEqual(match("abc", "abc", offset: 1)?.range, 0..<3)
        XCTAssertEqual(match("aaa", "aa", offset: 2)?.range, 0..<2)
        XCTAssertEqual(match("abc abc", "abc", offset: 100)?.range, 0..<3)
    }

    func testHeadingScopeIncludesHiddenDescendantsAndExcludesSiblings() throws {
        let rows = [block("東京", heading: true), block("東京", level: 1),
                    block("東京", heading: true, level: 1), block("東京", level: 2),
                    block("東京", heading: true)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        var session = OutlineSearchSession()
        session.updateQuery("東京")
        var selection = OutlineTextEditorSelection.empty
        for index in [0, 1, 2, 3, 0] {
            let hit = try XCTUnwrap(session.execute(in: model, scope: .headingSubtree(rows[0].id),
                collapsedIDs: [rows[0].id, rows[2].id], selection: selection))
            XCTAssertEqual(hit.blockID, rows[index].id)
            selection = hit.selection
        }
    }

    func testContinuationDoesNotEnumerateOverlappingHits() throws {
        let row = block("aaa aa")
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: [row]))
        var session = OutlineSearchSession()
        session.updateQuery("aa")
        var selection = OutlineTextEditorSelection.empty
        for range in [0..<2, 4..<6, 0..<2] {
            let hit = try XCTUnwrap(session.execute(in: model, scope: .document, collapsedIDs: [], selection: selection))
            XCTAssertEqual(hit.range, range)
            selection = hit.selection
        }
    }

    func testQueryAndManualSelectionChangesRestartAtSelectionStart() throws {
        let row = block("abc abc")
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: [row]))
        var session = OutlineSearchSession()
        session.updateQuery("abc")
        let first = try XCTUnwrap(session.execute(in: model, scope: .document, collapsedIDs: [], selection: .empty))
        session.updateQuery("ab")
        XCTAssertEqual(session.execute(in: model, scope: .document, collapsedIDs: [], selection: first.selection)?.range, 0..<2)
        session.invalidateContinuation()
        let manual = OutlineTextEditorSelection(cursor: OutlineTextCursor(blockID: row.id, offset: 4), segments: [])
        XCTAssertEqual(session.execute(in: model, scope: .document, collapsedIDs: [], selection: manual)?.range, 4..<6)
    }

    func testTemporaryRevealReplacesOnlyClosedAncestors() throws {
        let rows = [block("A", heading: true), block("child", heading: true, level: 1),
                    block("hit hit", level: 2), block("B", heading: true), block("hit", level: 1)]
        var document = OutlineTextDocument(blocks: rows)
        document.setHeadingCollapsed(true, ids: [rows[0].id, rows[1].id, rows[3].id])
        let original = document
        let model = OutlineDocumentModel(textDocument: document)
        var session = OutlineSearchSession()
        session.updateQuery("hit")
        var selection = OutlineTextEditorSelection.empty
        for expected in [[rows[0].id, rows[1].id], [rows[0].id, rows[1].id], [rows[3].id]] {
            let hit = try XCTUnwrap(session.execute(in: model, scope: .document,
                collapsedIDs: document.persistedCollapsedHeadingIDs, selection: selection))
            XCTAssertEqual(session.revealState.expandedHeadingIDs, Set(expected))
            selection = hit.selection
        }
        XCTAssertEqual(model.textDocument, original)
        let reveal = OutlineSearchRevealState.revealing(rows[2].id, in: model, scope: .document, collapsedIDs: [rows[1].id])
        XCTAssertEqual(reveal.expandedHeadingIDs, [rows[1].id])
    }

    func testHeadingHitDoesNotUnfoldItsOwnChildren() {
        let rows = [block("A", heading: true), block("B", heading: true, level: 1), block("body", level: 2)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        let reveal = OutlineSearchRevealState.revealing(rows[1].id, in: model, scope: .document, collapsedIDs: [rows[0].id, rows[1].id])
        XCTAssertEqual(reveal.expandedHeadingIDs, [rows[0].id])
    }

    func testNoMatchAndTypingMaintainRevealButEmptyAndScopeReleaseIt() throws {
        let rows = [block("A", heading: true), block("hit", level: 1)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        var session = OutlineSearchSession()
        session.updateQuery("hit")
        let first = try XCTUnwrap(session.execute(in: model, scope: .document, collapsedIDs: [rows[0].id], selection: .empty))
        let reveal = session.revealState
        session.updateQuery("absent")
        XCTAssertEqual(session.revealState, reveal)
        XCTAssertNil(session.execute(in: model, scope: .document, collapsedIDs: [rows[0].id], selection: first.selection))
        XCTAssertEqual(session.status, .notFound)
        XCTAssertEqual(session.revealState, reveal)
        session.updateQuery("a\nb")
        XCTAssertEqual(session.status, .multilineQuery)
        session.updateQuery("")
        XCTAssertEqual(session.revealState, .empty)
        session.revealState = reveal
        session.changeScope(.headingSubtree(rows[0].id))
        XCTAssertEqual(session.revealState, .empty)
        XCTAssertNil(session.lastMatch)
    }

    func testRevealReconcilesMovedAndDeletedTargets() {
        let rows = [block("A", heading: true), block("hit", level: 1), block("B", heading: true)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        var session = OutlineSearchSession()
        session.revealState = .revealing(rows[1].id, in: model, scope: .document, collapsedIDs: [rows[0].id])
        let moved = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: [rows[0], rows[2], rows[1]]))
        session.reconcileAfterEditing(in: moved, scope: .document, collapsedIDs: [rows[0].id, rows[2].id],
            selection: OutlineTextEditorSelection(cursor: OutlineTextCursor(blockID: rows[1].id, offset: 0), segments: []))
        XCTAssertEqual(session.revealState.expandedHeadingIDs, [rows[2].id])
        session.reconcileAfterEditing(in: OutlineDocumentModel(textDocument: .empty), scope: .document,
            collapsedIDs: [rows[0].id], selection: .empty)
        XCTAssertEqual(session.revealState, .empty)
    }

    func testSearchSelectionRemainsAFragmentAtLastFoldedHeading() throws {
        let rows = [block("A", heading: true), block("secret", level: 1)]
        let document = OutlineTextDocument(blocks: rows)
        let projection = OutlineTextViewProjection(visibleRows: OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [rows[0].id]))
        let selection = OutlineTextSearchMatch(blockID: rows[0].id, range: 0..<1).selection
        let range = try XCTUnwrap(projection.utf16Range(forSelectionSegments: selection.segments))
        let segments = projection.textSelectionSegments(forUTF16Range: range, preserving: selection)
        XCTAssertEqual(segments, selection.segments)
        XCTAssertEqual(projection.textSelectionSegments(forUTF16Range: range), [.wholeRow(rows[0].id)])
        XCTAssertEqual(OutlineTextSelectionCommand.copyText(from: document, segments: segments, collapsedIDs: [rows[0].id]), "A")
        let deletion = try XCTUnwrap(OutlineTextSelectionCommand.deleteSelection(in: document, segments: segments, collapsedIDs: [rows[0].id]))
        XCTAssertEqual(deletion.document.blocks.map(\.text), ["", "secret"])
    }

    func testUnicodeResultMapsExactlyToUTF16DespiteIndentation() throws {
        let rows = [block("title", heading: true), block("😀 e\u{301} 👨‍👩‍👧‍👦 東京", level: 4)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        let projection = OutlineTextViewProjection(visibleRows: model.visibleRows(collapsedIDs: []))
        for query in ["😀", "e\u{301}", "👨‍👩‍👧‍👦", "東京"] {
            let hit = try XCTUnwrap(OutlineTextSearch.nextMatch(in: model, scope: .document, query: query, startingAt: nil))
            let range = try XCTUnwrap(projection.utf16Range(forSelectionSegments: hit.selection.segments))
            XCTAssertTrue(OutlineTextSearch.isLiteralEqual((projection.string as NSString).substring(with: range), query))
        }
    }

    func testAncestorResolutionStopsAtOutdentedBody() {
        let rows = [block("A", heading: true), block("child", level: 1), block("outside", level: 0), block("tail", level: 1)]
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: rows))
        XCTAssertEqual(model.ancestorHeadingIDs(of: 1, in: 0..<4), [rows[0].id])
        XCTAssertEqual(model.ancestorHeadingIDs(of: 3, in: 0..<4), [])
    }
}
