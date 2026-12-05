import AppKit
import SwiftUI
import XCTest
@testable import SingleTextOutline

@MainActor
final class OutlineFoldViewportTests: XCTestCase {
    func testTabAndBacktabKeepWrappedHeadingCaretAtSameHeight() throws {
        let editor = try FoldViewportEditor(groupCount: 64, headingPrefix: String(repeating: "長い見出し ", count: 24))
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(48), offset: 96)
        try editor.position(cursor, atHeight: 10)
        let originalHeight = try editor.height(of: cursor)

        for level in [1, 0, 1, 0] {
            if level == 1 {
                editor.textView.insertTab(nil)
            } else {
                editor.textView.insertBacktab(nil)
            }
            editor.layout()
            XCTAssertEqual(editor.textView.visibleRows.first { $0.id == cursor.blockID }?.block.level, level)
            XCTAssertEqual(editor.textView.currentCursor(), cursor)
            XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
        }
    }

    func testTabAndBacktabKeepVisiblePartOfMultilineSelectionAtSameHeight() throws {
        let editor = try FoldViewportEditor(groupCount: 48)
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.bodyID(36, 5), offset: 0)
        try editor.position(cursor, atHeight: 60)
        let view = try XCTUnwrap(editor.textView)
        let start = try XCTUnwrap(view.projection.utf16Location(for: editor.bodyID(36, 0), offset: 0))
        let end = try XCTUnwrap(view.projection.utf16Location(for: editor.bodyID(36, 7), offset: 10))
        let range = NSRange(location: start, length: end - start)
        view.setSelectedRange(range)
        editor.layout()
        let anchor = try XCTUnwrap(view.captureViewportAnchor(for: view.currentSelection(), survivingIn: view.projection))
        XCTAssertNotEqual(anchor.cursor.blockID, editor.bodyID(36, 0))
        let originalHeight = try editor.height(of: anchor.cursor)
        let originalIndent = try XCTUnwrap(view.visibleRows.first { $0.id == cursor.blockID }).visualIndentLevel

        for delta in [1, 0, 1, 0] {
            if delta == 1 {
                view.insertTab(nil)
            } else {
                view.insertBacktab(nil)
            }
            editor.layout()
            XCTAssertEqual(view.visibleRows.first { $0.id == cursor.blockID }?.visualIndentLevel, originalIndent + delta)
            XCTAssertEqual(view.selectedRange(), range)
            XCTAssertEqual(try editor.height(of: anchor.cursor), originalHeight, accuracy: 1)
        }
    }

    func testUnfoldingInitiallyClosedHeadingKeepsInputAtEachCaretOffset() throws {
        for offset in [0, 4, 5] {
            let editor = try FoldViewportEditor(initiallyCollapsedGroups: [6])
            defer { editor.close() }
            try assertUnfoldKeepsInputOnHeading(
                editor, cursor: OutlineTextCursor(blockID: editor.headingID(6), offset: offset)
            )
        }
    }

    func testUnfoldingWrappedHeadingKeepsInputAfterUnicodeCharacters() throws {
        let headingPrefix = "見出し👨‍👩‍👧‍👦 " + String(repeating: "折り返しを含む長い見出し ", count: 8)
        let editor = try FoldViewportEditor(
            groupCount: 80, initiallyCollapsedGroups: [60], headingPrefix: headingPrefix
        )
        defer { editor.close() }
        try assertUnfoldKeepsInputOnHeading(
            editor, cursor: OutlineTextCursor(blockID: editor.headingID(60), offset: headingPrefix.count)
        )
    }

    private func assertUnfoldKeepsInputOnHeading(
        _ editor: FoldViewportEditor, cursor: OutlineTextCursor
    ) throws {
        let heading = try XCTUnwrap(editor.textView.visibleRows.first { $0.id == cursor.blockID })
        XCTAssertTrue(heading.isCollapsed)
        try editor.position(cursor, atHeight: 130)
        let originalHeight = try editor.height(of: cursor)

        try editor.controlReturn()

        XCTAssertEqual(editor.textView.currentCursor(), cursor)
        XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
        XCTAssertFalse(try XCTUnwrap(editor.textView.visibleRows.first { $0.id == cursor.blockID }).isCollapsed)
        let children = editor.textView.visibleRows.filter { $0.id != cursor.blockID }.map(\.block)
        editor.textView.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.layout()

        var expectedText = heading.block.text
        expectedText.insert("X", at: expectedText.index(expectedText.startIndex, offsetBy: cursor.offset))
        XCTAssertEqual(editor.textView.visibleRows.first { $0.id == cursor.blockID }?.block.text, expectedText)
        XCTAssertEqual(editor.textView.visibleRows.filter { $0.id != cursor.blockID }.map(\.block), children)
        XCTAssertEqual(editor.textView.currentCursor(), OutlineTextCursor(blockID: cursor.blockID, offset: cursor.offset + 1))
    }

    func testControlReturnKeepsHeadingAtSameScreenHeightAcrossRepeatedFolds() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(6), offset: 4)
        try editor.position(cursor, atHeight: 130)
        let originalHeight = try editor.height(of: cursor)

        for _ in 0..<4 {
            try editor.controlReturn()
            XCTAssertEqual(editor.textView.currentCursor(), cursor)
            XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
            XCTAssertNotNil(editor.textView.textLayoutManager)
        }
    }

    func testFoldingHiddenBodyKeepsReplacementHeadingNearOldCaret() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.bodyID(6, 3), offset: 20)
        try editor.position(cursor, atHeight: 140)
        let originalHeight = try editor.height(of: cursor)

        try editor.controlReturn()

        let restored = try XCTUnwrap(editor.textView.currentCursor())
        XCTAssertEqual(restored, OutlineTextCursor(blockID: editor.headingID(6), offset: 0))
        XCTAssertEqual(try editor.height(of: restored), originalHeight, accuracy: 1)
    }

    func testBatchFoldPreservesVisibleSelectedHeadingInsteadOfRevealingSelectionStart() throws {
        try assertBatchFoldPreservesVisibleHeading(groupCount: 24, anchorGroup: 6)
    }

    func testLargeBatchFoldPreservesVisibleHeadingAcrossRepeatedFolds() throws {
        try assertBatchFoldPreservesVisibleHeading(groupCount: 240, anchorGroup: 160, repetitions: 2)
    }

    private func assertBatchFoldPreservesVisibleHeading(groupCount: Int, anchorGroup: Int, repetitions: Int = 1) throws {
        // Keep the folded document taller than the viewport, even with search hidden.
        let editor = try FoldViewportEditor(groupCount: groupCount)
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(anchorGroup), offset: 0)
        try editor.position(cursor, atHeight: 100)
        editor.textView.setSelectedRange(NSRange(location: 0, length: editor.textView.projection.utf16Count))
        editor.layout()
        let originalHeight = try editor.height(of: cursor)

        for _ in 0..<repetitions {
            // This calls the same command callback used by the menu, without keyDown.
            XCTAssertTrue(editor.textView.commandDelegate?.textView(
                editor.textView, toggleFoldIn: editor.textView.currentSelection()
            ) ?? false)
            editor.layout()

            XCTAssertGreaterThan(editor.textView.selectedRange().length, 0)
            XCTAssertEqual(editor.textView.currentSelection().segments.count, groupCount)
            XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
            try editor.controlReturn()
            XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
        }
    }

    func testFoldAtDocumentEndClampsScrollAndKeepsCaretVisible() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(11), offset: 3)
        try editor.position(cursor, atHeight: 70)

        try editor.controlReturn()

        let height = try editor.height(of: cursor)
        XCTAssertGreaterThanOrEqual(height, 0)
        XCTAssertLessThan(height, editor.visibleHeight)
        let clipView = try XCTUnwrap(editor.textView.enclosingScrollView?.contentView)
        XCTAssertEqual(clipView.bounds.minY, clipView.constrainBoundsRect(clipView.bounds).minY, accuracy: 1)
        XCTAssertEqual(editor.textView.currentCursor(), cursor)
    }

    func testOtherSelectionRestoreStillRevealsItsDestinationAfterFolding() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(6), offset: 0)
        try editor.position(cursor, atHeight: 130)
        try editor.controlReturn()

        // The selection moves as usual after Undo; fold positioning must not
        // become a persistent scroll lock on subsequent editor operations.
        editor.textView.undo(nil)
        editor.layout()
        XCTAssertEqual(editor.textView.currentCursor(), cursor)
        XCTAssertNotNil(editor.textView.projection.utf16Location(for: editor.bodyID(6, 0), offset: 0))
        XCTAssertGreaterThanOrEqual(try editor.height(of: cursor), 0)
        XCTAssertLessThan(try editor.height(of: cursor), editor.visibleHeight)
    }

    func testLargeDocumentRetainsCaretPositionAfterUnfolding() throws {
        let editor = try FoldViewportEditor(groupCount: 240)
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(160), offset: 4)
        try editor.position(cursor, atHeight: 130)
        let originalHeight = try editor.height(of: cursor)

        for _ in 0..<2 {
            try editor.controlReturn()
            XCTAssertEqual(editor.textView.currentCursor(), cursor)
            XCTAssertEqual(try editor.height(of: cursor), originalHeight, accuracy: 1)
        }
    }

    func testDeferredPositionCorrectionDoesNotOverrideSubsequentScrolling() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(6), offset: 0)
        try editor.position(cursor, atHeight: 130)
        let textView = editor.textView!
        let anchor = try XCTUnwrap(textView.captureViewportAnchor(
            for: textView.currentSelection(), survivingIn: textView.projection
        ))
        XCTAssertTrue(textView.restoreViewportAnchor(anchor))
        let scroll = try XCTUnwrap(textView.enclosingScrollView)
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += 40
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        let requestedOrigin = clip.bounds.origin

        editor.layout()

        XCTAssertEqual(clip.bounds.minY, requestedOrigin.y, accuracy: 1)
    }

    func testDeferredPositionCorrectionDoesNotOverrideSubsequentSelection() throws {
        let editor = try FoldViewportEditor()
        defer { editor.close() }
        let cursor = OutlineTextCursor(blockID: editor.headingID(6), offset: 0)
        try editor.position(cursor, atHeight: 130)
        let textView = editor.textView!
        let anchor = try XCTUnwrap(textView.captureViewportAnchor(
            for: textView.currentSelection(), survivingIn: textView.projection
        ))
        XCTAssertTrue(textView.restoreViewportAnchor(anchor))
        let nextCursor = OutlineTextCursor(blockID: editor.bodyID(6, 0), offset: 20)
        let location = try XCTUnwrap(textView.projection.utf16Location(
            for: nextCursor.blockID, offset: nextCursor.offset
        ))
        textView.setSelectedRange(NSRange(location: location, length: 0))
        let expectedHeight = try editor.height(of: nextCursor)

        editor.layout()

        XCTAssertEqual(textView.currentCursor(), nextCursor)
        XCTAssertEqual(try editor.height(of: nextCursor), expectedHeight, accuracy: 1)
    }
}

@MainActor
private final class FoldViewportEditor {
    private let defaultsName = "OutlineFoldViewportTests.\(UUID().uuidString)"
    private let window: NSWindow
    private let hosting: NSHostingView<FoldViewportRoot>
    private(set) var textView: OutlineCommandTextView!

    init(
        groupCount: Int = 12,
        initiallyCollapsedGroups: Set<Int> = [],
        headingPrefix: String = "見出し"
    ) throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = OutlineEditorFontSettings(defaults: defaults)
        settings.apply(NSFont.monospacedSystemFont(ofSize: 16, weight: .regular))
        let blocks = (0..<groupCount).flatMap { group in
            [OutlineTextBlock(
                id: OutlineBlockID(rawValue: "heading-\(group)"),
                kind: .heading, level: 0, text: "\(headingPrefix) \(group)"
            )] + (0..<8).map { row in
                OutlineTextBlock(
                    id: OutlineBlockID(rawValue: "body-\(group)-\(row)"),
                    kind: .body, level: 1,
                    text: "本文 \(row) 日本語と😀を含む折り返し行です。" + String(repeating: "長いテキスト ", count: 8)
                )
            }
        }
        var document = OutlineTextDocument(blocks: blocks)
        document.setHeadingCollapsed(true, ids: Set(initiallyCollapsedGroups.map {
            OutlineBlockID(rawValue: "heading-\($0)")
        }))
        hosting = NSHostingView(rootView: FoldViewportRoot(
            document: OutlineMarkdownDocument(textDocument: document),
            fontSettings: settings
        ))
        window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 900, height: 400),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.toolbar = NSToolbar(identifier: "FoldViewportTests")
        window.contentView = hosting
        layout()
        func findTextView(_ view: NSView) -> OutlineCommandTextView? {
            if let textView = view as? OutlineCommandTextView { return textView }
            return view.subviews.lazy.compactMap(findTextView).first
        }
        textView = try XCTUnwrap(findTextView(hosting))
        window.makeFirstResponder(textView)
        layout()
    }

    func headingID(_ group: Int) -> OutlineBlockID { OutlineBlockID(rawValue: "heading-\(group)") }
    func bodyID(_ group: Int, _ row: Int) -> OutlineBlockID { OutlineBlockID(rawValue: "body-\(group)-\(row)") }

    func layout() {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }

    func close() {
        window.contentView = nil
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    var visibleHeight: CGFloat {
        let clip = textView.enclosingScrollView!.contentView
        return clip.bounds.height - clip.contentInsets.top - clip.contentInsets.bottom
    }

    func height(of cursor: OutlineTextCursor) throws -> CGFloat {
        let location = try XCTUnwrap(textView.projection.utf16Location(for: cursor.blockID, offset: cursor.offset))
        let rect = textView.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        let localRect = clip.convert(window.convertFromScreen(rect), from: nil)
        return localRect.minY - clip.bounds.minY - clip.contentInsets.top
    }

    func position(_ cursor: OutlineTextCursor, atHeight height: CGFloat) throws {
        let location = try XCTUnwrap(textView.projection.utf16Location(for: cursor.blockID, offset: cursor.offset))
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.scrollRangeToVisible(NSRange(location: location, length: 0))
        layout()
        let scroll = try XCTUnwrap(textView.enclosingScrollView)
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += try self.height(of: cursor) - height
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        layout()
        XCTAssertEqual(try self.height(of: cursor), height, accuracy: 1)
    }

    func controlReturn() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        textView.keyDown(with: event)
        layout()
    }
}

private struct FoldViewportRoot: View {
    @State var document: OutlineMarkdownDocument
    var fontSettings: OutlineEditorFontSettings

    var body: some View {
        ContentView(document: $document)
            .environmentObject(fontSettings)
    }
}
