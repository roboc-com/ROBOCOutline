import AppKit
import SwiftUI
import XCTest
@testable import SingleTextOutline

@MainActor
final class OutlineSearchIntegrationTests: XCTestCase {
    func testNavigatorFoldPreservesCursorScopeSelectionAndScrollWithCachedNavigator() throws {
        let store = SearchDocumentStore(prefixCount: 100)
        store.document.textDocument.setHeadingCollapsed(false, ids: [.init(rawValue: "A")])
        let session = OutlineEditorSession(document: store.document.textDocument)
        let host = try SearchHost(store: store, session: session, usesCachedNavigator: true)
        defer { host.close() }
        let cursor = OutlineTextCursor(blockID: .init(rawValue: "a-body"), offset: 4)
        host.textView.setSelectedRange(NSRange(location: try XCTUnwrap(
            host.textView.projection.utf16Location(for: cursor.blockID, offset: cursor.offset)), length: 0))
        host.layout()
        let selection = session.selection
        let clip = try XCTUnwrap(host.textView.enclosingScrollView?.contentView)
        let origin = clip.bounds.origin

        try host.toggleHeadingDisclosure("A")

        XCTAssertTrue(session.collapsedIDs.contains(.init(rawValue: "A")))
        XCTAssertTrue(store.document.textDocument.persistedCollapsedHeadingIDs.contains(.init(rawValue: "A")))
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(session.editorScope, .document)
        XCTAssertEqual(session.navigatorSelectionIDs, [])
        XCTAssertEqual(session.selection, selection)
        XCTAssertEqual(host.textView.currentCursor(), cursor)
        XCTAssertFalse(host.textView.shouldDrawInsertionPoint)
        XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 1)

        try host.toggleHeadingDisclosure("A")

        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(host.textView.currentCursor(), cursor)
        XCTAssertNil(host.textView.concealedSelection)
        XCTAssertEqual(session.editorScope, .document)
        XCTAssertEqual(session.navigatorSelectionIDs, [])
        XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 1)
    }

    func testNavigatorFoldUndoRedoAndTypingKeepHiddenCursor() throws {
        let store = SearchDocumentStore()
        store.document.textDocument.setHeadingCollapsed(false, ids: [.init(rawValue: "A")])
        let session = OutlineEditorSession(document: store.document.textDocument)
        let host = try SearchHost(store: store, session: session, usesCachedNavigator: true)
        defer { host.close() }
        let cursor = OutlineTextCursor(blockID: .init(rawValue: "a-body"), offset: 4)
        host.textView.setSelectedRange(NSRange(location: try XCTUnwrap(
            host.textView.projection.utf16Location(for: cursor.blockID, offset: cursor.offset)), length: 0))
        host.layout()
        try host.toggleHeadingDisclosure("A")
        host.textView.undo(nil)
        host.layout()
        XCTAssertFalse(session.collapsedIDs.contains(.init(rawValue: "A")))
        XCTAssertEqual(host.textView.currentCursor(), cursor)
        host.textView.redo(nil)
        host.layout()
        XCTAssertTrue(session.collapsedIDs.contains(.init(rawValue: "A")))
        XCTAssertEqual(host.textView.currentCursor(), cursor)

        host.textView.insertText("X", replacementRange: host.textView.selectedRange())
        host.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first { $0.id == cursor.blockID }?.text, "hit Xin A")
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "A")
        XCTAssertEqual(host.textView.currentCursor(), OutlineTextCursor(blockID: cursor.blockID, offset: 5))
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id == cursor.blockID })
    }

    func testBodyFoldAndSearchRevealUpdateCachedHeadingTree() throws {
        let store = SearchDocumentStore()
        let child = OutlineTextBlock(id: .init(rawValue: "child"), kind: .heading, level: 1, text: "Child")
        store.document.textDocument.blocks.insert(child, at: 1)
        store.document.textDocument.blocks[2].bodyDisplayIndent = 2
        let session = OutlineEditorSession(document: store.document.textDocument)
        let host = try SearchHost(store: store, session: session, usesCachedNavigator: true)
        defer { host.close() }
        XCTAssertFalse(try host.visibleHeadingIDs().contains(.init(rawValue: "child")))
        let heading = OutlineTextEditorSelection(cursor: .init(blockID: .init(rawValue: "A"), offset: 0), segments: [])
        XCTAssertTrue(host.textView.commandDelegate?.textView(host.textView, toggleFoldIn: heading) ?? false)
        host.layout()
        XCTAssertTrue(try host.visibleHeadingIDs().contains(.init(rawValue: "child")))
        host.textView.undo(nil)
        host.layout()
        XCTAssertFalse(try host.visibleHeadingIDs().contains(.init(rawValue: "child")))
        try host.search("hit")
        XCTAssertTrue(try host.visibleHeadingIDs().contains(.init(rawValue: "child")))
        let selection = host.textView.currentSelection()
        try host.toggleHeadingDisclosure("A")
        XCTAssertFalse(try host.visibleHeadingIDs().contains(.init(rawValue: "child")))
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(session.editorScope, .document)
    }

    func testNavigatorFoldKeepsVisibleTextSelectionAndHeadingSelectionStillChangesScope() throws {
        let store = SearchDocumentStore()
        store.document.textDocument.setHeadingCollapsed(false, ids: [.init(rawValue: "A"), .init(rawValue: "B")])
        let session = OutlineEditorSession(document: store.document.textDocument)
        let host = try SearchHost(store: store, session: session, usesCachedNavigator: true)
        defer { host.close() }
        let bodyID = OutlineBlockID(rawValue: "b-body")
        let start = try XCTUnwrap(host.textView.projection.utf16Location(for: bodyID, offset: 1))
        host.textView.setSelectedRange(NSRange(location: start, length: 3))
        host.layout()
        let selection = host.textView.currentSelection()
        try host.toggleHeadingDisclosure("A")
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(session.selection, selection)
        XCTAssertEqual(session.editorScope, .document)

        let navigator = try host.navigator()
        navigator.selectedHeadingIDs = [.init(rawValue: "A")]
        navigator.selection = .headingSubtree(.init(rawValue: "A"))
        host.layout()
        XCTAssertEqual(session.editorScope, .headingSubtree(.init(rawValue: "A")))
        XCTAssertEqual(session.navigatorSelectionIDs, [.init(rawValue: "A")])
        XCTAssertEqual(host.textView.currentCursor()?.blockID.rawValue, "A")
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id == bodyID })
    }

    func testNavigatorFoldRestoresHiddenTextSelectionAndIMEUsesOriginalRange() throws {
        let store = SearchDocumentStore()
        store.document.textDocument.setHeadingCollapsed(false, ids: [.init(rawValue: "A")])
        let session = OutlineEditorSession(document: store.document.textDocument)
        let host = try SearchHost(store: store, session: session, usesCachedNavigator: true)
        defer { host.close() }
        let bodyID = OutlineBlockID(rawValue: "a-body")
        let start = try XCTUnwrap(host.textView.projection.utf16Location(for: bodyID, offset: 0))
        host.textView.setSelectedRange(NSRange(location: start, length: 3))
        host.layout()
        let selection = host.textView.currentSelection()
        try host.toggleHeadingDisclosure("A")
        XCTAssertEqual(host.textView.currentSelection(), selection)
        try host.toggleHeadingDisclosure("A")
        XCTAssertEqual(host.textView.currentSelection(), selection)
        try host.toggleHeadingDisclosure("A")
        host.textView.setMarkedText("入力", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: host.textView.selectedRange())
        XCTAssertTrue(host.textView.hasMarkedText())
        host.textView.insertText("入力", replacementRange: NSRange(location: NSNotFound, length: 0))
        host.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first { $0.id == bodyID }?.text, "入力 in A")
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "A")
    }

    func testEditorSessionAndUndoSurviveViewRecreation() throws {
        let store = SearchDocumentStore()
        store.document = OutlineMarkdownDocument(textDocument: .init(blocks: [.init(kind: .body, level: 0, text: "")]))
        let session = OutlineEditorSession(document: store.document.textDocument)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let first = try SearchHost(store: store, session: session, documentUndoManager: manager)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("one", forType: .string)
        manager.beginUndoGrouping()
        XCTAssertTrue(first.textView.commandDelegate?.textView(first.textView, performClipboard: .paste,
            selectedRange: NSRange(location: 0, length: 0), pasteboard: board) ?? false)
        manager.endUndoGrouping()
        first.layout()
        first.close()
        let second = try SearchHost(store: store, session: session, documentUndoManager: manager)
        defer { second.close(); session.undoCoordinator.clearSession() }
        board.setString("two", forType: .string)
        manager.beginUndoGrouping()
        XCTAssertTrue(second.textView.commandDelegate?.textView(second.textView, performClipboard: .paste,
            selectedRange: NSRange(location: 3, length: 0), pasteboard: board) ?? false)
        manager.endUndoGrouping()
        second.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "onetwo")
        manager.undo(); second.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "one")
        manager.undo(); second.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "")
        manager.redo(); second.layout()
        XCTAssertEqual(store.document.textDocument.blocks.first?.text, "one")
    }

    func testExternalPasteKeepsOutlineMarkersLiteralAndUndoable() throws {
        for structured in [false, true] {
            let host = try SearchHost()
            defer { host.close() }
            let body = OutlineTextBlock(kind: .body, level: 0, text: "")
            host.store.document = OutlineMarkdownDocument(textDocument: OutlineTextDocument(blocks: [body]))
            host.layout()
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let text = "#Title\n\t\tChild\n＃文字"
            pasteboard.setString(text, forType: .string)
            if structured {
                // A non-supported app payload must fall back to literal text.
                pasteboard.setString("com.roboc.outline.version=999\n#Wrong", forType:
                    NSPasteboard.PasteboardType("com.roboc.apple.roboc-outline.structured-text"))
            }
            host.undoManager.removeAllActions()
            XCTAssertTrue(host.textView.commandDelegate?.textView(host.textView, performClipboard: .paste,
                selectedRange: NSRange(location: 0, length: 0), pasteboard: pasteboard) ?? false)
            host.layout()
            XCTAssertEqual(host.store.document.textDocument.blocks.map(\.text), ["#Title", "\t\tChild", "＃文字"])
            XCTAssertTrue(host.store.document.textDocument.blocks.allSatisfy { $0.kind == .body && $0.bodyDisplayIndent == 0 })
            let pasted = host.store.document
            host.undoManager.undo()
            host.layout()
            XCTAssertEqual(host.store.document.textDocument.blocks, [body])
            host.undoManager.redo()
            host.layout()
            XCTAssertEqual(host.store.document, pasted)
        }
    }

    func testAppStructuredClipboardStillRestoresHeadings() throws {
        let host = try SearchHost()
        defer { host.close() }
        host.store.document = OutlineMarkdownDocument(textDocument: .empty)
        host.layout()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Title\nChild", forType: .string)
        pasteboard.setString("#Title\n#\tChild", forType:
            NSPasteboard.PasteboardType("com.roboc.apple.roboc-outline.structured-text"))
        XCTAssertTrue(host.textView.commandDelegate?.textView(host.textView, performClipboard: .paste,
            selectedRange: NSRange(location: 0, length: 0), pasteboard: pasteboard) ?? false)
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks.map(\.kind), [.heading, .heading])
        XCTAssertEqual(host.store.document.textDocument.blocks.map(\.level), [0, 1])
    }

    func testSearchMenuShortcutAndSearchBarPresentation() throws {
        let host = try SearchHost(showWindow: true)
        defer { host.close() }
        XCTAssertTrue(host.control.field.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.control.button.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.control.doneButton.isHiddenOrHasHiddenAncestor)
        let scroll = try XCTUnwrap(host.textView.enclosingScrollView)
        let initialHeight = scroll.frame.height
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == String(localized: "Search") }?.submenu)
        let item = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Search") })
        XCTAssertEqual(item.keyEquivalent, "f")
        XCTAssertEqual(item.keyEquivalentModifierMask, .command)
        // The hosted unit-test app has no active key scene. Exercise the shared
        // ContentView action through the body shortcut after checking the menu.
        try host.pressCommandF()
        XCTAssertFalse(host.control.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
        XCTAssertEqual(scroll.frame.height, initialHeight - 44, accuracy: 0.5)
        XCTAssertFalse(host.control.button.isEnabled)
        XCTAssertTrue(host.control.doneButton.isEnabled)
        host.control.doneButton.performClick(nil)
        host.layout()
        XCTAssertTrue(host.control.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertEqual(scroll.frame.height, initialHeight, accuracy: 0.5)
        try host.pressCommandF()
        XCTAssertFalse(host.control.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
    }

    func testDonePreservesResultWhenBodyHasFocusAndClearsSearchUndo() throws {
        let host = try SearchHost(prefixCount: 300)
        defer { host.close() }
        try host.pressCommandF()
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        editor.insertText("hit", replacementRange: editor.selectedRange())
        host.layout()
        try host.submitReturn()
        let selection = host.textView.currentSelection()
        let rows = host.textView.visibleRows
        let document = host.store.document.textDocument
        host.window.makeFirstResponder(host.textView)
        host.layout()
        host.control.doneButton.performClick(nil)
        host.layout()
        XCTAssertTrue(host.control.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
        XCTAssertEqual(host.store.document.textDocument, document)
        XCTAssertFalse(host.undoManager.canUndo)
        try host.pressCommandF()
        let reopenedEditor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        XCTAssertEqual(reopenedEditor.string, "")
        XCTAssertFalse(reopenedEditor.undoManager?.canUndo ?? true)
        XCTAssertEqual(host.textView.currentSelection(), selection)
    }

    func testDoneClosesSearchDuringMarkedTextWithoutChangingBody() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        let selection = host.textView.currentSelection()
        let rows = host.textView.visibleRows
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        editor.setMarkedText("検索", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        host.control.doneButton.performClick(nil)
        host.layout()
        XCTAssertTrue(host.control.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
        XCTAssertFalse(host.undoManager.canUndo)
    }

    func testNewWindowStartsInBodyAndAcceptsTyping() throws {
        let host = try SearchHost(showWindow: true)
        defer { host.close() }
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertTrue(host.control.isHiddenOrHasHiddenAncestor)
        let editor = try XCTUnwrap(host.window.firstResponder as? OutlineCommandTextView)
        let cursor = try XCTUnwrap(editor.currentCursor())
        let block = try XCTUnwrap(host.store.document.textDocument.blocks.first { $0.id == cursor.blockID })
        let expectedText = String(block.text.prefix(cursor.offset)) + "typed " + block.text.dropFirst(cursor.offset)
        editor.insertText("typed ", replacementRange: editor.selectedRange())
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks.first { $0.id == cursor.blockID }?.text, expectedText)
        XCTAssertEqual(host.control.field.stringValue, "")
        try host.pressCommandF()
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
        try host.pressEscape()
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertTrue(host.control.isHiddenOrHasHiddenAncestor)
    }

    func testReturningToWindowPreservesSearchFocus() throws {
        let first = try SearchHost(showWindow: true)
        defer { first.close() }
        XCTAssertTrue(first.window.firstResponder === first.textView)
        try first.pressCommandF()
        first.changeQuery("hit")
        let searchEditor = try XCTUnwrap(first.control.field.currentEditor())
        let second = try SearchHost(showWindow: true)
        defer { second.close() }
        XCTAssertTrue(second.window.firstResponder === second.textView)
        first.window.makeKeyAndOrderFront(nil)
        first.layout()
        first.window.setContentSize(NSSize(width: 750, height: 450))
        first.layout()
        XCTAssertTrue(first.window.firstResponder === searchEditor)
        XCTAssertEqual(searchEditor.string, "hit")
    }

    func testCommandFFocusesSearchPreservingQuerySelectionAndDisplay() throws {
        let host = try SearchHost(prefixCount: 300)
        defer { host.close() }
        try host.search("hit")
        host.window.makeFirstResponder(host.textView)
        host.layout()
        let selection = host.textView.currentSelection()
        let rows = host.textView.visibleRows
        let document = host.store.document.textDocument
        let scroll = try XCTUnwrap(host.textView.enclosingScrollView)
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y -= 60
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        host.layout()
        let origin = clip.bounds.origin

        try host.pressCommandF()

        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        XCTAssertTrue(host.window.firstResponder === editor)
        XCTAssertEqual(editor.string, "hit")
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
        XCTAssertEqual(clip.bounds.origin.x, origin.x, accuracy: 0.5)
        XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 0.5)
        XCTAssertEqual(host.store.document.textDocument, document)
        XCTAssertFalse(host.undoManager.canUndo)
        try host.submitReturn()
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "b-body")
        try host.pressEscape()
        XCTAssertTrue(host.window.firstResponder === host.textView)
        try host.pressCommandF()
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
        XCTAssertEqual(host.control.field.currentEditor()?.string, "")
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "b-body")
    }

    func testCommandFFocusesOnlyItsWindowAndAcceptsTypingFromCaret() throws {
        let first = try SearchHost(width: 560)
        let second = try SearchHost()
        defer { first.close(); second.close() }
        first.textView.setSelectedRange(NSRange(location: 0, length: 0))
        first.layout()
        let selection = first.textView.currentSelection()

        try first.pressCommandF()

        XCTAssertEqual(first.textView.currentSelection(), selection)
        XCTAssertTrue(second.window.firstResponder === second.textView)
        let editor = try XCTUnwrap(first.window.firstResponder as? OutlineSearchFieldEditor)
        editor.insertText("hit", replacementRange: editor.selectedRange())
        first.layout()
        XCTAssertEqual(first.textView.currentSelection(), selection)
        try first.submitReturn()
        XCTAssertEqual(first.textView.currentSelection().searchStart?.blockID.rawValue, "a-body")
        XCTAssertFalse(second.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
    }

    func testCommandFDoesNotInterceptOtherModifiersOrUnfocusedOrMarkedEditor() throws {
        let host = try SearchHost()
        defer { host.close() }
        for modifiers: NSEvent.ModifierFlags in [[.command, .shift], [.command, .option], [.control], []] {
            _ = host.textView.performKeyEquivalent(with: try host.commandFEvent(modifiers: modifiers))
            host.layout()
            XCTAssertTrue(host.window.firstResponder === host.textView)
        }
        host.openSearch()
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        editor.string = "query"
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        _ = host.textView.performKeyEquivalent(with: try host.commandFEvent())
        host.layout()
        XCTAssertTrue(host.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        host.window.makeFirstResponder(host.textView)
        host.textView.setMarkedText("検索", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: host.textView.selectedRange())
        XCTAssertTrue(host.textView.hasMarkedText())
        _ = host.textView.performKeyEquivalent(with: try host.commandFEvent())
        host.layout()
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertTrue(host.textView.hasMarkedText())
        host.textView.unmarkText()
        host.layout()
        // Keep the keyDown fallback consistent with the window key-equivalent path.
        host.textView.keyDown(with: try host.commandFEvent())
        host.layout()
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
    }

    func testEscapeEndsSearchPreservingDisplayAndAllowsEditingTheResult() throws {
        let host = try SearchHost(prefixCount: 300)
        defer { host.close() }
        try host.search("hit")
        let selection = host.textView.currentSelection()
        let rows = host.textView.visibleRows
        let document = host.store.document.textDocument
        let scroll = try XCTUnwrap(host.textView.enclosingScrollView)
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y -= 60
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        host.layout()
        let origin = clip.bounds.origin

        try host.pressEscape()

        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertEqual(host.control.field.stringValue, "")
        XCTAssertFalse(host.control.button.isEnabled)
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
        XCTAssertEqual(clip.bounds.origin.x, origin.x, accuracy: 0.5)
        XCTAssertEqual(clip.bounds.origin.y, origin.y, accuracy: 0.5)
        XCTAssertEqual(host.store.document.textDocument, document)
        XCTAssertFalse(host.undoManager.canUndo)

        let focusedEditor = try XCTUnwrap(host.window.firstResponder as? OutlineCommandTextView)
        focusedEditor.insertText("edited", replacementRange: focusedEditor.selectedRange())
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks.first { $0.id.rawValue == "a-body" }?.text, "edited in A")
        host.undoManager.undo()
        host.layout()
        XCTAssertEqual(host.store.document.textDocument, document)
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
    }

    func testEscapeAfterNoMatchClearsStatusAndRestartsAtCurrentResult() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        let selection = host.textView.currentSelection()
        try host.search("missing")
        XCTAssertFalse(host.control.message.stringValue.isEmpty)
        try host.pressEscape()
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertTrue(host.control.message.stringValue.isEmpty)
        XCTAssertEqual(host.textView.currentSelection(), selection)

        // Escape also works when the search field is already empty.
        host.openSearch()
        try host.submitReturn()
        XCTAssertEqual(host.textView.currentSelection(), selection)
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        try host.pressEscape()
        XCTAssertTrue(host.window.firstResponder === host.textView)
        XCTAssertEqual(host.textView.currentSelection(), selection)
        try host.search("hit")
        XCTAssertEqual(host.textView.currentSelection(), selection)
        try host.submitReturn()
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "b-body")
    }

    func testEscapeDuringMarkedTextDoesNotEndSearch() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        editor.setMarkedText("検索", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(host.control.control(host.control.field, textView: editor,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        host.layout()
        XCTAssertTrue(host.window.firstResponder === editor)
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        editor.unmarkText()
        try host.pressEscape()
        XCTAssertTrue(host.window.firstResponder === host.textView)
    }

    func testSearchRevealsSelectionAndKeepsFieldFocusAcrossReturnAndButton() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "a-body")
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "b-body" })
        let saved = host.store.document
        try host.submitReturn()
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "b-body")
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(host.store.document.textDocument, saved.textDocument)
        XCTAssertFalse(host.undoManager.canUndo)
        let range = host.textView.selectedRange()
        XCTAssertEqual((host.textView.string as NSString).substring(with: range), "hit")
        let rect = host.textView.firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        let clip = try XCTUnwrap(host.textView.enclosingScrollView?.contentView)
        let local = clip.convert(host.window.convertFromScreen(rect), from: nil)
        XCTAssertTrue(clip.bounds.intersects(local))
    }

    func testMissingResultPreservesSelectionAndClearRestoresAncestor() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        let selection = host.textView.selectedRange()
        let rows = host.textView.visibleRows
        try host.search("missing")
        XCTAssertEqual(host.textView.selectedRange(), selection)
        XCTAssertEqual(host.textView.visibleRows, rows)
        XCTAssertFalse(host.control.message.stringValue.isEmpty)
        host.changeQuery("")
        XCTAssertEqual(host.textView.currentCursor()?.blockID.rawValue, "A")
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertFalse(host.control.button.isEnabled)
    }

    func testCopyThenDeleteWholeHeadingHitKeepsHiddenChildAndUndoRestoresFragment() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("B")
        let pasteboard = NSPasteboard(name: .init("OutlineSearchTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(host.textView.commandDelegate?.textView(host.textView, performClipboard: .copy,
            selectedRange: host.textView.selectedRange(), pasteboard: pasteboard) ?? false)
        XCTAssertEqual(pasteboard.string(forType: .string), "B")
        host.window.makeFirstResponder(host.textView)
        host.textView.deleteBackward(nil)
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks.last?.text, "hit in B")
        XCTAssertEqual(host.store.document.textDocument.blocks.first { $0.id.rawValue == "B" }?.text, "")
        host.undoManager.undo()
        host.layout()
        XCTAssertTrue(host.textView.currentSelection().preservesTextFragments)
        XCTAssertEqual(host.store.document.textDocument.blocks.first { $0.id.rawValue == "B" }?.text, "B")
    }

    func testEditInsideRevealUndoRedoRetainsVisibilityWithoutSavingReveal() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        host.window.makeFirstResponder(host.textView)
        host.textView.insertText("edited", replacementRange: host.textView.selectedRange())
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks[1].text, "edited in A")
        XCTAssertTrue(host.store.document.textDocument.persistedCollapsedHeadingIDs.contains(.init(rawValue: "A")))
        host.undoManager.undo()
        host.layout()
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "a-body")
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(host.store.document.textDocument.blocks[1].text, "hit in A")
        host.undoManager.redo()
        host.layout()
        XCTAssertEqual(host.store.document.textDocument.blocks[1].text, "edited in A")
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
    }

    func testManualFoldUsesDisplayedStateAndUndoRestoresReveal() throws {
        let host = try SearchHost()
        defer { host.close() }
        try host.search("hit")
        host.window.makeFirstResponder(host.textView)
        XCTAssertTrue(host.textView.commandDelegate?.textView(host.textView,
            toggleFoldIn: host.textView.currentSelection()) ?? false)
        host.layout()
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(host.textView.currentCursor()?.blockID.rawValue, "A")
        host.undoManager.undo()
        host.layout()
        XCTAssertTrue(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "a-body")
    }

    func testSearchFieldUndoIsSeparateAndMultilinePasteIsNotTransformed() throws {
        let host = try SearchHost()
        defer { host.close() }
        host.openSearch()
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? OutlineSearchFieldEditor)
        editor.insertText("hit", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        host.layout()
        XCTAssertTrue(editor.undoManager !== host.undoManager)
        XCTAssertTrue(editor.undoManager?.canUndo ?? false)
        XCTAssertFalse(host.undoManager.canUndo)
        editor.undoManager?.undo()
        host.layout()
        XCTAssertEqual(host.control.field.stringValue, "")
        // The field editor insertion used by paste must retain actual line breaks.
        editor.insertText("a\nb", replacementRange: editor.selectedRange())
        host.layout()
        XCTAssertEqual(editor.string, "a\nb")
        host.control.button.performClick(nil)
        host.layout()
        XCTAssertFalse(host.control.message.stringValue.isEmpty)
        XCTAssertFalse(host.undoManager.canUndo)
    }

    func testDistantResultScrollsIntoViewWithoutFocusingBody() throws {
        let host = try SearchHost(prefixCount: 300)
        defer { host.close() }
        try host.search("hit")
        let clip = try XCTUnwrap(host.textView.enclosingScrollView?.contentView)
        XCTAssertGreaterThan(clip.bounds.minY, 500)
        let range = host.textView.selectedRange()
        let rect = host.textView.firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        let local = clip.convert(host.window.convertFromScreen(rect), from: nil)
        XCTAssertTrue(clip.bounds.intersects(local))
        XCTAssertTrue(host.window.firstResponder === host.control.field.currentEditor())
    }

    func testMarkedTextDoesNotSearchUntilCommitted() throws {
        let host = try SearchHost()
        defer { host.close() }
        host.openSearch()
        let editor = try XCTUnwrap(host.control.field.currentEditor() as? NSTextView)
        editor.setMarkedText("hit", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        _ = host.control.field.sendAction(host.control.field.action!, to: host.control.field.target)
        host.layout()
        XCTAssertFalse(host.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        editor.unmarkText()
        editor.didChangeText()
        try host.submitReturn()
        XCTAssertEqual(host.textView.currentSelection().searchStart?.blockID.rawValue, "a-body")
    }

    func testMinimumWidthAndIndependentWindows() throws {
        let first = try SearchHost(width: 560)
        let second = try SearchHost()
        defer { first.close(); second.close() }
        try first.search("hit")
        XCTAssertEqual(second.control.field.stringValue, "")
        XCTAssertFalse(second.textView.visibleRows.contains { $0.id.rawValue == "a-body" })
        XCTAssertGreaterThanOrEqual(first.control.field.frame.width, 100)
        XCTAssertGreaterThan(first.control.button.frame.width, 0)
        XCTAssertLessThanOrEqual(first.control.button.frame.maxX, first.control.bounds.width + 1)
        XCTAssertGreaterThan(first.control.doneButton.frame.width, 0)
        XCTAssertGreaterThan(first.control.doneButton.frame.minX, first.control.button.frame.maxX)
        XCTAssertLessThanOrEqual(first.control.doneButton.frame.maxX, first.control.bounds.width + 1)
        XCTAssertTrue(second.control.isHiddenOrHasHiddenAncestor)
    }
}

@MainActor
private final class SearchDocumentStore: ObservableObject {
    @Published var document: OutlineMarkdownDocument
    init(prefixCount: Int = 0) {
        let prefix = (0..<prefixCount).map { OutlineTextBlock(kind: .body, level: 0, text: "prefix \($0)") }
        var value = OutlineTextDocument(blocks: prefix + [
            OutlineTextBlock(id: .init(rawValue: "A"), kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: .init(rawValue: "a-body"), kind: .body, level: 1, text: "hit in A"),
            OutlineTextBlock(id: .init(rawValue: "B"), kind: .heading, level: 0, text: "B"),
            OutlineTextBlock(id: .init(rawValue: "b-body"), kind: .body, level: 1, text: "hit in B")
        ])
        value.setHeadingCollapsed(true, ids: [.init(rawValue: "A"), .init(rawValue: "B")])
        document = OutlineMarkdownDocument(textDocument: value)
    }
}

@MainActor
private struct SearchRoot: View {
    @ObservedObject var store: SearchDocumentStore
    var settings: OutlineEditorFontSettings
    var session: OutlineEditorSession?
    var documentUndoManager: UndoManager?
    var viewCache: OutlineEditorViewCache?
    var body: some View {
        ContentView(document: $store.document, session: session,
            usesNativeNavigation: viewCache == nil, viewCache: viewCache)
            .environment(\.outlineDocumentUndoManager, documentUndoManager)
            .environmentObject(settings)
    }
}

@MainActor
private final class SearchHost {
    let store: SearchDocumentStore
    let documentUndoManager: UndoManager?
    var undoManager: UndoManager { documentUndoManager ?? window.undoManager! }
    let window: NSWindow
    let hosting: NSHostingView<SearchRoot>
    var textView: OutlineCommandTextView!
    var control: OutlineSearchControl!
    let viewCache: OutlineEditorViewCache?
    private let defaultsName = "OutlineSearchTests.\(UUID().uuidString)"

    init(width: CGFloat = 900, prefixCount: Int = 0, showWindow: Bool = false,
         store suppliedStore: SearchDocumentStore? = nil, session: OutlineEditorSession? = nil,
         documentUndoManager: UndoManager? = nil, usesCachedNavigator: Bool = false) throws {
        store = suppliedStore ?? SearchDocumentStore(prefixCount: prefixCount)
        self.documentUndoManager = documentUndoManager
        viewCache = usesCachedNavigator ? OutlineEditorViewCache() : nil
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let settings = OutlineEditorFontSettings(defaults: defaults)
        hosting = NSHostingView(rootView: SearchRoot(store: store, settings: settings, session: session,
            documentUndoManager: documentUndoManager, viewCache: viewCache))
        window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: width, height: 400),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "OutlineSearchTests")
        window.contentView = hosting
        layout()
        layout()
        textView = try XCTUnwrap(findNativeView(OutlineCommandTextView.self, in: hosting))
        var root: NSView = hosting
        while let parent = root.superview { root = parent }
        control = findNativeView(OutlineSearchControl.self, in: root)
        control = try XCTUnwrap(control)
        XCTAssertTrue(control.window === window)
        XCTAssertTrue(control.isHiddenOrHasHiddenAncestor)
        if showWindow {
            // Exercise AppKit's initial responder selection without forcing body focus.
            window.makeKeyAndOrderFront(nil)
        } else {
            window.makeFirstResponder(textView)
        }
        layout()
    }

    func layout() {
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    }

    func navigator() throws -> HeadingNavigatorView {
        let session = try XCTUnwrap(hosting.rootView.session)
        return try XCTUnwrap(viewCache?.entry(for: session).navigatorView).rootView
    }

    func visibleHeadingIDs() throws -> [OutlineBlockID] {
        let navigator = try navigator()
        return HeadingNavigatorVisibleRow.rows(from: HeadingNavigatorNode.tree(from: navigator.document.blocks),
            collapsedIDs: navigator.collapsedHeadingIDs).map(\.id)
    }

    func toggleHeadingDisclosure(_ id: String) throws {
        let navigator = try navigator()
        let blockID = OutlineBlockID(rawValue: id)
        // Invoke the same callback as the disclosure button, on the hosted navigator.
        navigator.onSetHeadingCollapsed(blockID, !navigator.collapsedHeadingIDs.contains(blockID))
        layout()
        layout()
    }

    func openSearch() {
        if control.isHiddenOrHasHiddenAncestor {
            textView.onFocusSearch?()
            layout()
        }
        window.makeFirstResponder(control.field)
        layout()
    }

    func changeQuery(_ value: String) {
        openSearch()
        if let editor = control.field.currentEditor() as? NSTextView {
            editor.string = value
            editor.didChangeText()
        } else { control.field.stringValue = value; control.onQueryChange(value) }
        layout()
    }

    func search(_ query: String) throws {
        changeQuery(query)
        control.button.performClick(nil)
        layout()
    }

    func submitReturn() throws {
        let editor = try XCTUnwrap(control.field.currentEditor() as? NSTextView)
        editor.insertNewline(nil)
        layout()
    }

    func pressEscape() throws {
        let editor = try XCTUnwrap(control.field.currentEditor() as? NSTextView)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        editor.keyDown(with: event)
        layout()
    }

    func commandFEvent(modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
    }

    func pressCommandF() throws {
        XCTAssertTrue(window.performKeyEquivalent(with: try commandFEvent()))
        layout()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }
}

@MainActor
private func findNativeView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { findNativeView(type, in: $0) }.first
}
