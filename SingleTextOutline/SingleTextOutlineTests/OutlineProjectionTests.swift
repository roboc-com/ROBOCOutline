import AppKit
import SwiftUI
import XCTest
@testable import SingleTextOutline

final class OutlineProjectionTests: XCTestCase {
    func testHeadingNavigatorKeepsHeadingChildrenAndSupportsBodyOnlyFolds() {
        let document = OutlineTextDocument(blocks: [
            .init(id: .init(rawValue: "parent"), kind: .heading, level: 0, text: "Parent"),
            .init(kind: .body, level: 0, text: "Outdented body"),
            .init(id: .init(rawValue: "child"), kind: .heading, level: 1, text: "Child"),
            .init(kind: .body, level: 2, text: "Child body")
        ])
        let tree = HeadingNavigatorNode.tree(from: document.blocks)
        let open = HeadingNavigatorVisibleRow.rows(from: tree, collapsedIDs: [])
        XCTAssertEqual(open.map(\.id.rawValue), ["parent", "child"])
        XCTAssertTrue(open[1].hasChildren)
        XCTAssertTrue(open[1].isExpanded)
        let closed = HeadingNavigatorVisibleRow.rows(from: tree, collapsedIDs: [.init(rawValue: "child")])
        XCTAssertEqual(closed.map(\.id), open.map(\.id))
        XCTAssertFalse(closed[1].isExpanded)
    }

    func testHeadingNavigatorClipFollowsHorizontalOffsetOnly() {
        let contentBounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let viewport = CGRect(x: 0, y: 0, width: 193, height: 233)
        for origin in [CGPoint.zero, CGPoint(x: -120, y: -300), CGPoint(x: 10, y: 15)] {
            let clip = HeadingNavigatorContentClip(viewport: viewport, contentOrigin: origin)
                .path(in: contentBounds).boundingRect
            XCTAssertEqual(clip.minX + origin.x, viewport.minX)
            XCTAssertEqual(clip.maxX + origin.x, viewport.maxX)
            XCTAssertEqual(clip.height, contentBounds.height)
        }

        let normalClip = HeadingNavigatorContentClip(viewport: nil, contentOrigin: CGPoint(x: -120, y: 0))
            .path(in: contentBounds).boundingRect
        XCTAssertEqual(normalClip, contentBounds)
    }

    @MainActor
    func testHeadingNavigatorViewportKeepsScrollerSeparateAndContentReachable() throws {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 210, height: 250))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 800))

        for style in [NSScroller.Style.legacy, .overlay] {
            scrollView.scrollerStyle = style
            scrollView.tile()
            let scroller = try XCTUnwrap(scrollView.verticalScroller)
            let viewport = HeadingNavigatorContentClip.viewport(in: scrollView)
            XCTAssertLessThanOrEqual(viewport.frame.maxX, scroller.frame.minX)
            let nativeClip = scrollView.contentView.frame
            let rowWidth: CGFloat = 400
            let documentWidth = rowWidth + viewport.leadingScrollPadding + viewport.trailingScrollPadding
            scrollView.documentView?.setFrameSize(NSSize(width: documentWidth, height: 800))
            var proposedBounds = scrollView.contentView.bounds
            proposedBounds.origin.x = documentWidth
            let maximumOffset = scrollView.contentView.constrainBoundsRect(proposedBounds).minX
            let visibleRowEnd = viewport.leadingScrollPadding + rowWidth - maximumOffset
            XCTAssertEqual(visibleRowEnd, viewport.frame.maxX, accuracy: 0.01)
            if style == .legacy {
                XCTAssertEqual(viewport.frame, nativeClip)
                XCTAssertEqual(viewport.trailingScrollPadding, 0)
            }
        }

        scrollView.hasVerticalScroller = false
        scrollView.tile()
        let viewport = HeadingNavigatorContentClip.viewport(in: scrollView)
        XCTAssertEqual(viewport.frame, scrollView.contentView.frame)
        XCTAssertEqual(viewport.trailingScrollPadding, 0)
    }

    @MainActor
    func testHeadingNavigatorRestoresNormalWidthAfterHorizontalScrolling() throws {
        let document = OutlineTextDocument(blocks: (0..<18).map { index in
            OutlineTextBlock(kind: .heading, level: index < 5 ? index : 0, text: "Heading \(index)")
        })
        let navigator = HeadingNavigatorView(
            document: document,
            selection: .constant(.document),
            selectedHeadingIDs: .constant([]),
            canMoveHeadings: { _, _ in false },
            onMoveHeadings: { _, _ in false }
        )
        let hosting = NSHostingView(rootView: navigator)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 250),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = hosting
        defer { window.contentView = nil }

        func layout() {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView { return scrollView }
            return view.subviews.lazy.compactMap { findScrollView(in: $0) }.first
        }
        layout()
        let scrollView = try XCTUnwrap(findScrollView(in: hosting))
        scrollView.scrollerStyle = .overlay
        layout()
        let normalDocumentWidth = try XCTUnwrap(scrollView.documentView).frame.width
        XCTAssertFalse(scrollView.hasHorizontalScroller)

        window.setContentSize(NSSize(width: 210, height: 250))
        layout()
        XCTAssertTrue(scrollView.hasHorizontalScroller)
        let viewport = HeadingNavigatorContentClip.viewport(in: scrollView)
        let documentView = try XCTUnwrap(scrollView.documentView)
        XCTAssertGreaterThan(documentView.frame.width, scrollView.contentView.bounds.width)
        XCTAssertGreaterThan(viewport.trailingScrollPadding, 0)
        let maxOffset = documentView.frame.width - scrollView.contentView.bounds.width
        scrollView.contentView.scroll(to: NSPoint(x: maxOffset, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layout()
        XCTAssertEqual(scrollView.contentView.bounds.minX, maxOffset, accuracy: 0.01)

        window.setContentSize(NSSize(width: 360, height: 250))
        layout()
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertEqual(scrollView.contentView.bounds.minX, 0)
        XCTAssertEqual(try XCTUnwrap(scrollView.documentView).frame.width, normalDocumentWidth)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertTrue(findScrollView(in: hosting) === scrollView)
    }

    @MainActor
    func testHeadingNavigatorDoesNotDoubleReserveFullSizeWindowScrollerInsets() throws {
        func navigator(depth: Int) -> some View {
            let document = OutlineTextDocument(blocks: (0..<20).map { index in
                OutlineTextBlock(kind: .heading, level: index < depth ? index : 0, text: "Heading \(index)")
            })
            return NavigationSplitView {
                HeadingNavigatorView(
                    document: document,
                    selection: .constant(.document),
                    selectedHeadingIDs: .constant([]),
                    canMoveHeadings: { _, _ in false },
                    onMoveHeadings: { _, _ in false }
                )
            } detail: {
                Text("Detail")
            }
        }
        let hosting = NSHostingView(rootView: navigator(depth: 3))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 300),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.toolbar = NSToolbar(identifier: "HeadingNavigatorTests")
        window.contentView = hosting
        defer { window.contentView = nil }

        func layout() {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView { return scrollView }
            return view.subviews.lazy.compactMap { findScrollView(in: $0) }.first
        }
        layout()
        let scrollView = try XCTUnwrap(findScrollView(in: hosting))
        scrollView.scrollerStyle = .legacy
        layout()
        let normalDocumentWidth = try XCTUnwrap(scrollView.documentView).frame.width
        XCTAssertFalse(scrollView.hasHorizontalScroller)

        hosting.rootView = navigator(depth: 9)
        layout()
        // This fixture's deepest row requires 302 pt, regardless of scroller style.
        let rowWidth: CGFloat = 302
        for style in [NSScroller.Style.legacy, .overlay, .legacy] {
            scrollView.scrollerStyle = style
            scrollView.tile()
            layout()
            XCTAssertTrue(scrollView.hasHorizontalScroller)
            let clipView = scrollView.contentView
            let documentView = try XCTUnwrap(scrollView.documentView)
            let scroller = try XCTUnwrap(scrollView.verticalScroller)
            let viewport = HeadingNavigatorContentClip.viewport(in: scrollView)
            // A full-size content view can extend under legacy scrollers
            // without reserving a right inset. Only the already reserved space
            // must be subtracted; scroller style alone cannot determine it.
            let overlap = max(0, clipView.frame.maxX - scroller.frame.minX)
            let missingRightInset = max(0, overlap - clipView.contentInsets.right)
            XCTAssertEqual(viewport.trailingScrollPadding, missingRightInset, accuracy: 0.01)
            XCTAssertEqual(documentView.frame.width, rowWidth + missingRightInset, accuracy: 0.01)

            // Use AppKit's actual limit, which includes the clip view's insets.
            // documentWidth - clipWidth alone misses the reported regression.
            var proposedBounds = clipView.bounds
            proposedBounds.origin.x = documentView.frame.maxX
            clipView.scroll(to: clipView.constrainBoundsRect(proposedBounds).origin)
            scrollView.reflectScrolledClipView(clipView)
            layout()
            let visibleRowEnd = documentView.convert(NSPoint(x: rowWidth, y: 0), to: scrollView).x
            XCTAssertEqual(visibleRowEnd, scroller.frame.minX, accuracy: 0.01)
            XCTAssertEqual(viewport.frame.maxX, scroller.frame.minX, accuracy: 0.01)
        }

        hosting.rootView = navigator(depth: 3)
        layout()
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertEqual(scrollView.contentView.bounds.minX, 0)
        XCTAssertEqual(try XCTUnwrap(scrollView.documentView).frame.width, normalDocumentWidth)
        XCTAssertTrue(findScrollView(in: hosting) === scrollView)
    }

    func testOutlineEditorFontPrefersOsakaMonoAndFallsBackToMonospacedSystemFont() {
        let size: CGFloat = 17
        let font = OutlineEditorFont.font(ofSize: size)

        XCTAssertEqual(font.pointSize, size)
        XCTAssertTrue(font.isFixedPitch)
        if NSFont(name: OutlineEditorFont.preferredFontName, size: size) != nil {
            XCTAssertEqual(font.fontName, OutlineEditorFont.preferredFontName)
        } else {
            XCTAssertEqual(
                font.fontName,
                NSFont.monospacedSystemFont(ofSize: size, weight: .regular).fontName
            )
        }
    }

    @MainActor
    func testOutlineEditorFontSettingsPersistAppliedFont() throws {
        let suiteName = "OutlineEditorFontSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = OutlineEditorFontSettings(defaults: defaults)
        let font = NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)

        settings.apply(font)

        XCTAssertEqual(settings.fontName, font.fontName)
        XCTAssertEqual(settings.fontSize, 18)
        XCTAssertEqual(
            defaults.string(forKey: OutlineEditorFontSettings.fontNameDefaultsKey),
            font.fontName
        )
        XCTAssertEqual(
            defaults.double(forKey: OutlineEditorFontSettings.fontSizeDefaultsKey),
            18
        )
    }

    func testProjectionResolvesUTF16LocationToBlockOffset() {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A😀B"),
            OutlineTextBlock(id: secondID, kind: .body, level: 0, text: "Next")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)

        XCTAssertEqual(projection.string, "A😀B\nNext")
        XCTAssertEqual(projection.utf16Location(for: firstID, offset: 2), 3)
        XCTAssertEqual(projection.resolvedLocation(atUTF16Location: 3), OutlineTextViewResolvedLocation(
            blockID: firstID,
            rowIndex: 0,
            offset: 2
        ))
        XCTAssertEqual(projection.resolvedLocation(atUTF16Location: 5), OutlineTextViewResolvedLocation(
            blockID: secondID,
            rowIndex: 1,
            offset: 0
        ))
    }

    func testProjectionResolvesNearEndOfLargeDocumentWithIndexedLookup() throws {
        let blockCount = 20_000
        let document = OutlineTextDocument(blocks: (0..<blockCount).map { index in
            OutlineTextBlock(
                id: OutlineBlockID(rawValue: "row-\(index)"),
                kind: .body,
                level: 0,
                text: "Row \(index) 😀"
            )
        })
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let lastID = try XCTUnwrap(document.blocks.last?.id)
        let location = try XCTUnwrap(projection.utf16Location(for: lastID, offset: 4))

        XCTAssertEqual(projection.utf16Count, projection.string.utf16.count)
        XCTAssertEqual(
            projection.resolvedLocation(atUTF16Location: location),
            OutlineTextViewResolvedLocation(
                blockID: lastID,
                rowIndex: blockCount - 1,
                offset: 4
            )
        )
    }

    func testProjectionIncrementalTextMutationUpdatesOnlyTargetBlockWithUTF16Range() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let targetID = OutlineBlockID(rawValue: "target")
        let lastID = OutlineBlockID(rawValue: "last")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "First"),
            OutlineTextBlock(id: targetID, kind: .body, level: 0, text: "A😀B"),
            OutlineTextBlock(id: lastID, kind: .body, level: 0, text: "Last")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let emojiLocation = try XCTUnwrap(
            projection.utf16Location(for: targetID, offset: 1)
        )
        let edit = ProjectionTextEdit(
            affectedRange: NSRange(location: emojiLocation, length: 2),
            replacementText: "界"
        )

        let result = ProjectionTextMutation.apply(
            .incremental(edit),
            updating: document,
            visibleRows: rows,
            projection: projection
        )

        XCTAssertTrue(result.isIncrementalTextEdit)
        XCTAssertEqual(result.changedBlockID, targetID)
        XCTAssertEqual(result.document.blocks[0], document.blocks[0])
        XCTAssertEqual(result.document.blocks[1].text, "A界B")
        XCTAssertEqual(result.document.blocks[2], document.blocks[2])
    }

    func testProjectionIncrementalTextMutationRejectsLineBoundaryEdit() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "First"),
            OutlineTextBlock(kind: .body, level: 0, text: "Second")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let firstLine = try XCTUnwrap(projection.lineIndex(for: firstID))
        let edit = ProjectionTextEdit(
            affectedRange: NSRange(
                location: firstLine.textUTF16Range.upperBound,
                length: 1
            ),
            replacementText: ""
        )

        XCTAssertFalse(
            ProjectionTextMutation.canApplyIncrementally(edit, projection: projection)
        )
    }

    func testProjectionIncrementalTextMutationRejectsTabIndentEdit() throws {
        let blockID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: blockID, kind: .body, level: 0, text: "Body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let location = try XCTUnwrap(projection.utf16Location(for: blockID, offset: 0))
        let edit = ProjectionTextEdit(
            affectedRange: NSRange(location: location, length: 0),
            replacementText: "\t"
        )

        XCTAssertFalse(
            ProjectionTextMutation.canApplyIncrementally(edit, projection: projection)
        )
    }

    func testProjectionLineEndingIndexKeepsNonemptyRowBeforeTrailingEmptyRow() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let emptyID = OutlineBlockID(rawValue: "empty")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "First"),
            OutlineTextBlock(id: emptyID, kind: .body, level: 0, text: "")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let trailingEmptyStart = try XCTUnwrap(
            projection.lineIndex(for: emptyID)?.lineUTF16Range.lowerBound
        )

        XCTAssertEqual(
            projection.lineIndex(endingAtUTF16Location: trailingEmptyStart)?.blockID,
            firstID
        )
    }

    func testCollapsedHeadingRemovesDescendantsFromProjection() {
        let rootID = OutlineBlockID(rawValue: "root")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(kind: .body, level: 1, text: "Hidden body"),
            OutlineTextBlock(kind: .heading, level: 1, text: "Hidden child"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [rootID])
        let projection = OutlineTextViewProjection(visibleRows: rows)

        XCTAssertEqual(rows.map(\.id), [rootID, nextID])
        XCTAssertEqual(projection.string, "Root\nNext")
    }

    func testCollapsedHeadingKeepsFollowingBodyAtSameDisplayIndentVisible() {
        let parentID = OutlineBlockID(rawValue: "parent")
        let firstParentBodyID = OutlineBlockID(rawValue: "first-parent-body")
        let childID = OutlineBlockID(rawValue: "child")
        let childBodyID = OutlineBlockID(rawValue: "child-body")
        let secondParentBodyID = OutlineBlockID(rawValue: "second-parent-body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Heading 1"),
            OutlineTextBlock(id: firstParentBodyID, kind: .body, level: 1, text: "Heading 1 body"),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "Heading 2"),
            OutlineTextBlock(id: childBodyID, kind: .body, level: 2, text: "Heading 2 body"),
            OutlineTextBlock(id: secondParentBodyID, kind: .body, level: 2, text: "Heading 1 body again", bodyDisplayIndent: 1),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Heading 3")
        ])

        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [childID])
        let projection = OutlineTextViewProjection(visibleRows: rows)

        XCTAssertEqual(rows.map(\.id), [parentID, firstParentBodyID, childID, secondParentBodyID, nextID])
        XCTAssertEqual(projection.string, "Heading 1\nHeading 1 body\nHeading 2\nHeading 1 body again\nHeading 3")
    }

    func testProjectionTextMutationSplitsVisibleRow() {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "AlphaBeta")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "Alpha\nBeta"
        )

        XCTAssertEqual(updated.blocks.map(\.kind), [.body, .body])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 0])
        XCTAssertEqual(updated.blocks.map(\.text), ["Alpha", "Beta"])
        XCTAssertEqual(updated.blocks.first?.id, id)
    }

    func testProjectionTextMutationInsertedRowAfterIndentedBodyInheritsPreviousIndent() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "AAAAA"),
            OutlineTextBlock(
                id: bodyID,
                kind: .body,
                level: 1,
                text: "BBBBB",
                bodyDisplayIndent: 1
            ),
            OutlineTextBlock(
                id: nextID,
                kind: .body,
                level: 1,
                text: "CCCCC",
                bodyDisplayIndent: 0
            )
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "AAAAA\nBBBBB\n\nCCCCC"
        )

        XCTAssertEqual(updated.blocks.map(\.text), ["AAAAA", "BBBBB", "", "CCCCC"])
        XCTAssertEqual(updated.blocks.map(\.kind), [.heading, .body, .body, .body])
        XCTAssertEqual(updated.blocks.map(\.bodyDisplayIndent), [0, 1, 1, 0])
    }

    func testProjectionTextMutationMergesAcrossCollapsedHeadingWithoutDeletingHiddenDescendants() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let hiddenID = OutlineBlockID(rawValue: "hidden")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: hiddenID, kind: .body, level: 1, text: "hidden"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [headingID])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "AB"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [headingID, hiddenID])
        XCTAssertEqual(updated.blocks.map(\.kind), [.heading, .body])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 1])
        XCTAssertEqual(updated.blocks.map(\.text), ["AB", "hidden"])
    }

    func testProjectionTextMutationInsertsBetweenCollapsedHeadingAndNextVisibleRowAfterHiddenDescendants() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let hiddenID = OutlineBlockID(rawValue: "hidden")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: hiddenID, kind: .body, level: 1, text: "hidden"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [headingID])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nInserted\nB"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [headingID, hiddenID, updated.blocks[2].id, nextID])
        XCTAssertEqual(updated.blocks.map(\.kind), [.heading, .body, .heading, .heading])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 1, 0, 0])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "hidden", "Inserted", "B"])
    }

    func testProjectionTextMutationInsertsBeforeSimilarFollowingRowPreservingItsID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: secondID, kind: .body, level: 0, text: "Item")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "Item\nInserted\nItem!"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, updated.blocks[1].id, secondID])
        XCTAssertEqual(updated.blocks.map(\.kind), [.body, .body, .body])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 0, 0])
        XCTAssertEqual(updated.blocks.map(\.text), ["Item", "Inserted", "Item!"])
    }

    func testProjectionTextMutationDeletesPrecedingRowWhilePreservingEditedFollowerID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let removedID = OutlineBlockID(rawValue: "removed")
        let keptID = OutlineBlockID(rawValue: "kept")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: removedID, kind: .body, level: 0, text: "Remove"),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Keep")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nKeep!"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, keptID])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Keep!"])
    }

    func testProjectionTextMutationDeletesConsecutiveRowsWhilePreservingEditedFollowerID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let removedFirstID = OutlineBlockID(rawValue: "removed-first")
        let removedSecondID = OutlineBlockID(rawValue: "removed-second")
        let keptID = OutlineBlockID(rawValue: "kept")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: removedFirstID, kind: .body, level: 0, text: "Remove 1"),
            OutlineTextBlock(id: removedSecondID, kind: .body, level: 0, text: "Remove 2"),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Keep")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nKeep!"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, keptID])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Keep!"])
    }

    func testProjectionTextMutationDeletesEmptyPrecedingRowWhilePreservingEditedFollowerID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let emptyID = OutlineBlockID(rawValue: "empty")
        let keptID = OutlineBlockID(rawValue: "kept")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: emptyID, kind: .body, level: 0, text: ""),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Keep")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nKeep!"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, keptID])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Keep!"])
    }

    func testProjectionTextMutationKeepsTrailingVisibleRowWhenTextBecomesEmpty() {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "AAA"),
            OutlineTextBlock(id: secondID, kind: .body, level: 0, text: "B")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "AAA\n"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, secondID])
        XCTAssertEqual(updated.blocks.map(\.text), ["AAA", ""])

        let nextRows = OutlineDocumentModel(textDocument: updated).visibleRows(collapsedIDs: [])
        let nextProjection = OutlineTextViewProjection(visibleRows: nextRows)
        XCTAssertEqual(nextProjection.string, "AAA\n")
        XCTAssertEqual(
            nextProjection.resolvedLocation(atUTF16Location: "AAA\n".utf16.count),
            OutlineTextViewResolvedLocation(blockID: secondID, rowIndex: 1, offset: 0)
        )
    }

    func testProjectionTextMutationTrimsTrailingNewlineWhenItWouldAddVisibleRow() {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "AAA")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "AAA\n"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [id])
        XCTAssertEqual(updated.blocks.map(\.text), ["AAA"])
    }

    func testProjectionTextMutationInsertsBeforeEditedDuplicateRowPreservingItsID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let firstItemID = OutlineBlockID(rawValue: "first-item")
        let secondItemID = OutlineBlockID(rawValue: "second-item")
        let tailID = OutlineBlockID(rawValue: "tail")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: firstItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: secondItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: tailID, kind: .body, level: 0, text: "Tail")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nItem\nInserted\nItem!\nTail"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [
            firstID,
            firstItemID,
            updated.blocks[2].id,
            secondItemID,
            tailID
        ])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Item", "Inserted", "Item!", "Tail"])
    }

    func testProjectionTextMutationDeletesDuplicatePrecedingRowWhilePreservingEditedFollowerID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let removedID = OutlineBlockID(rawValue: "removed")
        let keptID = OutlineBlockID(rawValue: "kept")
        let tailID = OutlineBlockID(rawValue: "tail")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: removedID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: tailID, kind: .body, level: 0, text: "Tail")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nItem!\nTail"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, keptID, tailID])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Item!", "Tail"])
    }

    func testProjectionTextMutationDeletesMultipleDuplicateRowsWhilePreservingEditedFollowerID() {
        let firstID = OutlineBlockID(rawValue: "first")
        let removedFirstID = OutlineBlockID(rawValue: "removed-first")
        let removedSecondID = OutlineBlockID(rawValue: "removed-second")
        let keptID = OutlineBlockID(rawValue: "kept")
        let tailID = OutlineBlockID(rawValue: "tail")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: removedFirstID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: removedSecondID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: tailID, kind: .body, level: 0, text: "Tail")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: "A\nItem!\nTail"
        )

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, keptID, tailID])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "Item!", "Tail"])
    }

    func testProjectionTextMutationPreservesIDsAcrossSeparatedInsertDeleteAndUpdates() {
        let firstID = OutlineBlockID(rawValue: "first")
        let removedID = OutlineBlockID(rawValue: "removed")
        let keptID = OutlineBlockID(rawValue: "kept")
        let anchorID = OutlineBlockID(rawValue: "anchor")
        let duplicateFirstID = OutlineBlockID(rawValue: "duplicate-first")
        let duplicateSecondID = OutlineBlockID(rawValue: "duplicate-second")
        let tailID = OutlineBlockID(rawValue: "tail")
        let endID = OutlineBlockID(rawValue: "end")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: removedID, kind: .body, level: 0, text: "Remove"),
            OutlineTextBlock(id: keptID, kind: .body, level: 0, text: "Keep"),
            OutlineTextBlock(id: anchorID, kind: .body, level: 0, text: "Anchor"),
            OutlineTextBlock(id: duplicateFirstID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: duplicateSecondID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: tailID, kind: .body, level: 0, text: "Tail"),
            OutlineTextBlock(id: endID, kind: .body, level: 0, text: "End")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: """
            A!
            Keep!
            Inserted
            Anchor
            Item
            Middle
            Item!
            Tail!
            End
            """
        )

        XCTAssertEqual(updated.blocks.map(\.id), [
            firstID,
            keptID,
            updated.blocks[2].id,
            anchorID,
            duplicateFirstID,
            updated.blocks[5].id,
            duplicateSecondID,
            tailID,
            endID
        ])
        XCTAssertEqual(updated.blocks.map(\.text), [
            "A!", "Keep!", "Inserted", "Anchor", "Item", "Middle", "Item!", "Tail!", "End"
        ])
    }

    func testProjectionTextMutationPreservesMultipleDuplicateIDsWithInsertionAndEdits() {
        let startID = OutlineBlockID(rawValue: "start")
        let firstItemID = OutlineBlockID(rawValue: "first-item")
        let secondItemID = OutlineBlockID(rawValue: "second-item")
        let thirdItemID = OutlineBlockID(rawValue: "third-item")
        let fourthItemID = OutlineBlockID(rawValue: "fourth-item")
        let tailID = OutlineBlockID(rawValue: "tail")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: startID, kind: .body, level: 0, text: "Start"),
            OutlineTextBlock(id: firstItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: secondItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: thirdItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: fourthItemID, kind: .body, level: 0, text: "Item"),
            OutlineTextBlock(id: tailID, kind: .body, level: 0, text: "Tail")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let updated = ProjectionTextMutation.document(
            updating: document,
            visibleRows: rows,
            with: """
            Start
            Item
            Inserted
            Item!
            Item
            Item!!
            Tail
            """
        )

        XCTAssertEqual(updated.blocks.map(\.id), [
            startID,
            firstItemID,
            updated.blocks[2].id,
            secondItemID,
            thirdItemID,
            fourthItemID,
            tailID
        ])
        XCTAssertEqual(updated.blocks.map(\.text), [
            "Start", "Item", "Inserted", "Item!", "Item", "Item!!", "Tail"
        ])
    }

    func testProjectionClassifiesClipboardSelectionSegments() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let projection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        )
        let headingLine = projection.lineIndices[0]
        let bodyLine = projection.lineIndices[1]

        XCTAssertEqual(projection.textSelectionSegments(forUTF16Range: NSRange(
            location: headingLine.textUTF16Range.lowerBound,
            length: headingLine.textUTF16Range.count
        )), [
            .textFragment(OutlineTextSelectionFragment(blockID: headingID, range: 0..<1))
        ])

        XCTAssertEqual(projection.textSelectionSegments(forUTF16Range: NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: headingLine.lineUTF16Range.count
        )), [
            .wholeRow(headingID)
        ])

        XCTAssertEqual(projection.textSelectionSegments(forUTF16Range: NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )), [
            .wholeRow(headingID),
            .textFragment(OutlineTextSelectionFragment(blockID: bodyID, range: 0..<2))
        ])

        let mixedRange = NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )
        let mixedSegments = projection.textSelectionSegments(forUTF16Range: mixedRange)
        XCTAssertEqual(projection.utf16Range(forSelectionSegments: mixedSegments), mixedRange)

        XCTAssertTrue(projection.textSelectionSegments(forUTF16Range: NSRange(
            location: headingLine.textUTF16Range.upperBound,
            length: 1
        )).isEmpty)
    }

    func testCollapsedWholeRowSelectionRestoresVisibleHeadingRange() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "hidden"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [headingID])
        let projection = OutlineTextViewProjection(visibleRows: rows)

        let restoredRange = try XCTUnwrap(projection.utf16Range(forSelectionSegments: [
            .wholeRow(headingID)
        ]))

        XCTAssertEqual(projection.string, "Parent\nNext")
        XCTAssertEqual(restoredRange, NSRange(location: 0, length: "Parent\n".utf16.count))
    }

    func testTextSelectionCopyUsesPlainRowsAndPlainFragments() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let childHeadingID = OutlineBlockID(rawValue: "child-heading")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: childHeadingID, kind: .heading, level: 1, text: "Beta")
        ])

        let copied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [
                .wholeRow(headingID),
                .wholeRow(bodyID),
                .textFragment(OutlineTextSelectionFragment(blockID: childHeadingID, range: 0..<1))
            ]
        ))

        XCTAssertEqual(copied, "A\n\tbody\nB")

        let structured = try XCTUnwrap(OutlineTextSelectionCommand.copyStructuredText(
            from: document,
            segments: [
                .wholeRow(headingID),
                .wholeRow(bodyID),
                .textFragment(OutlineTextSelectionFragment(blockID: childHeadingID, range: 0..<1))
            ]
        ))

        XCTAssertEqual(structured, "#A\n\tbody\nB")
    }

    func testTextSelectionCopyBodyWholeRowRebasesDisplayIndentTabs() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body", bodyDisplayIndent: 2)
        ])

        let copied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [.wholeRow(bodyID)]
        ))

        XCTAssertEqual(copied, "body")
    }

    func testTextSelectionCopyPlainTextRebasesIndentRelativeToCopiedRows() throws {
        let aaaID = OutlineBlockID(rawValue: "aaa")
        let bbbID = OutlineBlockID(rawValue: "bbb")
        let cccID = OutlineBlockID(rawValue: "ccc")
        let dddID = OutlineBlockID(rawValue: "ddd")
        let eeeID = OutlineBlockID(rawValue: "eee")
        let fffID = OutlineBlockID(rawValue: "fff")
        let gggID = OutlineBlockID(rawValue: "ggg")
        let hhhID = OutlineBlockID(rawValue: "hhh")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: aaaID, kind: .heading, level: 0, text: "AAA"),
            OutlineTextBlock(id: bbbID, kind: .body, level: 1, text: "BBB", bodyDisplayIndent: 1),
            OutlineTextBlock(id: cccID, kind: .body, level: 1, text: "CCC", bodyDisplayIndent: 1),
            OutlineTextBlock(id: dddID, kind: .body, level: 1, text: "DDD", bodyDisplayIndent: 1),
            OutlineTextBlock(id: eeeID, kind: .heading, level: 1, text: "EEE"),
            OutlineTextBlock(id: fffID, kind: .body, level: 2, text: "FFF", bodyDisplayIndent: 2),
            OutlineTextBlock(id: gggID, kind: .body, level: 2, text: "GGG", bodyDisplayIndent: 2),
            OutlineTextBlock(id: hhhID, kind: .body, level: 2, text: "HHH", bodyDisplayIndent: 2)
        ])

        let allCopied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [
                .wholeRow(aaaID),
                .wholeRow(bbbID),
                .wholeRow(cccID),
                .wholeRow(dddID),
                .wholeRow(eeeID),
                .wholeRow(fffID),
                .wholeRow(gggID),
                .wholeRow(hhhID)
            ]
        ))
        XCTAssertEqual(allCopied, "AAA\n\tBBB\n\tCCC\n\tDDD\n\tEEE\n\t\tFFF\n\t\tGGG\n\t\tHHH")

        let childBodiesCopied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [
                .wholeRow(fffID),
                .wholeRow(gggID),
                .wholeRow(hhhID)
            ]
        ))
        XCTAssertEqual(childBodiesCopied, "FFF\nGGG\nHHH")

        let parentAndChildCopied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [
                .wholeRow(eeeID),
                .wholeRow(fffID)
            ]
        ))
        XCTAssertEqual(parentAndChildCopied, "EEE\n\tFFF")
    }

    func testTextSelectionCopyCollapsedHeadingIncludesHiddenDescendantsForStructuredPaste() throws {
        let targetID = OutlineBlockID(rawValue: "target")
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let childHeadingID = OutlineBlockID(rawValue: "child-heading")
        let childBodyID = OutlineBlockID(rawValue: "child-body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(fileFormatVersion: .version1, blocks: [
            OutlineTextBlock(id: targetID, kind: .heading, level: 0, text: "Target"),
            OutlineTextBlock(
                id: headingID,
                kind: .heading,
                level: 0,
                text: "A",
                attributes: OutlineBlockAttributes(foldState: .collapsed)
            ),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: childHeadingID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: childBodyID, kind: .body, level: 2, text: "child body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])

        let copied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: [.wholeRow(headingID)],
            collapsedIDs: [headingID]
        ))
        XCTAssertEqual(copied, "A\n\tbody\n\tChild\n\t\tchild body")

        let structured = try XCTUnwrap(OutlineTextSelectionCommand.copyStructuredText(
            from: document,
            segments: [.wholeRow(headingID)],
            collapsedIDs: [headingID]
        ))

        XCTAssertEqual(structured, "#A\n\tbody\n#\tChild\n\t\tchild body")

        let pasted = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            structured,
            into: document,
            after: targetID
        ))

        XCTAssertEqual(pasted.document.blocks.map(\.text), [
            "Target", "A", "body", "Child", "child body", "A", "body", "Child", "child body", "Next"
        ])
        XCTAssertEqual(pasted.document.blocks.map(\.kind), [
            .heading, .heading, .body, .heading, .body, .heading, .body, .heading, .body, .heading
        ])
        XCTAssertEqual(pasted.document.blocks.map(\.level), [0, 1, 2, 2, 3, 0, 1, 1, 2, 0])
    }

    func testStructuredPasteDropsVersion1FoldState() throws {
        let targetID = OutlineBlockID(rawValue: "target")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: targetID, kind: .heading, level: 0, text: "Target")
        ])
        let structured = """
        com.roboc.outline.version=1
        #- Pasted
        \tbody
        """

        let pasted = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            structured,
            into: document,
            after: targetID
        ))

        XCTAssertEqual(pasted.document.fileFormatVersion, .legacy)
        XCTAssertEqual(pasted.document.blocks.map(\.text), ["Target", "Pasted", "body"])
        XCTAssertTrue(
            pasted.document.blocks.allSatisfy {
                $0.attributes.foldState == nil
            }
        )
    }

    func testTextSelectionDeleteRemovesWholeRowsAndTextFragmentsBySegment() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "C")
        ])
        let projection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        )
        let headingLine = projection.lineIndices[0]
        let bodyLine = projection.lineIndices[1]
        let selectedRange = NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )
        let segments = projection.textSelectionSegments(forUTF16Range: selectedRange)

        XCTAssertEqual(try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: segments
        )), "A\nbo")

        let result = try XCTUnwrap(OutlineTextSelectionCommand.deleteSelection(
            in: document,
            segments: segments
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.body, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["dy", "C"])
        XCTAssertEqual(result.deletedIDs, [headingID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: bodyID, offset: 0))
    }

    func testTextSelectionDeleteCollapsedHeadingRemovesHiddenDescendants() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let childHeadingID = OutlineBlockID(rawValue: "child-heading")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: childHeadingID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])

        let result = try XCTUnwrap(OutlineTextSelectionCommand.deleteSelection(
            in: document,
            segments: [.wholeRow(headingID)],
            collapsedIDs: [headingID]
        ))

        XCTAssertEqual(result.document.blocks.map(\.id), [nextID])
        XCTAssertEqual(result.deletedIDs, [headingID, bodyID, childHeadingID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: nextID, offset: 0))
    }

    func testTextSelectionDeleteAllInsertsEmptyBodyRowAndSelectsIt() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])

        let result = try XCTUnwrap(OutlineTextSelectionCommand.deleteSelection(
            in: document,
            segments: [
                .wholeRow(headingID),
                .wholeRow(bodyID)
            ]
        ))
        let fallbackBlock = try XCTUnwrap(result.document.blocks.first)

        XCTAssertEqual(result.document.blocks.count, 1)
        XCTAssertEqual(fallbackBlock.kind, .body)
        XCTAssertEqual(fallbackBlock.level, 0)
        XCTAssertEqual(fallbackBlock.text, "")
        XCTAssertEqual(result.deletedIDs, [headingID, bodyID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: fallbackBlock.id, offset: 0))
    }

    func testPasteCopiedBodyRowsIntoChildlessEmptyHeadingPromotesFirstRow() throws {
        let document = MarkdownOutlineDecoder.decode("com.roboc.outline.version=1\n#A\n\tB\n#C\n\tD\n\tE\n\tF\n#")
        let target = try XCTUnwrap(document.blocks.last)
        let copied = try XCTUnwrap(OutlineTextSelectionCommand.copyText(
            from: document,
            segments: document.blocks[3...5].map { .wholeRow($0.id) }
        ))
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            copied,
            into: document,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: NSRange(location: projection.utf16Count, length: 0)
        ))

        XCTAssertEqual(Array(result.document.blocks.prefix(6)), Array(document.blocks.prefix(6)))
        XCTAssertEqual(result.document.fileFormatVersion, .version1)
        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "B", "C", "D", "E", "F", "D", "E", "F"])
        XCTAssertEqual(Array(result.document.blocks.suffix(3).map(\.kind)), [.heading, .body, .body])
        XCTAssertEqual(Array(result.document.blocks.suffix(3).map(\.level)), [0, 1, 1])
        XCTAssertEqual(Array(result.document.blocks.suffix(3).map(\.bodyDisplayIndent)), [0, 1, 1])
        XCTAssertEqual(result.document.blocks[6].id, target.id)
        XCTAssertEqual(Set(result.document.blocks.map(\.id)).count, result.document.blocks.count)
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: result.document.blocks[8].id, offset: 1))
    }

    func testPasteCopiedOutlineIntoChildlessEmptyHeadingPreservesStructure() throws {
        let document = MarkdownOutlineDecoder.decode("com.roboc.outline.version=1\n#A\n\tB\n#C\n\tD\n\tE\n\tF\n#")
        let target = try XCTUnwrap(document.blocks.last)
        let copied = try XCTUnwrap(OutlineTextSelectionCommand.copyStructuredText(
            from: document,
            segments: document.blocks[2...5].map { .wholeRow($0.id) }
        ))
        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            copied,
            into: document,
            after: target.id
        ))

        XCTAssertEqual(Array(result.document.blocks.prefix(6)), Array(document.blocks.prefix(6)))
        XCTAssertEqual(result.document.fileFormatVersion, .version1)
        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "B", "C", "D", "E", "F", "C", "D", "E", "F"])
        XCTAssertEqual(Array(result.document.blocks.suffix(4).map(\.kind)), [.heading, .body, .body, .body])
        XCTAssertEqual(Array(result.document.blocks.suffix(4).map(\.level)), [0, 1, 1, 1])
        XCTAssertEqual(Array(result.document.blocks.suffix(4).map(\.bodyDisplayIndent)), [0, 1, 1, 1])
        XCTAssertEqual(result.document.blocks[6].id, target.id)
        XCTAssertEqual(Set(result.document.blocks.map(\.id)).count, result.document.blocks.count)
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: result.document.blocks[9].id, offset: 1))
    }

    func testPasteIntoChildlessEmptyHeadingAlignsChildrenAndSiblings() throws {
        for level in [0, 2] {
            let target = OutlineTextBlock(kind: .heading, level: level, text: "")
            let next = OutlineTextBlock(kind: .heading, level: 0, text: "Next")
            let document = OutlineTextDocument(blocks: [target, next])
            let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
                "com.roboc.outline.version=1\n#\t\t- C\n\t\t\tD\n#\t\t\tChild\n\t\t\t\tE\n#\t\tG\n\t\t\tF",
                into: document,
                after: target.id
            ))

            XCTAssertEqual(result.document.blocks.map(\.text), ["C", "D", "Child", "E", "G", "F", "Next"])
            XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .heading, .body, .heading, .body, .heading])
            XCTAssertEqual(result.document.blocks.map(\.level), [level, level + 1, level + 1, level + 2, level, level + 1, 0])
            XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), [0, level + 1, 0, level + 2, 0, level + 1, 0])
            XCTAssertEqual(result.document.blocks.first?.id, target.id)
            XCTAssertEqual(result.document.blocks.last, next)
            XCTAssertTrue(result.document.persistedCollapsedHeadingIDs.isEmpty)
            XCTAssertEqual(result.document.fileFormatVersion, .legacy)
            let model = OutlineDocumentModel(textDocument: result.document)
            XCTAssertEqual(model.section(startingAt: 0), 0..<4)
            XCTAssertEqual(model.section(startingAt: 4), 4..<6)
            XCTAssertEqual(result.selection, OutlineTextCursor(blockID: result.document.blocks[5].id, offset: 1))
        }
    }

    func testPasteIntoChildlessEmptyHeadingPromotesLeadingBodyBeforeOutlineRows() throws {
        let target = OutlineTextBlock(kind: .heading, level: 1, text: "")
        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "\tD\n\t\tE\n#\tChild\n\t\tF",
            into: OutlineTextDocument(blocks: [target]),
            after: target.id
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["D", "E", "Child", "F"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .heading, .body])
        XCTAssertEqual(result.document.blocks.map(\.level), [1, 2, 2, 3])
        XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), [0, 3, 0, 3])
        XCTAssertEqual(result.document.blocks.first?.id, target.id)
    }

    func testPasteIntoChildlessEmptyHeadingPreservesSingleHeadingAndCursor() throws {
        let target = OutlineTextBlock(kind: .heading, level: 2, text: "")
        let next = OutlineTextBlock(kind: .heading, level: 0, text: "Next")
        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#\t😀e\u{301}",
            into: OutlineTextDocument(blocks: [target, next]),
            after: target.id
        ))

        var filledTarget = target
        filledTarget.text = "😀e\u{301}"
        XCTAssertEqual(result.document.blocks, [filledTarget, next])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: target.id, offset: 2))
    }

    func testPlainPasteIntoChildlessEmptyHeadingKeepsLiteralTabsAndCursor() throws {
        let target = OutlineTextBlock(kind: .heading, level: 2, text: "")
        let next = OutlineTextBlock(kind: .heading, level: 0, text: "Next")
        let document = OutlineTextDocument(blocks: [target, next])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let cases: [(text: String, lines: [String], indents: [Int])] = [
            ("D", ["D"], [0]),
            ("D\r\n", ["D"], [0]),
            ("D\r\nE\r\n😀e\u{301}\r\n", ["D", "E", "😀e\u{301}"], [0, 3, 3]),
            ("\t\tD\n\t\t\tE\n\t\t😀e\u{301}", ["\t\tD", "\t\t\tE", "\t\t😀e\u{301}"], [0, 3, 3]),
            ("\nE", ["", "E"], [0, 3]),
            ("D\n\n", ["D", ""], [0, 3])
        ]

        for testCase in cases {
            let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                testCase.text,
                into: document,
                visibleRows: rows,
                collapsedIDs: [],
                projection: projection,
                selectedRange: NSRange(location: 0, length: 0)
            ))
            XCTAssertEqual(result.document.blocks.map(\.text), testCase.lines + ["Next"], testCase.text.debugDescription)
            XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), testCase.indents + [0], testCase.text.debugDescription)
            XCTAssertEqual(result.document.blocks.first?.kind, .heading)
            XCTAssertEqual(result.document.blocks.first?.level, 2)
            XCTAssertEqual(result.document.blocks.first?.id, target.id)
            XCTAssertEqual(result.document.blocks.last, next)
            let lastInserted = result.document.blocks[testCase.lines.count - 1]
            XCTAssertEqual(result.selection, OutlineTextCursor(blockID: lastInserted.id, offset: lastInserted.text.count))
        }
    }

    func testEmptyHeadingWithChildrenKeepsExistingPasteBehavior() throws {
        for childKind in [OutlineTextBlockKind.body, .heading] {
            let target = OutlineTextBlock(kind: .heading, level: 0, text: "")
            let child = OutlineTextBlock(kind: childKind, level: 1, text: "Existing")
            let next = OutlineTextBlock(kind: .heading, level: 0, text: "Next")
            let document = OutlineTextDocument(blocks: [target, child, next])
            let structured = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
                "#C\n\tD",
                into: document,
                after: target.id
            ))
            XCTAssertEqual(Array(structured.document.blocks.prefix(2)), [target, child])
            XCTAssertEqual(structured.document.blocks.map(\.text), ["", "Existing", "C", "D", "Next"])
            XCTAssertEqual(structured.document.blocks[2].level, 1)
            XCTAssertEqual(structured.document.blocks[3].bodyDisplayIndent, 2)
            XCTAssertEqual(structured.document.blocks.last, next)

            for collapsedIDs: Set<OutlineBlockID> in [[], [target.id]] {
                let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: collapsedIDs)
                let projection = OutlineTextViewProjection(visibleRows: rows)
                let plain = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                    "D\nE",
                    into: document,
                    visibleRows: rows,
                    collapsedIDs: collapsedIDs,
                    projection: projection,
                    selectedRange: NSRange(location: 0, length: 0)
                ))
                XCTAssertEqual(Array(plain.document.blocks.prefix(2)), [target, child])
                XCTAssertEqual(plain.document.blocks.map(\.text), ["", "Existing", "D", "E", "Next"])
                XCTAssertEqual(plain.document.blocks[2].kind, .body)
                XCTAssertEqual(plain.document.blocks[2].bodyDisplayIndent, 1)
                XCTAssertEqual(plain.document.blocks.last, next)
                XCTAssertEqual(plain.revealIDs, [target.id])
            }
        }
    }

    func testNonemptyChildlessHeadingKeepsExistingPasteBehavior() throws {
        for title in ["Title", " ", "無題の見出し"] {
            let target = OutlineTextBlock(kind: .heading, level: 0, text: title)
            let document = OutlineTextDocument(blocks: [target])
            let structured = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
                "#C\n\tD",
                into: document,
                after: target.id
            ))
            XCTAssertEqual(structured.document.blocks.first, target)
            XCTAssertEqual(structured.document.blocks.map(\.text), [title, "C", "D"])
            XCTAssertEqual(structured.document.blocks.map(\.level), [0, 1, 2])

            let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
            let projection = OutlineTextViewProjection(visibleRows: rows)
            let plain = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                "D\nE",
                into: document,
                visibleRows: rows,
                collapsedIDs: [],
                projection: projection,
                selectedRange: NSRange(location: 0, length: 0)
            ))
            XCTAssertEqual(plain.document.blocks.first, target)
            XCTAssertEqual(plain.document.blocks.map(\.text), [title, "D", "E"])
            XCTAssertEqual(plain.document.blocks.map(\.kind), [.heading, .body, .body])
        }
    }

    func testUndoRedoRestoresChildlessEmptyHeadingPasteWithinScope() throws {
        for isStructured in [false, true] {
            let previous = OutlineTextBlock(kind: .heading, level: 0, text: "Previous")
            let target = OutlineTextBlock(kind: .heading, level: 1, text: "")
            let next = OutlineTextBlock(kind: .heading, level: 0, text: "Next")
            let scope = OutlineEditorScope.headingSubtree(target.id)
            let before = OutlineEditorSnapshot(
                textDocument: OutlineTextDocument(blocks: [previous, target, next]),
                collapsedIDs: [],
                editorScope: scope,
                selection: OutlineTextEditorSelection(
                    cursor: OutlineTextCursor(blockID: target.id, offset: 0),
                    segments: []
                )
            )
            let rows = OutlineDocumentModel(textDocument: before.textDocument).visibleRows(scope: scope, collapsedIDs: [])
            let result: OutlineTextPasteResult
            if isStructured {
                result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
                    "#C\n\tD\n\t😀e\u{301}",
                    into: before.textDocument,
                    after: target.id
                ))
            } else {
                result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                    "D\nE\n😀e\u{301}",
                    into: before.textDocument,
                    visibleRows: rows,
                    collapsedIDs: [],
                    projection: OutlineTextViewProjection(visibleRows: rows),
                    selectedRange: NSRange(location: 0, length: 0)
                ))
            }
            let afterScope = OutlineDocumentModel(textDocument: result.document).resolvedEditorScope(scope, collapsedIDs: [])
            XCTAssertEqual(afterScope.rootHeadingID, target.id)
            XCTAssertEqual(afterScope.rootHeadingLevel, target.level)
            XCTAssertTrue(afterScope.containsBlock(result.selection.blockID, in: result.document))
            XCTAssertEqual(result.document.blocks.first, previous)
            XCTAssertEqual(result.document.blocks.last, next)
            XCTAssertEqual(result.document.blocks[1].text, isStructured ? "C" : "D")
            XCTAssertEqual(result.selection, OutlineTextCursor(blockID: result.document.blocks[3].id, offset: 2))
            let after = OutlineEditorSnapshot(
                textDocument: result.document,
                collapsedIDs: [],
                editorScope: scope,
                selection: OutlineTextEditorSelection(cursor: result.selection, segments: [])
            )
            let undoManager = UndoManager()
            undoManager.groupsByEvent = false
            let coordinator = OutlineEditorUndoCoordinator()
            var restored: OutlineEditorSnapshot?
            registerChange(
                coordinator: coordinator,
                undoManager: undoManager,
                undoSnapshot: before,
                redoSnapshot: after,
                actionName: isStructured ? "Paste Rows" : "Paste Text"
            ) { restored = $0 }

            undoManager.undo()
            XCTAssertEqual(restored, before)
            XCTAssertFalse(undoManager.canUndo)
            undoManager.redo()
            XCTAssertEqual(restored, after)
            XCTAssertFalse(undoManager.canRedo)
        }
    }

    func testPasteStructuredMarkdownAfterHeadingInsertsAsChildRows() throws {
        let targetID = OutlineBlockID(rawValue: "target")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: targetID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#Pasted\n#\tChild",
            into: document,
            after: targetID
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "Pasted", "Child", "B"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .heading, .heading, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 2, 0])
        XCTAssertEqual(result.revealIDs, [targetID])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[2].id)
        XCTAssertEqual(result.selection.offset, "Child".count)
    }

    func testPasteStructuredMarkdownAfterHeadingAppendsAfterExistingDescendants() throws {
        let targetID = OutlineBlockID(rawValue: "target")
        let existingID = OutlineBlockID(rawValue: "existing")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: targetID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: existingID, kind: .body, level: 1, text: "existing"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "plain\n#Pasted\npasted body",
            into: document,
            after: targetID
        ))

        XCTAssertEqual(Array(result.document.blocks.map(\.id).prefix(2)), [targetID, existingID])
        XCTAssertEqual(result.document.blocks.last?.id, nextID)
        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "existing", "plain", "Pasted", "pasted body", "B"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .body, .heading, .body, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 1, 1, 2, 0])
        XCTAssertEqual(result.revealIDs, [targetID])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[4].id)
        XCTAssertEqual(result.selection.offset, "pasted body".count)
    }

    func testPasteStructuredMarkdownAfterBodyKeepsBodyContextLevel() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#Pasted\npasted body",
            into: document,
            after: bodyID
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "body", "Pasted", "pasted body"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .heading, .body])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 1, 2])
        XCTAssertEqual(result.revealIDs, [])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[3].id)
        XCTAssertEqual(result.selection.offset, "pasted body".count)
    }

    func testPasteStructuredMarkdownReplacesWholeRowSelectionAtOriginalLevel() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let selectedHeadingID = OutlineBlockID(rawValue: "selected-heading")
        let selectedBodyID = OutlineBlockID(rawValue: "selected-body")
        let siblingID = OutlineBlockID(rawValue: "sibling")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(id: selectedHeadingID, kind: .heading, level: 1, text: "Selected"),
            OutlineTextBlock(id: selectedBodyID, kind: .body, level: 2, text: "body"),
            OutlineTextBlock(id: siblingID, kind: .heading, level: 1, text: "Sibling")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#Pasted\n#\tChild",
            into: document,
            replacing: [
                .wholeRow(selectedHeadingID),
                .wholeRow(selectedBodyID)
            ]
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["Root", "Pasted", "Child", "Sibling"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .heading, .heading, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 2, 1])
        XCTAssertEqual(result.revealIDs, [selectedHeadingID, selectedBodyID])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[2].id)
        XCTAssertEqual(result.selection.offset, "Child".count)
    }

    func testPasteStructuredMarkdownReplacesEmptyBodyRowAtBodyLevel() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let emptyBodyID = OutlineBlockID(rawValue: "empty-body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(id: emptyBodyID, kind: .body, level: 1, text: ""),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#Pasted\npasted body",
            into: document,
            replacing: [.wholeRow(emptyBodyID)]
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["Root", "Pasted", "pasted body", "Next"])
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .heading, .body, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 2, 0])
        XCTAssertEqual(result.revealIDs, [emptyBodyID])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[2].id)
        XCTAssertEqual(result.selection.offset, "pasted body".count)
    }

    func testPastePlainTextAtCaretSplitsProjectionRowsAndRestoresCursor() throws {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "AlphaBeta")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: id, offset: "Alpha".count))

        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            " X\nY ",
            into: document,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.body, .body])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["Alpha X", "Y Beta"])
        XCTAssertEqual(result.document.blocks.first?.id, id)
        XCTAssertEqual(result.selection.blockID, result.document.blocks[1].id)
        XCTAssertEqual(result.selection.offset, "Y ".count)
    }

    func testPastePlainTextRestoresCursorWithLiteralTabs() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "abcdef")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let cases: [(text: String, range: NSRange, lines: [String], row: Int, offset: Int)] = [
            ("\tXY", NSRange(location: 0, length: 0), ["\tXYabcdef"], 0, 3),
            ("\tX\nY", NSRange(location: 0, length: 0), ["\tX", "Yabcdef"], 1, 1),
            (" \r\n\t😀e\u{301}", NSRange(location: 1, length: 3), ["a ", "\t😀e\u{301}ef"], 1, 3),
            ("\tX\tY", NSRange(location: 0, length: 0), ["\tX\tYabcdef"], 0, 4),
            ("\t", NSRange(location: 0, length: 0), ["\tabcdef"], 0, 1),
            ("X\n", NSRange(location: 0, length: 0), ["X", "abcdef"], 1, 0),
            ("X\n", NSRange(location: 6, length: 0), ["abcdefX"], 0, 7),
            ("bc", NSRange(location: 1, length: 2), ["abcdef"], 0, 3)
        ]

        for testCase in cases {
            let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                testCase.text,
                into: document,
                visibleRows: rows,
                collapsedIDs: [],
                projection: projection,
                selectedRange: testCase.range
            ))

            XCTAssertEqual(result.document.blocks.map(\.text), testCase.lines, testCase.text.debugDescription)
            XCTAssertEqual(result.selection, OutlineTextCursor(
                blockID: result.document.blocks[testCase.row].id,
                offset: testCase.offset
            ), testCase.text.debugDescription)
        }
    }

    func testPastePlainTextRestoresCursorWithinHeadingScope() throws {
        let previousID = OutlineBlockID(rawValue: "previous")
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: previousID, kind: .heading, level: 0, text: "Previous heading"),
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "abcdef"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "Next")
        ])
        let scope = OutlineEditorScope.headingSubtree(headingID)
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(scope: scope, collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 1))

        for replacement in ["XY", "X\n\t😀"] {
            let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
                replacement,
                into: document,
                visibleRows: rows,
                collapsedIDs: [],
                projection: projection,
                selectedRange: NSRange(location: insertionLocation, length: 0)
            ))
            let nextScope = OutlineDocumentModel(textDocument: result.document)
                .resolvedEditorScope(scope, collapsedIDs: [])
            let expectedRow = try XCTUnwrap(nextScope.rows.last)
            XCTAssertEqual(result.document.blocks.first, document.blocks.first)
            XCTAssertEqual(result.document.blocks.last, document.blocks.last)
            XCTAssertTrue(nextScope.containsBlock(result.selection.blockID, in: result.document))
            XCTAssertEqual(result.selection, OutlineTextCursor(
                blockID: expectedRow.id,
                offset: replacement == "XY" ? 3 : 2
            ))
        }
    }

    func testPastePlainTextTracksInsertedRowAfterCollapsedSection() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let hiddenID = OutlineBlockID(rawValue: "hidden")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: hiddenID, kind: .body, level: 1, text: "Hidden"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "Tail", bodyDisplayIndent: 0)
        ])
        let collapsedIDs: Set<OutlineBlockID> = [headingID]
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: collapsedIDs)
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 0))
        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "First\n\tLast",
            into: document,
            visibleRows: rows,
            collapsedIDs: collapsedIDs,
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["Heading", "Hidden", "First", "\tLastTail"])
        XCTAssertEqual(result.document.blocks[1], document.blocks[1])
        XCTAssertEqual(result.selection, OutlineTextCursor(
            blockID: result.document.blocks[3].id,
            offset: 5
        ))
    }

    func testPastePlainTextDoesNotRevealOrReparentRowsForLiteralTabs() throws {
        let outerID = OutlineBlockID(rawValue: "outer")
        let scopeID = OutlineBlockID(rawValue: "scope")
        let foldedID = OutlineBlockID(rawValue: "folded")
        let nestedID = OutlineBlockID(rawValue: "nested")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: outerID, kind: .heading, level: 0, text: "Outer"),
            OutlineTextBlock(id: scopeID, kind: .heading, level: 1, text: "Scope"),
            OutlineTextBlock(id: foldedID, kind: .heading, level: 2, text: "Folded"),
            OutlineTextBlock(id: nestedID, kind: .heading, level: 3, text: "Nested"),
            OutlineTextBlock(kind: .body, level: 4, text: "Hidden"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 4, text: "Tail", bodyDisplayIndent: 2)
        ])
        let scope = OutlineEditorScope.headingSubtree(scopeID)
        let collapsedIDs: Set<OutlineBlockID> = [outerID, foldedID, nestedID]
        let rows = OutlineDocumentModel(textDocument: document)
            .visibleRows(scope: scope, collapsedIDs: collapsedIDs)
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 0))
        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "\t\tXY",
            into: document,
            visibleRows: rows,
            collapsedIDs: collapsedIDs,
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))

        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: bodyID, offset: 4))
        XCTAssertTrue(result.revealIDs.isEmpty)
        XCTAssertEqual(result.document.blocks.last?.bodyDisplayIndent, 2)
        XCTAssertEqual(result.document.blocks.last?.text, "\t\tXYTail")
        let nextRows = OutlineDocumentModel(textDocument: result.document)
            .visibleRows(scope: scope, collapsedIDs: collapsedIDs.subtracting(result.revealIDs))
        let nextProjection = OutlineTextViewProjection(visibleRows: nextRows)
        XCTAssertEqual(nextProjection.utf16Location(for: bodyID, offset: 4),
                       "Scope\nFolded\n\t\tXY".utf16.count)
    }

    func testPastePlainTextRetainsLiteralTabsInHeading() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "\t😀",
            into: document,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: NSRange(location: 0, length: 0)
        ))

        XCTAssertEqual(result.document.blocks.first?.text, "\t😀Heading")
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: headingID, offset: 2))
    }

    func testPastePlainTextReplacesTextFragmentSelection() throws {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "abcdef")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let start = try XCTUnwrap(projection.utf16Location(for: id, offset: 1))
        let end = try XCTUnwrap(projection.utf16Location(for: id, offset: 4))

        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "XY",
            into: document,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: NSRange(location: start, length: end - start)
        ))

        XCTAssertEqual(result.document.blocks.map(\.text), ["aXYef"])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: id, offset: 3))
    }

    func testPastePlainTextReplacesMixedSelectionAsProjectionText() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "C")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let headingLine = projection.lineIndices[0]
        let bodyLine = projection.lineIndices[1]
        let selectedRange = NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )

        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "plain",
            into: document,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: selectedRange
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["plaindy", "C"])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: headingID, offset: "plain".count))
    }

    func testPastePlainTextIntoCollapsedHeadingKeepsHiddenDescendants() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let hiddenID = OutlineBlockID(rawValue: "hidden")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: hiddenID, kind: .body, level: 1, text: "hidden"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [headingID])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: headingID, offset: 1))

        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "!",
            into: document,
            visibleRows: rows,
            collapsedIDs: [headingID],
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))

        XCTAssertEqual(result.document.blocks.map(\.id), [headingID, hiddenID, nextID])
        XCTAssertEqual(result.document.blocks.map(\.text), ["A!", "hidden", "B"])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: headingID, offset: 2))
    }

    func testPastePlainTextWithNewlineIntoCollapsedHeadingAppendsBodyRowsAfterHiddenDescendants() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let hiddenID = OutlineBlockID(rawValue: "hidden")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: hiddenID, kind: .body, level: 1, text: "hidden"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])
        let collapsedIDs: Set<OutlineBlockID> = [headingID]
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: collapsedIDs)
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: headingID, offset: 1))

        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            "!\nInserted",
            into: document,
            visibleRows: rows,
            collapsedIDs: collapsedIDs,
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))

        XCTAssertEqual(
            result.document.blocks.map(\.id),
            [headingID, hiddenID, result.document.blocks[2].id, result.document.blocks[3].id, nextID]
        )
        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .body, .body, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 1, 1, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "hidden", "!", "Inserted", "B"])
        XCTAssertEqual(result.revealIDs, [headingID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: result.document.blocks[3].id, offset: "Inserted".count))
    }

    func testStructuredMarkdownPasteIgnoresTextFragmentSelection() {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "body")
        ])

        XCTAssertNil(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "#Pasted",
            into: document,
            replacing: [
                .textFragment(OutlineTextSelectionFragment(blockID: id, range: 0..<2))
            ]
        ))
    }

    func testAppStructuredBodyOnlyFragmentRetainsRelativeIndentation() throws {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "body")
        ])

        let result = try XCTUnwrap(OutlineTextPasteCommand.pasteStructuredMarkdown(
            "\t\tFirst\n\t\t\tSecond",
            into: document,
            after: id
        ))
        XCTAssertEqual(result.document.blocks.map(\.text), ["body", "First", "Second"])
        XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), [0, 0, 1])
    }

    func testDocumentCommandSplitsBodyBlockAtCursor() throws {
        let id = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .body, level: 0, text: "AlphaBeta")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.splitBlock(
            in: document,
            at: OutlineTextCursor(blockID: id, offset: 5)
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.body, .body])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["Alpha", "Beta"])
        XCTAssertEqual(result.document.blocks.first?.id, id)
        XCTAssertEqual(result.selection.blockID, result.document.blocks[1].id)
        XCTAssertEqual(result.selection.offset, 0)
    }

    func testDocumentCommandSplitsHeadingEndIntoBodyBlock() throws {
        let id = OutlineBlockID(rawValue: "heading")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: id, kind: .heading, level: 1, text: "Heading")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.splitBlock(
            in: document,
            at: OutlineTextCursor(blockID: id, offset: 7)
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body])
        XCTAssertEqual(result.document.blocks.map(\.level), [1, 2])
        XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), [0, 2])
        XCTAssertEqual(result.document.blocks.map(\.text), ["Heading", ""])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[1].id)
    }

    func testDocumentCommandSplitsCollapsedHeadingAfterSection() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.splitBlock(
            in: document,
            at: OutlineTextCursor(blockID: headingID, offset: 1),
            collapsedIDs: [headingID]
        ))

        XCTAssertEqual(result.document.blocks.map(\.kind), [.heading, .body, .heading, .heading])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 0, 0])
        XCTAssertEqual(result.document.blocks.map(\.text), ["A", "body", "", "B"])
        XCTAssertEqual(result.selection.blockID, result.document.blocks[2].id)
    }

    func testDocumentCommandMergesVisibleRowsBackwardAndForward() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let thirdID = OutlineBlockID(rawValue: "third")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
            OutlineTextBlock(id: secondID, kind: .body, level: 0, text: "B"),
            OutlineTextBlock(id: thirdID, kind: .body, level: 0, text: "C")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        let backward = try XCTUnwrap(OutlineDocumentCommand.mergeBackward(
            in: document,
            visibleRows: rows,
            at: OutlineTextCursor(blockID: secondID, offset: 0)
        ))
        XCTAssertEqual(backward.document.blocks.map(\.text), ["AB", "C"])
        XCTAssertEqual(backward.selection, OutlineTextCursor(blockID: firstID, offset: 1))

        let nextRows = OutlineDocumentModel(textDocument: backward.document).visibleRows(collapsedIDs: [])
        let forward = try XCTUnwrap(OutlineDocumentCommand.mergeForward(
            in: backward.document,
            visibleRows: nextRows,
            at: OutlineTextCursor(blockID: firstID, offset: 2)
        ))
        XCTAssertEqual(forward.document.blocks.map(\.text), ["ABC"])
        XCTAssertEqual(forward.selection, OutlineTextCursor(blockID: firstID, offset: 2))
    }

    func testDocumentCommandIndentsAndOutdentsHeadingSection() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: secondID, kind: .heading, level: 0, text: "B"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])

        let indented = try XCTUnwrap(OutlineDocumentCommand.indent(
            in: document,
            at: OutlineTextCursor(blockID: secondID, offset: 1)
        ))
        XCTAssertEqual(indented.document.blocks.map(\.level), [0, 1, 2])
        XCTAssertEqual(indented.selection, OutlineTextCursor(blockID: secondID, offset: 1))

        let outdented = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: indented.document,
            at: indented.selection
        ))
        XCTAssertEqual(outdented.document.blocks.map(\.level), [0, 0, 1])
        XCTAssertEqual(outdented.selection, OutlineTextCursor(blockID: secondID, offset: 1))
    }

    func testDocumentCommandIndentsBodyIntoHeadingContextAndPromotesOutdentAtMinimum() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "body")
        ])

        let indented = try XCTUnwrap(OutlineDocumentCommand.indent(
            in: document,
            at: OutlineTextCursor(blockID: bodyID, offset: 4)
        ))
        XCTAssertEqual(indented.document.blocks.map(\.level), [0, 1])
        XCTAssertEqual(indented.document.blocks.map(\.bodyDisplayIndent), [0, 1])
        XCTAssertEqual(indented.selection, OutlineTextCursor(blockID: bodyID, offset: 4))

        let promoted = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: indented.document,
            at: indented.selection
        ))
        XCTAssertEqual(promoted.document.blocks.map(\.kind), [.heading, .heading])
        XCTAssertEqual(promoted.document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(promoted.document.blocks.map(\.bodyDisplayIndent), [0, 0])
        XCTAssertEqual(promoted.selection, OutlineTextCursor(blockID: bodyID, offset: 4))
    }

    func testDocumentCommandOutdentsBodyExtraIndentToOwningHeadingMinimum() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body", bodyDisplayIndent: 2)
        ])

        let outdented = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            at: OutlineTextCursor(blockID: bodyID, offset: 4)
        ))
        XCTAssertEqual(outdented.document.blocks.map(\.level), [0, 1])
        XCTAssertEqual(outdented.document.blocks.map(\.bodyDisplayIndent), [0, 1])
        XCTAssertEqual(outdented.selection, OutlineTextCursor(blockID: bodyID, offset: 4))
    }

    func testDocumentCommandPromotesBodyOutdentAtOwningHeadingMinimum() throws {
        let parentID = OutlineBlockID(rawValue: "parent")
        let parentBodyID = OutlineBlockID(rawValue: "parent-body")
        let childID = OutlineBlockID(rawValue: "child")
        let childBodyID = OutlineBlockID(rawValue: "child-body")
        let trailingBodyID = OutlineBlockID(rawValue: "trailing-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: parentBodyID, kind: .body, level: 1, text: "B", bodyDisplayIndent: 1),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "C"),
            OutlineTextBlock(id: childBodyID, kind: .body, level: 2, text: "D", bodyDisplayIndent: 2),
            OutlineTextBlock(id: trailingBodyID, kind: .body, level: 1, text: "E", bodyDisplayIndent: 1)
        ])

        let parentBodyPromoted = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            at: OutlineTextCursor(blockID: parentBodyID, offset: 1)
        ))
        XCTAssertEqual(parentBodyPromoted.document.blocks.map(\.kind), [.heading, .heading, .heading, .body, .body])
        XCTAssertEqual(parentBodyPromoted.document.blocks.map(\.level), [0, 0, 1, 2, 2])
        XCTAssertEqual(parentBodyPromoted.document.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 2, 1])

        let childBodyPromoted = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            at: OutlineTextCursor(blockID: childBodyID, offset: 1)
        ))
        XCTAssertEqual(childBodyPromoted.document.blocks.map(\.kind), [.heading, .body, .heading, .heading, .body])
        XCTAssertEqual(childBodyPromoted.document.blocks.map(\.level), [0, 1, 1, 1, 2])
        XCTAssertEqual(childBodyPromoted.document.blocks.map(\.bodyDisplayIndent), [0, 1, 0, 0, 1])

        let trailingBodyPromoted = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            at: OutlineTextCursor(blockID: trailingBodyID, offset: 1)
        ))
        XCTAssertEqual(trailingBodyPromoted.document.blocks.map(\.kind), [.heading, .body, .heading, .body, .heading])
        XCTAssertEqual(trailingBodyPromoted.document.blocks.map(\.level), [0, 1, 1, 2, 0])
        XCTAssertEqual(trailingBodyPromoted.document.blocks.map(\.bodyDisplayIndent), [0, 1, 0, 2, 0])
    }

    func testDocumentCommandPromotesMiddleBodyToOwningHeadingLevel() throws {
        let parentID = OutlineBlockID(rawValue: "parent")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let promotedID = OutlineBlockID(rawValue: "promoted")
        let trailingBodyID = OutlineBlockID(rawValue: "trailing-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 1, text: "B", bodyDisplayIndent: 1),
            OutlineTextBlock(id: promotedID, kind: .body, level: 1, text: "C", bodyDisplayIndent: 1),
            OutlineTextBlock(id: trailingBodyID, kind: .body, level: 1, text: "D", bodyDisplayIndent: 1)
        ])

        let promoted = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            at: OutlineTextCursor(blockID: promotedID, offset: 1)
        ))
        XCTAssertEqual(promoted.document.blocks.map(\.kind), [.heading, .body, .heading, .body])
        XCTAssertEqual(promoted.document.blocks.map(\.level), [0, 1, 0, 1])
        XCTAssertEqual(promoted.document.blocks.map(\.bodyDisplayIndent), [0, 1, 0, 1])
        XCTAssertEqual(promoted.document.blocks.map(\.text), ["A", "B", "C", "D"])
        XCTAssertEqual(promoted.selection, OutlineTextCursor(blockID: promotedID, offset: 1))
    }

    func testDocumentCommandIndentsSelectedHeadingRowsWithoutDoubleShiftingDescendants() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "B"),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 2, text: "body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "C")
        ])

        let updated = try XCTUnwrap(OutlineDocumentCommand.indent(
            in: document,
            rowIDs: [parentID, childID, bodyID]
        ))

        XCTAssertEqual(updated.blocks.map(\.id), [firstID, parentID, childID, bodyID, nextID])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 1, 2, 3, 0])
        XCTAssertEqual(updated.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 3, 0])
    }

    func testDocumentCommandOutdentsSelectedHeadingRowsWithoutDoubleShiftingDescendants() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let bodyID = OutlineBlockID(rawValue: "body")
        let siblingID = OutlineBlockID(rawValue: "sibling")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(id: parentID, kind: .heading, level: 1, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .heading, level: 2, text: "Child"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 3, text: "body"),
            OutlineTextBlock(id: siblingID, kind: .heading, level: 1, text: "Sibling")
        ])

        let updated = try XCTUnwrap(OutlineDocumentCommand.outdent(
            in: document,
            rowIDs: [parentID, childID, bodyID]
        ))

        XCTAssertEqual(updated.blocks.map(\.id), [rootID, parentID, childID, bodyID, siblingID])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 0, 1, 2, 1])
        XCTAssertEqual(updated.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 2, 0])
    }

    func testDocumentCommandIndentsSelectedBodyRowsTogether() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let secondBodyID = OutlineBlockID(rawValue: "second-body")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 0, text: "one", bodyDisplayIndent: 0),
            OutlineTextBlock(id: secondBodyID, kind: .body, level: 0, text: "two", bodyDisplayIndent: 1),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])

        let updated = try XCTUnwrap(OutlineDocumentCommand.indent(
            in: document,
            rowIDs: [firstBodyID, secondBodyID]
        ))

        XCTAssertEqual(updated.blocks.map(\.level), [0, 1, 1, 0])
        XCTAssertEqual(updated.blocks.map(\.bodyDisplayIndent), [0, 1, 2, 0])
    }

    func testDocumentCommandTogglesBodyRowsToHeadingsAndKeepsPlainText() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let secondBodyID = OutlineBlockID(rawValue: "second-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 1, text: "\tOne"),
            OutlineTextBlock(id: secondBodyID, kind: .body, level: 1, text: "% Two")
        ])

        let updated = try XCTUnwrap(OutlineDocumentCommand.toggleHeading(
            in: document,
            rowIDs: [firstBodyID, secondBodyID],
            collapsedIDs: []
        ))

        XCTAssertEqual(updated.blocks.map(\.kind), [.heading, .heading, .heading])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 1, 1])
        XCTAssertEqual(updated.blocks.map(\.text), ["A", "\tOne", "% Two"])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(updated), "#A\n#\t\\\tOne\n#\t% Two")
    }

    func testDocumentCommandTogglesHeadingRowsToBodiesAndNormalizesBodyContext() throws {
        let parentID = OutlineBlockID(rawValue: "parent")
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: headingID, kind: .heading, level: 1, text: "B"),
            OutlineTextBlock(id: childID, kind: .body, level: 2, text: "child")
        ])

        let updated = try XCTUnwrap(OutlineDocumentCommand.toggleHeading(
            in: document,
            rowIDs: [headingID],
            collapsedIDs: []
        ))

        XCTAssertEqual(updated.blocks.map(\.kind), [.heading, .body, .body])
        XCTAssertEqual(updated.blocks.map(\.level), [0, 1, 1])
        XCTAssertEqual(updated.blocks.map(\.bodyDisplayIndent), [0, 1, 2])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(updated), "#A\n\tB\n\t\tchild")
    }

    func testDocumentCommandToggleHeadingRejectsMixedKinds() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])

        XCTAssertNil(OutlineDocumentCommand.toggleHeading(
            in: document,
            rowIDs: [headingID, bodyID],
            collapsedIDs: []
        ))
        XCTAssertFalse(OutlineDocumentCommand.canToggleHeading(
            in: document,
            rowIDs: [headingID, bodyID],
            collapsedIDs: []
        ))
    }

    func testDocumentCommandToggleHeadingRejectsCollapsedHeadingWithChildren() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "child")
        ])

        XCTAssertNil(OutlineDocumentCommand.toggleHeading(
            in: document,
            rowIDs: [headingID],
            collapsedIDs: [headingID]
        ))
        XCTAssertFalse(OutlineDocumentCommand.canToggleHeading(
            in: document,
            rowIDs: [headingID],
            collapsedIDs: [headingID]
        ))
    }

    func testDocumentCommandMovesNormalizedHeadingRootsAsChildSiblings() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let childBodyID = OutlineBlockID(rawValue: "child-body")
        let siblingID = OutlineBlockID(rawValue: "sibling")
        let deepID = OutlineBlockID(rawValue: "deep")
        let targetID = OutlineBlockID(rawValue: "target")
        let targetBodyID = OutlineBlockID(rawValue: "target-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(id: parentID, kind: .heading, level: 1, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .heading, level: 2, text: "Child"),
            OutlineTextBlock(id: childBodyID, kind: .body, level: 3, text: "Child body", bodyDisplayIndent: 3),
            OutlineTextBlock(id: siblingID, kind: .heading, level: 1, text: "Sibling"),
            OutlineTextBlock(id: deepID, kind: .heading, level: 2, text: "Deep"),
            OutlineTextBlock(id: targetID, kind: .heading, level: 0, text: "Target"),
            OutlineTextBlock(id: targetBodyID, kind: .body, level: 1, text: "Target body")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [childID, parentID, deepID],
            destination: .asChild(of: targetID)
        ))

        XCTAssertEqual(
            result.document.blocks.map(\.id),
            [rootID, siblingID, targetID, targetBodyID, parentID, childID, childBodyID, deepID]
        )
        XCTAssertEqual(result.movedHeadingIDs, [parentID, deepID])
        XCTAssertEqual(result.document.blocks.map(\.kind), [
            .heading, .heading, .heading, .body, .heading, .heading, .body, .heading
        ])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 0, 1, 1, 2, 3, 1])
        XCTAssertEqual(result.document.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 1, 0, 0, 3, 0])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: parentID, offset: 0))
        XCTAssertEqual(result.revealIDs, [targetID])
    }

    func testDocumentCommandMovesHeadingAsFirstChildBeforeExistingChildren() throws {
        let headingAID = OutlineBlockID(rawValue: "a")
        let headingBID = OutlineBlockID(rawValue: "b")
        let headingCID = OutlineBlockID(rawValue: "c")
        let headingDID = OutlineBlockID(rawValue: "d")
        let headingEID = OutlineBlockID(rawValue: "e")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingAID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: headingBID, kind: .heading, level: 0, text: "B"),
            OutlineTextBlock(id: headingCID, kind: .heading, level: 1, text: "C"),
            OutlineTextBlock(id: headingDID, kind: .heading, level: 1, text: "D"),
            OutlineTextBlock(id: headingEID, kind: .heading, level: 1, text: "E")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [headingAID],
            destination: .asChild(of: headingBID)
        ))

        XCTAssertEqual(
            result.document.blocks.map(\.id),
            [headingBID, headingAID, headingCID, headingDID, headingEID]
        )
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1, 1, 1, 1])
        XCTAssertEqual(result.movedHeadingIDs, [headingAID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: headingAID, offset: 0))
        XCTAssertEqual(result.revealIDs, [headingBID])
    }

    func testDocumentCommandMovesAdjacentFollowingHeadingAsChild() throws {
        let headingAID = OutlineBlockID(rawValue: "a")
        let headingBID = OutlineBlockID(rawValue: "b")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingAID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: headingBID, kind: .heading, level: 0, text: "B")
        ])

        let result = try XCTUnwrap(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [headingBID],
            destination: .asChild(of: headingAID)
        ))

        XCTAssertEqual(result.document.blocks.map(\.id), [headingAID, headingBID])
        XCTAssertEqual(result.document.blocks.map(\.level), [0, 1])
        XCTAssertEqual(result.movedHeadingIDs, [headingBID])
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: headingBID, offset: 0))
        XCTAssertEqual(result.revealIDs, [headingAID])
    }

    func testDocumentCommandMovesHeadingRootsBeforeAndAfterTargets() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let movingID = OutlineBlockID(rawValue: "moving")
        let movingBodyID = OutlineBlockID(rawValue: "moving-body")
        let targetID = OutlineBlockID(rawValue: "target")
        let lastID = OutlineBlockID(rawValue: "last")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstID, kind: .heading, level: 0, text: "First"),
            OutlineTextBlock(id: movingID, kind: .heading, level: 2, text: "Moving"),
            OutlineTextBlock(id: movingBodyID, kind: .body, level: 3, text: "Body", bodyDisplayIndent: 3),
            OutlineTextBlock(id: targetID, kind: .heading, level: 1, text: "Target"),
            OutlineTextBlock(id: lastID, kind: .heading, level: 0, text: "Last")
        ])

        let before = try XCTUnwrap(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [movingID],
            destination: .before(targetID)
        ))
        XCTAssertEqual(before.document.blocks.map(\.id), [firstID, movingID, movingBodyID, targetID, lastID])
        XCTAssertEqual(before.document.blocks.map(\.level), [0, 1, 2, 1, 0])
        XCTAssertEqual(before.document.blocks.map(\.bodyDisplayIndent), [0, 0, 2, 0, 0])

        let after = try XCTUnwrap(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [movingID],
            destination: .after(lastID)
        ))
        XCTAssertEqual(after.document.blocks.map(\.id), [firstID, targetID, lastID, movingID, movingBodyID])
        XCTAssertEqual(after.document.blocks.map(\.level), [0, 1, 0, 0, 1])
        XCTAssertEqual(after.document.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 0, 1])
    }

    func testDocumentCommandMoveHeadingRejectsDescendantTargetAndNoOp() {
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let siblingID = OutlineBlockID(rawValue: "sibling")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: siblingID, kind: .heading, level: 0, text: "Sibling")
        ])

        XCTAssertNil(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [parentID],
            destination: .asChild(of: childID)
        ))
        XCTAssertNil(OutlineDocumentCommand.moveHeadingSections(
            in: document,
            sourceHeadingIDs: [parentID],
            destination: .before(siblingID)
        ))
    }

    func testDocumentCommandTogglesAndPersistsFoldState() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body")
        ])

        let collapsed = try XCTUnwrap(OutlineDocumentCommand.toggleFold(
            in: document,
            collapsedIDs: [],
            at: OutlineTextCursor(blockID: headingID, offset: 1)
        ))
        XCTAssertEqual(collapsed.collapsedIDs, [headingID])
        XCTAssertEqual(collapsed.document.fileFormatVersion, .version1)
        XCTAssertEqual(
            collapsed.document.blocks.map(\.attributes.foldState),
            [.collapsed, nil]
        )
        XCTAssertEqual(
            MarkdownOutlineEncoder.encode(collapsed.document),
            "com.roboc.outline.version=1\n#- A\n\tbody"
        )

        let expanded = try XCTUnwrap(OutlineDocumentCommand.toggleFold(
            in: collapsed.document,
            collapsedIDs: collapsed.collapsedIDs,
            at: collapsed.selection
        ))
        XCTAssertEqual(expanded.collapsedIDs, [])
        XCTAssertEqual(expanded.document.fileFormatVersion, .version1)
        XCTAssertEqual(
            expanded.document.blocks.map(\.attributes.foldState),
            [nil, nil]
        )
    }

    func testDocumentCommandSetsFoldStateForMenuCommands() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body")
        ])
        let cursor = OutlineTextCursor(blockID: headingID, offset: 1)

        let collapsed = try XCTUnwrap(OutlineDocumentCommand.setFold(
            in: document,
            collapsedIDs: [],
            at: cursor,
            collapsed: true
        ))
        XCTAssertEqual(collapsed.collapsedIDs, [headingID])
        XCTAssertEqual(collapsed.selection, cursor)
        XCTAssertEqual(
            collapsed.document.blocks[0].attributes.foldState,
            .collapsed
        )

        let expanded = try XCTUnwrap(OutlineDocumentCommand.setFold(
            in: collapsed.document,
            collapsedIDs: collapsed.collapsedIDs,
            at: cursor,
            collapsed: false
        ))
        XCTAssertEqual(expanded.collapsedIDs, [])
        XCTAssertEqual(expanded.selection, cursor)
        XCTAssertNil(expanded.document.blocks[0].attributes.foldState)
    }

    func testFoldPlanUsesFirstIndependentHeadingStateForBatchAction() throws {
        let firstHeadingID = OutlineBlockID(rawValue: "first-heading")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let secondHeadingID = OutlineBlockID(rawValue: "second-heading")
        let secondBodyID = OutlineBlockID(rawValue: "second-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstHeadingID, kind: .heading, level: 0, text: "First"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 1, text: "first body"),
            OutlineTextBlock(id: secondHeadingID, kind: .heading, level: 0, text: "Second"),
            OutlineTextBlock(id: secondBodyID, kind: .body, level: 1, text: "second body")
        ])
        let collapsedIDs: Set<OutlineBlockID> = [secondHeadingID]
        let visibleRows = OutlineDocumentModel(textDocument: document)
            .visibleRows(collapsedIDs: collapsedIDs)

        let plan = try XCTUnwrap(OutlineDocumentCommand.foldPlan(
            in: document,
            visibleRows: visibleRows,
            selectedRowIDs: [firstHeadingID, secondHeadingID],
            collapsedIDs: collapsedIDs
        ))

        XCTAssertEqual(plan.headingIDs, [firstHeadingID, secondHeadingID])
        XCTAssertTrue(plan.collapsed)

        let result = try XCTUnwrap(OutlineDocumentCommand.setFold(
            in: document,
            collapsedIDs: collapsedIDs,
            headingIDs: plan.headingIDs,
            collapsed: plan.collapsed
        ))
        XCTAssertEqual(result.collapsedIDs, [firstHeadingID, secondHeadingID])
        XCTAssertEqual(
            result.document.blocks.map(\.attributes.foldState),
            [.collapsed, nil, .collapsed, nil]
        )
    }

    func testFoldPlanExpandsAllWhenFirstIndependentHeadingIsCollapsed() throws {
        let firstHeadingID = OutlineBlockID(rawValue: "first-heading")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let secondHeadingID = OutlineBlockID(rawValue: "second-heading")
        let secondBodyID = OutlineBlockID(rawValue: "second-body")
        var document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstHeadingID, kind: .heading, level: 0, text: "First"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 1, text: "first body"),
            OutlineTextBlock(id: secondHeadingID, kind: .heading, level: 0, text: "Second"),
            OutlineTextBlock(id: secondBodyID, kind: .body, level: 1, text: "second body")
        ])
        document.setHeadingCollapsed(true, ids: [firstHeadingID])
        let collapsedIDs: Set<OutlineBlockID> = [firstHeadingID]
        let visibleRows = OutlineDocumentModel(textDocument: document)
            .visibleRows(collapsedIDs: collapsedIDs)

        let plan = try XCTUnwrap(OutlineDocumentCommand.foldPlan(
            in: document,
            visibleRows: visibleRows,
            selectedRowIDs: [firstHeadingID, secondHeadingID],
            collapsedIDs: collapsedIDs
        ))

        XCTAssertEqual(plan.headingIDs, [firstHeadingID, secondHeadingID])
        XCTAssertFalse(plan.collapsed)

        let result = try XCTUnwrap(OutlineDocumentCommand.setFold(
            in: document,
            collapsedIDs: collapsedIDs,
            headingIDs: plan.headingIDs,
            collapsed: plan.collapsed
        ))
        XCTAssertEqual(result.collapsedIDs, [])
        XCTAssertEqual(
            result.document.blocks.map(\.attributes.foldState),
            [nil, nil, nil, nil]
        )
    }

    func testFoldPlanKeepsOnlySelectedParentAndPreservesDescendantStates() throws {
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let grandchildID = OutlineBlockID(rawValue: "grandchild")
        let bodyID = OutlineBlockID(rawValue: "body")
        var document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: grandchildID, kind: .heading, level: 2, text: "Grandchild"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 3, text: "body")
        ])
        document.setHeadingCollapsed(true, ids: [childID])
        let collapsedIDs: Set<OutlineBlockID> = [childID]
        let visibleRows = OutlineDocumentModel(textDocument: document)
            .visibleRows(collapsedIDs: collapsedIDs)

        let plan = try XCTUnwrap(OutlineDocumentCommand.foldPlan(
            in: document,
            visibleRows: visibleRows,
            selectedRowIDs: visibleRows.map(\.id),
            collapsedIDs: collapsedIDs
        ))

        XCTAssertEqual(plan.headingIDs, [parentID])
        XCTAssertTrue(plan.collapsed)

        let result = try XCTUnwrap(OutlineDocumentCommand.setFold(
            in: document,
            collapsedIDs: collapsedIDs,
            headingIDs: plan.headingIDs,
            collapsed: plan.collapsed
        ))
        XCTAssertEqual(result.collapsedIDs, [parentID, childID])
        XCTAssertEqual(
            result.document.blocks.map(\.attributes.foldState),
            [.collapsed, .collapsed, nil, nil]
        )
    }

    func testFoldPlanMapsSelectedBodyToItsContainingHeading() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let childHeadingID = OutlineBlockID(rawValue: "child-heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "Root"),
            OutlineTextBlock(id: childHeadingID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 2, text: "body")
        ])
        let visibleRows = OutlineDocumentModel(textDocument: document)
            .visibleRows(collapsedIDs: [])

        let plan = try XCTUnwrap(OutlineDocumentCommand.foldPlan(
            in: document,
            visibleRows: visibleRows,
            selectedRowIDs: [bodyID],
            collapsedIDs: []
        ))

        XCTAssertEqual(plan, OutlineFoldPlan(headingIDs: [childHeadingID], collapsed: true))
    }

    func testFoldSelectionResolverKeepsSelectAllAcrossProjectionChanges() {
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body")
        ])
        let model = OutlineDocumentModel(textDocument: document)
        let expandedRows = model.visibleRows(collapsedIDs: [])
        let collapsedRows = model.visibleRows(collapsedIDs: [parentID])
        let expandedSelection = OutlineTextEditorSelection(
            cursor: nil,
            segments: expandedRows.map { .wholeRow($0.id) }
        )

        let afterCollapse = OutlineFoldSelectionResolver.selection(
            afterFolding: expandedSelection,
            previousVisibleRows: expandedRows,
            nextVisibleRows: collapsedRows,
            targetHeadingIDs: [parentID]
        )
        XCTAssertEqual(
            afterCollapse,
            OutlineTextEditorSelection(cursor: nil, segments: [.wholeRow(parentID)])
        )

        let afterExpand = OutlineFoldSelectionResolver.selection(
            afterFolding: afterCollapse,
            previousVisibleRows: collapsedRows,
            nextVisibleRows: expandedRows,
            targetHeadingIDs: [parentID]
        )
        XCTAssertEqual(afterExpand, expandedSelection)
    }

    func testFoldSelectionResolverMovesHiddenBodyCursorToTargetHeading() {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let model = OutlineDocumentModel(textDocument: document)

        let result = OutlineFoldSelectionResolver.selection(
            afterFolding: OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: bodyID, offset: 2),
                segments: []
            ),
            previousVisibleRows: model.visibleRows(collapsedIDs: []),
            nextVisibleRows: model.visibleRows(collapsedIDs: [headingID]),
            targetHeadingIDs: [headingID]
        )

        XCTAssertEqual(
            result,
            OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: headingID, offset: 0),
                segments: []
            )
        )
    }

    func testFoldCommandUpdatesProjectionAndRestoresHeadingSelection() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let childID = OutlineBlockID(rawValue: "child")
        let nextID = OutlineBlockID(rawValue: "next")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "B")
        ])

        let folded = try XCTUnwrap(OutlineDocumentCommand.toggleFold(
            in: document,
            collapsedIDs: [],
            at: OutlineTextCursor(blockID: headingID, offset: 1)
        ))
        let rows = OutlineDocumentModel(textDocument: folded.document)
            .visibleRows(collapsedIDs: folded.collapsedIDs)
        let projection = OutlineTextViewProjection(visibleRows: rows)

        XCTAssertEqual(rows.map(\.id), [headingID, nextID])
        XCTAssertEqual(projection.string, "A\nB")
        XCTAssertEqual(projection.utf16Location(for: folded.selection.blockID, offset: folded.selection.offset), 1)
    }

    func testScopedVisibleRowsUseHeadingSubtreeAndRelativeIndent() {
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let bodyID = OutlineBlockID(rawValue: "body")
        let siblingID = OutlineBlockID(rawValue: "sibling")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .heading, level: 1, text: "Child"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 2, text: "Body", bodyDisplayIndent: 2),
            OutlineTextBlock(id: siblingID, kind: .heading, level: 1, text: "Sibling")
        ])

        let resolvedScope = OutlineDocumentModel(textDocument: document).resolvedEditorScope(
            .headingSubtree(childID),
            collapsedIDs: []
        )

        XCTAssertEqual(resolvedScope.rootHeadingID, childID)
        XCTAssertEqual(resolvedScope.rootHeadingLevel, 1)
        XCTAssertEqual(resolvedScope.contentRange, 1..<3)
        XCTAssertEqual(resolvedScope.rows.map(\.id), [childID, bodyID])
        XCTAssertEqual(resolvedScope.rows.map(\.visualIndentLevel), [0, 1])
    }

    func testDisclosureGlyphIsShownOnlyForHeadingsWithChildren() {
        let parentID = OutlineBlockID(rawValue: "parent")
        let childID = OutlineBlockID(rawValue: "child")
        let leafID = OutlineBlockID(rawValue: "leaf")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: parentID, kind: .heading, level: 0, text: "Parent"),
            OutlineTextBlock(id: childID, kind: .body, level: 1, text: "body"),
            OutlineTextBlock(id: leafID, kind: .heading, level: 0, text: "Leaf")
        ])

        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        XCTAssertEqual(rows.map(\.id), [parentID, childID, leafID])
        XCTAssertEqual(rows.map(\.showsDisclosureGlyph), [true, false, false])
    }

    func testIndentingBodyUnderToggledHeadingUpdatesDisclosurePresentation() throws {
        let headingID = OutlineBlockID(rawValue: "aaaaa")
        let bodyID = OutlineBlockID(rawValue: "bbbbb")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .body, level: 0, text: "AAAAA"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "BBBBB"),
            OutlineTextBlock(kind: .body, level: 0, text: "CCCCC"),
            OutlineTextBlock(kind: .body, level: 0, text: "DDDDD"),
            OutlineTextBlock(kind: .body, level: 0, text: "EEEEE")
        ])
        let toggled = try XCTUnwrap(OutlineDocumentCommand.toggleHeading(
            in: document,
            rowIDs: [headingID],
            collapsedIDs: []
        ))
        let beforeRows = OutlineDocumentModel(textDocument: toggled)
            .visibleRows(collapsedIDs: [])
        let indented = try XCTUnwrap(OutlineDocumentCommand.indent(
            in: toggled,
            at: OutlineTextCursor(blockID: bodyID, offset: 0)
        ))
        let afterRows = OutlineDocumentModel(textDocument: indented.document)
            .visibleRows(collapsedIDs: [])

        XCTAssertFalse(try XCTUnwrap(beforeRows.first).showsDisclosureGlyph)
        XCTAssertTrue(try XCTUnwrap(afterRows.first).showsDisclosureGlyph)
        XCTAssertNotEqual(
            beforeRows.map(OutlineTextRowPresentation.init),
            afterRows.map(OutlineTextRowPresentation.init)
        )

        let split = try XCTUnwrap(OutlineDocumentCommand.splitBlock(
            in: indented.document,
            at: OutlineTextCursor(blockID: bodyID, offset: "BBBBB".count)
        ))
        let insertedBody = try XCTUnwrap(
            split.document.blocks.first { $0.id == split.selection.blockID }
        )
        XCTAssertEqual(insertedBody.kind, .body)
        XCTAssertEqual(insertedBody.bodyDisplayIndent, 1)
    }

    func testDisclosureGlyphLayoutReservesGutterForTopLevelHeading() {
        let textContainerOriginX: CGFloat = 24

        XCTAssertEqual(
            OutlineDisclosureGlyphLayout.disclosureMinX(
                textContainerOriginX: textContainerOriginX,
                visualIndentLevel: 0
            ),
            textContainerOriginX
        )
        XCTAssertEqual(
            OutlineDisclosureGlyphLayout.textIndent(forVisualIndentLevel: 0),
            OutlineDisclosureGlyphLayout.disclosureSize + OutlineDisclosureGlyphLayout.disclosureTextGap
        )
        XCTAssertEqual(
            OutlineDisclosureGlyphLayout.disclosureMinX(
                textContainerOriginX: textContainerOriginX,
                visualIndentLevel: 1
            ),
            textContainerOriginX + OutlineDisclosureGlyphLayout.indentWidth
        )
    }

    func testMarkedTextUsesFocusedRowTypingAttributes() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let emptyBodyID = OutlineBlockID(rawValue: "empty-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: emptyBodyID, kind: .body, level: 1, text: "")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let bodyLocation = try XCTUnwrap(projection.utf16Location(for: emptyBodyID, offset: 0))
        let textView = OutlineCommandTextView()
        textView.string = projection.string
        textView.typingAttributesProvider = { location in
            guard let lineIndex = projection.lineIndex(containingUTF16Location: location),
                  rows.indices.contains(lineIndex.rowIndex)
            else {
                return [:]
            }

            let paragraphStyle = NSMutableParagraphStyle()
            let indent = OutlineDisclosureGlyphLayout.textIndent(
                forVisualIndentLevel: rows[lineIndex.rowIndex].visualIndentLevel
            )
            paragraphStyle.firstLineHeadIndent = indent
            paragraphStyle.headIndent = indent
            return [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .paragraphStyle: paragraphStyle
            ]
        }
        textView.setSelectedRange(NSRange(location: bodyLocation, length: 0))

        let markedText = NSAttributedString(
            string: "あ",
            attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue]
        )
        textView.setMarkedText(
            markedText,
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        XCTAssertEqual(textView.string, "Heading\nあ")
        let textStorage = try XCTUnwrap(textView.textStorage)
        let paragraphStyle = try XCTUnwrap(
            textStorage.attribute(.paragraphStyle, at: bodyLocation, effectiveRange: nil) as? NSParagraphStyle
        )
        let expectedIndent = OutlineDisclosureGlyphLayout.textIndent(forVisualIndentLevel: rows[1].visualIndentLevel)
        XCTAssertEqual(paragraphStyle.firstLineHeadIndent, expectedIndent)
        XCTAssertEqual(paragraphStyle.headIndent, expectedIndent)
    }

    func testSelectionChangeWaitsForPendingNativeEditProjectionSync() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let emptyBodyID = OutlineBlockID(rawValue: "empty-body")
        let followingBodyID = OutlineBlockID(rawValue: "following-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(
                id: emptyBodyID,
                kind: .body,
                level: 1,
                text: "",
                bodyDisplayIndent: 1
            ),
            OutlineTextBlock(id: followingBodyID, kind: .body, level: 0, text: "Following")
        ])
        var rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        var projection = OutlineTextViewProjection(visibleRows: rows)
        let bodyLocation = try XCTUnwrap(projection.utf16Location(for: emptyBodyID, offset: 0))
        let bodyFont = NSFont.systemFont(ofSize: 18)
        let followingFont = NSFont.systemFont(ofSize: 12)
        var selectionChanges: [OutlineTextEditorSelection] = []
        let coordinator = OutlineTextEditorView.Coordinator(
            onTextChange: { _, _, _ in },
            onSelectionChange: { selectionChanges.append($0) },
            onCommand: { _, _ in false },
            onToggleHeading: { _ in false },
            onToggleFold: { _ in false },
            onClipboardCommand: { _, _, _ in false },
            onUndo: { false },
            onRedo: { false }
        )
        let textView = OutlineCommandTextView()
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = "Heading\nx\nFollowing"
        textView.typingAttributesProvider = { location in
            guard let lineIndex = projection.lineIndex(containingUTF16Location: location),
                  rows.indices.contains(lineIndex.rowIndex)
            else {
                return [:]
            }

            let row = rows[lineIndex.rowIndex]
            let paragraphStyle = NSMutableParagraphStyle()
            let indent = OutlineDisclosureGlyphLayout.textIndent(
                forVisualIndentLevel: row.visualIndentLevel
            )
            paragraphStyle.firstLineHeadIndent = indent
            paragraphStyle.headIndent = indent
            return [
                .font: row.id == emptyBodyID ? bodyFont : followingFont,
                .paragraphStyle: paragraphStyle
            ]
        }
        textView.setSelectedRange(NSRange(location: bodyLocation + 1, length: 0))
        textView.typingAttributes = textView.typingAttributesProvider(bodyLocation)
        textView.pendingDisplayTextEdit = ProjectionTextEdit(
            affectedRange: NSRange(location: bodyLocation, length: 0),
            replacementText: "x"
        )

        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
        )

        XCTAssertTrue(selectionChanges.isEmpty)
        XCTAssertEqual(
            (textView.typingAttributes[.font] as? NSFont)?.pointSize,
            bodyFont.pointSize
        )

        var synchronizedDocument = document
        synchronizedDocument.blocks[1].text = "x"
        rows = OutlineDocumentModel(textDocument: synchronizedDocument)
            .visibleRows(collapsedIDs: [])
        projection = OutlineTextViewProjection(visibleRows: rows)
        textView.visibleRows = rows
        textView.projection = projection
        textView.pendingDisplayTextEdit = nil

        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
        )

        XCTAssertEqual(
            selectionChanges,
            [
                OutlineTextEditorSelection(
                    cursor: OutlineTextCursor(blockID: emptyBodyID, offset: 1),
                    segments: []
                )
            ]
        )
        XCTAssertEqual(
            (textView.typingAttributes[.font] as? NSFont)?.pointSize,
            bodyFont.pointSize
        )
        let paragraphStyle = try XCTUnwrap(
            textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle
        )
        let expectedIndent = OutlineDisclosureGlyphLayout.textIndent(forVisualIndentLevel: 1)
        XCTAssertEqual(paragraphStyle.firstLineHeadIndent, expectedIndent)
        XCTAssertEqual(paragraphStyle.headIndent, expectedIndent)
    }

    func testFirstMarkedCharacterUsesAttributesAtActualReplacementRange() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let emptyHeadingID = OutlineBlockID(rawValue: "empty-heading")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "body"),
            OutlineTextBlock(id: emptyHeadingID, kind: .heading, level: 0, text: "")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let headingLocation = try XCTUnwrap(projection.utf16Location(for: emptyHeadingID, offset: 0))
        let bodyFont = NSFont.systemFont(ofSize: 13)
        let headingFont = NSFont.systemFont(ofSize: 20)
        let textView = OutlineCommandTextView()
        textView.string = projection.string
        textView.typingAttributesProvider = { location in
            guard let lineIndex = projection.lineIndex(containingUTF16Location: location),
                  rows.indices.contains(lineIndex.rowIndex)
            else {
                return [:]
            }
            let row = rows[lineIndex.rowIndex]
            return [.font: row.block.kind == .heading ? headingFont : bodyFont]
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))

        textView.setMarkedText(
            "あ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: headingLocation, length: 0)
        )

        XCTAssertEqual(textView.markedRange(), NSRange(location: headingLocation, length: 1))
        let markedFont = try XCTUnwrap(
            textView.textStorage?.attribute(.font, at: headingLocation, effectiveRange: nil) as? NSFont
        )
        XCTAssertEqual(markedFont.pointSize, headingFont.pointSize)
    }

    func testMarkedTextAtLineStartAppliesParagraphStyleToWholeLine() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView()
        textView.string = projection.string
        let existingHeadingFont = NSFont.systemFont(ofSize: 23)
        textView.textStorage?.addAttribute(
            .font,
            value: existingHeadingFont,
            range: NSRange(location: 0, length: "Heading".utf16.count)
        )
        textView.typingAttributesProvider = { location in
            guard let lineIndex = projection.lineIndex(containingUTF16Location: location),
                  rows.indices.contains(lineIndex.rowIndex)
            else {
                return [:]
            }

            let paragraphStyle = NSMutableParagraphStyle()
            let indent = OutlineDisclosureGlyphLayout.textIndent(
                forVisualIndentLevel: rows[lineIndex.rowIndex].visualIndentLevel
            )
            paragraphStyle.firstLineHeadIndent = indent
            paragraphStyle.headIndent = indent
            return [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .paragraphStyle: paragraphStyle
            ]
        }
        let headingStart = try XCTUnwrap(projection.utf16Location(for: headingID, offset: 0))
        textView.setSelectedRange(NSRange(location: headingStart, length: 0))

        textView.setMarkedText(
            "あ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        XCTAssertEqual(textView.string, "あHeading\nbody")
        let textStorage = try XCTUnwrap(textView.textStorage)
        let markedParagraphStyle = try XCTUnwrap(
            textStorage.attribute(.paragraphStyle, at: headingStart, effectiveRange: nil) as? NSParagraphStyle
        )
        let existingTextParagraphStyle = try XCTUnwrap(
            textStorage.attribute(.paragraphStyle, at: headingStart + 1, effectiveRange: nil) as? NSParagraphStyle
        )
        let existingTextFont = try XCTUnwrap(
            textStorage.attribute(.font, at: headingStart + 1, effectiveRange: nil) as? NSFont
        )
        let expectedIndent = OutlineDisclosureGlyphLayout.textIndent(forVisualIndentLevel: rows[0].visualIndentLevel)
        XCTAssertEqual(markedParagraphStyle.firstLineHeadIndent, expectedIndent)
        XCTAssertEqual(markedParagraphStyle.headIndent, expectedIndent)
        XCTAssertEqual(existingTextParagraphStyle.firstLineHeadIndent, expectedIndent)
        XCTAssertEqual(existingTextParagraphStyle.headIndent, expectedIndent)
        XCTAssertEqual(existingTextFont.fontName, existingHeadingFont.fontName)
        XCTAssertEqual(existingTextFont.pointSize, existingHeadingFont.pointSize)
    }

    func testUpdatingEditorBaseFontPreservesExistingTextFonts() throws {
        let textView = OutlineCommandTextView()
        textView.string = "Heading\nbody"
        let headingFont = NSFont.systemFont(ofSize: 20)
        let bodyFont = NSFont.systemFont(ofSize: 13)
        let textStorage = try XCTUnwrap(textView.textStorage)
        textStorage.addAttribute(.font, value: headingFont, range: NSRange(location: 0, length: 7))
        textStorage.addAttribute(.font, value: bodyFont, range: NSRange(location: 8, length: 4))

        textView.editorBaseFont = NSFont.systemFont(ofSize: 16)

        let preservedHeadingFont = try XCTUnwrap(
            textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        )
        let preservedBodyFont = try XCTUnwrap(
            textStorage.attribute(.font, at: 8, effectiveRange: nil) as? NSFont
        )
        XCTAssertEqual(preservedHeadingFont.pointSize, headingFont.pointSize)
        XCTAssertEqual(preservedBodyFont.pointSize, bodyFont.pointSize)
    }

    func testDisclosureDisplayLineIndicesTrackMarkedTextBeforeProjectionSync() throws {
        let header1ID = OutlineBlockID(rawValue: "header-1")
        let body1ID = OutlineBlockID(rawValue: "body-1")
        let header2ID = OutlineBlockID(rawValue: "header-2")
        let header3ID = OutlineBlockID(rawValue: "header-3")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: header1ID, kind: .heading, level: 0, text: "header 1"),
            OutlineTextBlock(id: body1ID, kind: .body, level: 1, text: "body 1"),
            OutlineTextBlock(kind: .body, level: 1, text: "body 2"),
            OutlineTextBlock(id: header2ID, kind: .heading, level: 0, text: "header 2"),
            OutlineTextBlock(kind: .body, level: 1, text: "body 3"),
            OutlineTextBlock(kind: .body, level: 1, text: "body 4"),
            OutlineTextBlock(id: header3ID, kind: .heading, level: 0, text: "header 3"),
            OutlineTextBlock(kind: .body, level: 1, text: "body 5")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView()
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string

        let body1EndLocation = try XCTUnwrap(projection.utf16Location(for: body1ID, offset: "body 1".count))
        textView.setSelectedRange(NSRange(location: body1EndLocation, length: 0))
        textView.setMarkedText(
            "あ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        XCTAssertEqual(textView.string, """
        header 1
        body 1あ
        body 2
        header 2
        body 3
        body 4
        header 3
        body 5
        """)

        let displayLineIndices = textView.currentDisplayLineIndices()
        let header2Line = try XCTUnwrap(displayLineIndices.first { $0.blockID == header2ID })
        let header3Line = try XCTUnwrap(displayLineIndices.first { $0.blockID == header3ID })
        let nsString = textView.string as NSString

        XCTAssertNotEqual(
            header2Line.lineUTF16Range.lowerBound,
            projection.lineIndices[3].lineUTF16Range.lowerBound
        )
        XCTAssertEqual(
            nsString.substring(with: NSRange(
                location: header2Line.textUTF16Range.lowerBound,
                length: header2Line.textUTF16Range.count
            )),
            "header 2"
        )
        XCTAssertEqual(
            nsString.substring(with: NSRange(
                location: header3Line.textUTF16Range.lowerBound,
                length: header3Line.textUTF16Range.count
            )),
            "header 3"
        )
    }

    func testTextUndoCoalescesConsecutiveTypingIntoSingleUndoStep() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(text: "A", blockID: blockID, cursorOffset: 1)
        let afterFirstInput = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let afterSecondInput = snapshot(text: "ABC", blockID: blockID, cursorOffset: 3)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            changedBlockID: blockID,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(0.2)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: afterFirstInput,
            redoSnapshot: afterSecondInput,
            changedBlockID: blockID,
            actionName: "Edit Text",
            opensUndoGroup: false
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testTextUndoCoalescesWhenSwiftUIStateStillReportsInitialSnapshot() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(text: "A", blockID: blockID, cursorOffset: 1)
        let staleBeforeSecondInput = snapshot(text: "A", blockID: blockID, cursorOffset: 2)
        let afterFirstInput = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let afterSecondInput = snapshot(text: "ABC", blockID: blockID, cursorOffset: 3)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(0.2)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: staleBeforeSecondInput,
            redoSnapshot: afterSecondInput,
            actionName: "Edit Text",
            opensUndoGroup: false
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testTextUndoCoalescesWhenSelectionStateIsTemporarilyMissing() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(text: "A", blockID: blockID, cursorOffset: nil)
        let afterFirstInput = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let beforeSecondInputWithMissingSelection = snapshot(text: "AB", blockID: blockID, cursorOffset: nil)
        let afterSecondInput = snapshot(text: "ABC", blockID: blockID, cursorOffset: 3)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(0.2)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: beforeSecondInputWithMissingSelection,
            redoSnapshot: afterSecondInput,
            actionName: "Edit Text",
            opensUndoGroup: false
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testTextUndoDoesNotCoalesceAfterSelectionMove() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(text: "A", blockID: blockID, cursorOffset: 1)
        let afterFirstInput = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let afterSelectionMove = snapshot(text: "AB", blockID: blockID, cursorOffset: 0)
        let afterSecondInput = snapshot(text: "XAB", blockID: blockID, cursorOffset: 1)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(0.2)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: afterSelectionMove,
            redoSnapshot: afterSecondInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, afterSelectionMove)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testTextUndoDoesNotCoalesceAfterIntervalExpires() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(text: "A", blockID: blockID, cursorOffset: 1)
        let afterFirstInput = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let afterSecondInput = snapshot(text: "ABC", blockID: blockID, cursorOffset: 3)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(coordinator.textCoalescingInterval + 0.1)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: afterFirstInput,
            redoSnapshot: afterSecondInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, afterFirstInput)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testTextUndoDoesNotCoalesceAcrossEditorScopes() {
        let firstHeadingID = OutlineBlockID(rawValue: "first-heading")
        let secondHeadingID = OutlineBlockID(rawValue: "second-heading")
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        coordinator.currentDateProvider = { now }
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = snapshot(
            text: "A",
            blockID: blockID,
            cursorOffset: 1,
            editorScope: .headingSubtree(firstHeadingID)
        )
        let afterFirstInput = snapshot(
            text: "AB",
            blockID: blockID,
            cursorOffset: 2,
            editorScope: .headingSubtree(firstHeadingID)
        )
        let beforeSecondInput = snapshot(
            text: "AB",
            blockID: blockID,
            cursorOffset: 2,
            editorScope: .headingSubtree(secondHeadingID)
        )
        let afterSecondInput = snapshot(
            text: "ABC",
            blockID: blockID,
            cursorOffset: 3,
            editorScope: .headingSubtree(secondHeadingID)
        )

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: afterFirstInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }
        now.addTimeInterval(0.2)
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: beforeSecondInput,
            redoSnapshot: afterSecondInput,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, beforeSecondInput)

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, afterSecondInput)
    }

    func testUndoRedoPreservesMixedApplicationManagedHistoryOrder() {
        let blockID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshots: [OutlineEditorSnapshot] = []

        let initial = snapshot(text: "A", blockID: blockID, cursorOffset: 1)
        let afterTyping = snapshot(text: "AB", blockID: blockID, cursorOffset: 2)
        let afterPasteOrDelete = snapshot(text: "Pasted", blockID: blockID, cursorOffset: 6)
        let afterMoreTyping = snapshot(text: "Pasted!", blockID: blockID, cursorOffset: 7)

        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: initial,
            redoSnapshot: afterTyping,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshots.append(snapshot)
        }
        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: afterTyping,
            redoSnapshot: afterPasteOrDelete,
            actionName: "Paste Text"
        ) { snapshot in
            appliedSnapshots.append(snapshot)
        }
        registerTextChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: afterPasteOrDelete,
            redoSnapshot: afterMoreTyping,
            actionName: "Edit Text"
        ) { snapshot in
            appliedSnapshots.append(snapshot)
        }

        undoManager.undo()
        undoManager.undo()
        undoManager.undo()

        XCTAssertEqual(appliedSnapshots, [
            afterPasteOrDelete,
            afterTyping,
            initial
        ])

        undoManager.redo()
        undoManager.redo()
        undoManager.redo()

        XCTAssertEqual(appliedSnapshots, [
            afterPasteOrDelete,
            afterTyping,
            initial,
            afterTyping,
            afterPasteOrDelete,
            afterMoreTyping
        ])
    }

    func testUndoRedoRestoresSelectionSegmentsForApplicationManagedChanges() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshot: OutlineEditorSnapshot?

        let before = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
                OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
            ]),
            collapsedIDs: [],
            selection: OutlineTextEditorSelection(
                cursor: nil,
                segments: [
                    .wholeRow(headingID),
                    .textFragment(OutlineTextSelectionFragment(blockID: bodyID, range: 0..<2))
                ]
            )
        )
        let after = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "pasted")
            ]),
            collapsedIDs: [],
            selection: OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: bodyID, offset: "pasted".count),
                segments: []
            )
        )

        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: "Paste Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)
        let undoRows = OutlineDocumentModel(textDocument: before.textDocument)
            .visibleRows(collapsedIDs: before.collapsedIDs)
        let undoProjection = OutlineTextViewProjection(visibleRows: undoRows)
        XCTAssertEqual(
            try XCTUnwrap(undoProjection.utf16Range(forSelectionSegments: before.selection.segments)),
            NSRange(location: 0, length: "A\nbo".utf16.count)
        )

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, after)
    }

    func testUndoRedoRestoresFoldStateAndCursorForFoldChanges() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshot: OutlineEditorSnapshot?
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let selection = OutlineTextEditorSelection(
            cursor: OutlineTextCursor(blockID: headingID, offset: 1),
            segments: []
        )
        let before = OutlineEditorSnapshot(
            textDocument: document,
            collapsedIDs: [],
            selection: selection
        )
        var collapsedDocument = document
        collapsedDocument.setHeadingCollapsed(true, ids: [headingID])
        let after = OutlineEditorSnapshot(
            textDocument: collapsedDocument,
            collapsedIDs: [headingID],
            selection: selection
        )

        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: "Toggle Fold"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)
        let undoRows = OutlineDocumentModel(textDocument: before.textDocument)
            .visibleRows(collapsedIDs: before.collapsedIDs)
        XCTAssertEqual(undoRows.map(\.id), [headingID, bodyID])
        let undoProjection = OutlineTextViewProjection(visibleRows: undoRows)
        XCTAssertEqual(
            undoProjection.utf16Location(for: headingID, offset: 1),
            1
        )

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, after)
        XCTAssertEqual(
            after.textDocument.blocks[0].attributes.foldState,
            .collapsed
        )
        let redoRows = OutlineDocumentModel(textDocument: after.textDocument)
            .visibleRows(collapsedIDs: after.collapsedIDs)
        XCTAssertEqual(redoRows.map(\.id), [headingID])
        let redoProjection = OutlineTextViewProjection(visibleRows: redoRows)
        XCTAssertEqual(
            redoProjection.utf16Location(for: headingID, offset: 1),
            1
        )
    }

    func testUndoRedoRestoresCursorAfterMergeChanges() throws {
        let firstID = OutlineBlockID(rawValue: "first")
        let secondID = OutlineBlockID(rawValue: "second")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshot: OutlineEditorSnapshot?
        let before = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "A"),
                OutlineTextBlock(id: secondID, kind: .body, level: 0, text: "B")
            ]),
            collapsedIDs: [],
            selection: OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: secondID, offset: 0),
                segments: []
            )
        )
        let after = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: firstID, kind: .body, level: 0, text: "AB")
            ]),
            collapsedIDs: [],
            selection: OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: firstID, offset: 1),
                segments: []
            )
        )

        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: "Edit Outline"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)
        let undoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: before.textDocument)
                .visibleRows(collapsedIDs: before.collapsedIDs)
        )
        XCTAssertEqual(
            undoProjection.utf16Location(for: secondID, offset: 0),
            "A\n".utf16.count
        )

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, after)
        let redoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: after.textDocument)
                .visibleRows(collapsedIDs: after.collapsedIDs)
        )
        XCTAssertEqual(
            redoProjection.utf16Location(for: firstID, offset: 1),
            1
        )
    }

    func testUndoRedoRestoresCursorAfterPlainTextPasteChanges() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let headingID = OutlineBlockID(rawValue: "heading")
        let scope = OutlineEditorScope.headingSubtree(headingID)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshot: OutlineEditorSnapshot?
        let before = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(kind: .heading, level: 0, text: "Previous heading"),
                OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
                OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "AlphaBeta")
            ]),
            collapsedIDs: [],
            editorScope: scope,
            selection: OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: bodyID, offset: "Alpha".count),
                segments: []
            )
        )
        let rows = OutlineDocumentModel(textDocument: before.textDocument)
            .visibleRows(scope: scope, collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let insertionLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 5))
        let result = try XCTUnwrap(OutlineTextPlainPasteCommand.pastePlainText(
            " X\n\t😀 ",
            into: before.textDocument,
            visibleRows: rows,
            collapsedIDs: [],
            projection: projection,
            selectedRange: NSRange(location: insertionLocation, length: 0)
        ))
        let insertedID = try XCTUnwrap(result.document.blocks.last?.id)
        XCTAssertEqual(result.document.blocks.last?.text, "\t😀 Beta")
        XCTAssertEqual(result.selection, OutlineTextCursor(blockID: insertedID, offset: 3))
        let after = OutlineEditorSnapshot(
            textDocument: result.document,
            collapsedIDs: [],
            editorScope: scope,
            selection: OutlineTextEditorSelection(
                cursor: result.selection,
                segments: []
            )
        )

        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: "Paste Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)
        let undoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: before.textDocument)
                .visibleRows(scope: before.editorScope, collapsedIDs: before.collapsedIDs)
        )
        XCTAssertEqual(
            undoProjection.utf16Location(for: bodyID, offset: "Alpha".count),
            "Heading\nAlpha".utf16.count
        )

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, after)
        let redoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: after.textDocument)
                .visibleRows(scope: after.editorScope, collapsedIDs: after.collapsedIDs)
        )
        XCTAssertEqual(
            redoProjection.utf16Location(for: insertedID, offset: 2),
            "Heading\nAlpha X\n😀 ".utf16.count
        )
    }

    func testUndoRedoRestoresCursorAfterDeleteChanges() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let nextID = OutlineBlockID(rawValue: "next")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let coordinator = OutlineEditorUndoCoordinator()
        var appliedSnapshot: OutlineEditorSnapshot?
        let beforeSelection = OutlineTextEditorSelection(
            cursor: nil,
            segments: [
                .wholeRow(headingID),
                .textFragment(OutlineTextSelectionFragment(blockID: bodyID, range: 0..<2))
            ]
        )
        let afterSelection = OutlineTextEditorSelection(
            cursor: OutlineTextCursor(blockID: bodyID, offset: 0),
            segments: []
        )
        let before = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
                OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body"),
                OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "C")
            ]),
            collapsedIDs: [],
            selection: beforeSelection
        )
        let after = OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "dy"),
                OutlineTextBlock(id: nextID, kind: .heading, level: 0, text: "C")
            ]),
            collapsedIDs: [],
            selection: afterSelection
        )

        registerChange(
            coordinator: coordinator,
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: "Delete Text"
        ) { snapshot in
            appliedSnapshot = snapshot
        }

        undoManager.undo()
        XCTAssertEqual(appliedSnapshot, before)
        let undoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: before.textDocument)
                .visibleRows(collapsedIDs: before.collapsedIDs)
        )
        XCTAssertEqual(
            try XCTUnwrap(undoProjection.utf16Range(forSelectionSegments: beforeSelection.segments)),
            NSRange(location: 0, length: "A\nbo".utf16.count)
        )

        undoManager.redo()
        XCTAssertEqual(appliedSnapshot, after)
        let redoProjection = OutlineTextViewProjection(
            visibleRows: OutlineDocumentModel(textDocument: after.textDocument)
                .visibleRows(collapsedIDs: after.collapsedIDs)
        )
        XCTAssertEqual(
            redoProjection.utf16Location(for: bodyID, offset: 0),
            0
        )
    }

    func testCommandTextViewRoutesUndoAndRedoToDelegate() {
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate

        textView.undo(nil)
        textView.redo(nil)
        textView.doCommand(by: #selector(OutlineCommandTextView.undo(_:)))
        textView.doCommand(by: #selector(OutlineCommandTextView.redo(_:)))

        XCTAssertEqual(delegate.undoCount, 2)
        XCTAssertEqual(delegate.redoCount, 2)
    }

    func testCommandTextViewResolvesTrailingEmptyLineCaretRectForScrolling() throws {
        let textView = OutlineCommandTextView(
            frame: NSRect(x: 0, y: 0, width: 240, height: 80)
        )
        textView.string = "A\n"
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let textLineRect = try XCTUnwrap(textView.caretLineRectForSelection())

        textView.setSelectedRange(NSRange(location: 2, length: 0))

        let rect = try XCTUnwrap(textView.caretLineRectForSelection())

        XCTAssertFalse(rect.isNull)
        XCTAssertGreaterThan(rect.minY, textLineRect.minY)
    }

    func testCommandTextViewKeepsTextKit2EnabledWhenResolvingCaretRect() throws {
        let textView = OutlineCommandTextView(
            usingTextLayoutManager: true
        )
        textView.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        textView.string = "A\nB"
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        XCTAssertNotNil(textView.textLayoutManager)
        XCTAssertNotNil(textView.caretLineRectForSelection())
        XCTAssertNotNil(textView.textLayoutManager)
    }

    func testCommandTextViewUsesFinalTextLineCaretRectAtDocumentEnd() throws {
        let textView = OutlineCommandTextView(
            frame: NSRect(x: 0, y: 0, width: 240, height: 80)
        )
        textView.string = "A"
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let textLineRect = try XCTUnwrap(textView.caretLineRectForSelection())

        textView.setSelectedRange(NSRange(location: 1, length: 0))
        let endOfTextRect = try XCTUnwrap(textView.caretLineRectForSelection())

        XCTAssertEqual(endOfTextRect.minY, textLineRect.minY, accuracy: 0.001)
    }

    func testCommandTextViewSkipsCaretRectForNonInsertionSelection() {
        let textView = OutlineCommandTextView(
            frame: NSRect(x: 0, y: 0, width: 240, height: 80)
        )
        textView.string = "A\nB"
        textView.setSelectedRange(NSRange(location: 0, length: 1))

        XCTAssertNil(textView.caretLineRectForSelection())
    }

    func testCommandTextViewContextMenuRemovesFontEditingCommands() {
        let textView = OutlineCommandTextView(frame: .zero)
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())

        let fontItem = NSMenuItem(title: "フォント", action: nil, keyEquivalent: "")
        let fontSubmenu = NSMenu()
        fontSubmenu.addItem(NSMenuItem(
            title: "Show Fonts",
            action: #selector(NSFontManager.orderFrontFontPanel(_:)),
            keyEquivalent: ""
        ))
        fontItem.submenu = fontSubmenu
        menu.addItem(fontItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Paste", action: nil, keyEquivalent: ""))

        textView.removeUnavailableContextMenuItems(from: menu)

        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "-" : $0.title }, [
            "Copy",
            "-",
            "Paste"
        ])
    }

    func testCommandTextViewRoutesTabAndBacktabToIndentCommands() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let bodyLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 0))
        textView.setSelectedRange(NSRange(location: bodyLocation, length: 0))

        textView.insertTab(nil)
        textView.insertBacktab(nil)

        XCTAssertEqual(delegate.structuralCommands, [.indent, .outdent])
        XCTAssertEqual(textView.string, "body")
    }

    func testCommandTextViewRoutesCommandBracketsToIndentCommands() throws {
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: bodyID, kind: .body, level: 0, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let bodyLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: 0))
        textView.setSelectedRange(NSRange(location: bodyLocation, length: 0))

        let indentEvent = try XCTUnwrap(keyEvent(
            charactersIgnoringModifiers: "]",
            keyCode: 30,
            modifierFlags: .command
        ))
        textView.keyDown(with: indentEvent)
        let outdentEvent = try XCTUnwrap(keyEvent(
            charactersIgnoringModifiers: "[",
            keyCode: 33,
            modifierFlags: .command
        ))
        textView.keyDown(with: outdentEvent)

        XCTAssertEqual(delegate.structuralCommands, [.indent, .outdent])
        XCTAssertEqual(textView.string, "body")
    }

    func testCommandTextViewRoutesSelectedRowsToIndentCommand() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let headingLine = projection.lineIndices[0]
        let bodyLine = projection.lineIndices[1]
        let selectedRange = NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )
        textView.setSelectedRange(selectedRange)

        textView.insertTab(nil)

        XCTAssertEqual(delegate.structuralCommands, [.indent])
        XCTAssertEqual(delegate.structuralSelections, [
            OutlineTextEditorSelection(
                cursor: nil,
                segments: [
                    .wholeRow(headingID),
                    .textFragment(OutlineTextSelectionFragment(blockID: bodyID, range: 0..<2))
                ]
            )
        ])
        XCTAssertEqual(textView.string, "A\nbody")
    }

    func testCommandTextViewRoutesControlReturnOnHeadingToToggleFold() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let headingLocation = try XCTUnwrap(projection.utf16Location(for: headingID, offset: 1))
        textView.setSelectedRange(NSRange(location: headingLocation, length: 0))

        let event = try XCTUnwrap(keyEvent(modifierFlags: .control))
        textView.keyDown(with: event)

        XCTAssertEqual(delegate.foldSelections, [
            OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: headingID, offset: 1),
                segments: []
            )
        ])
    }

    func testCommandTextViewRoutesControlReturnWithBodyCursorSelection() throws {
        let rootID = OutlineBlockID(rawValue: "root")
        let rootBodyID = OutlineBlockID(rawValue: "root-body")
        let childHeadingID = OutlineBlockID(rawValue: "child-heading")
        let childBodyID = OutlineBlockID(rawValue: "child-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: rootID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: rootBodyID, kind: .body, level: 1, text: "root body"),
            OutlineTextBlock(id: childHeadingID, kind: .heading, level: 1, text: "B"),
            OutlineTextBlock(id: childBodyID, kind: .body, level: 2, text: "child body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let bodyLocation = try XCTUnwrap(projection.utf16Location(for: childBodyID, offset: 5))
        textView.setSelectedRange(NSRange(location: bodyLocation, length: 0))

        let event = try XCTUnwrap(keyEvent(modifierFlags: .control))
        textView.keyDown(with: event)

        XCTAssertEqual(delegate.foldSelections, [
            OutlineTextEditorSelection(
                cursor: OutlineTextCursor(blockID: childBodyID, offset: 5),
                segments: []
            )
        ])
    }

    func testCommandTextViewRoutesControlReturnWithEntireSelection() throws {
        let firstHeadingID = OutlineBlockID(rawValue: "first-heading")
        let firstBodyID = OutlineBlockID(rawValue: "first-body")
        let secondHeadingID = OutlineBlockID(rawValue: "second-heading")
        let secondBodyID = OutlineBlockID(rawValue: "second-body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: firstHeadingID, kind: .heading, level: 0, text: "First"),
            OutlineTextBlock(id: firstBodyID, kind: .body, level: 1, text: "first body"),
            OutlineTextBlock(id: secondHeadingID, kind: .heading, level: 0, text: "Second"),
            OutlineTextBlock(id: secondBodyID, kind: .body, level: 1, text: "second body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        textView.setSelectedRange(NSRange(location: 0, length: projection.utf16Count))

        let event = try XCTUnwrap(keyEvent(modifierFlags: .control))
        textView.keyDown(with: event)

        XCTAssertEqual(delegate.foldSelections, [
            OutlineTextEditorSelection(
                cursor: nil,
                segments: [
                    .wholeRow(firstHeadingID),
                    .wholeRow(firstBodyID),
                    .wholeRow(secondHeadingID),
                    .wholeRow(secondBodyID)
                ]
            )
        ])
    }

    func testCommandTextViewCurrentSelectionUsesProjectionSegments() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "A"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let headingLine = projection.lineIndices[0]
        let bodyLine = projection.lineIndices[1]
        let selectedRange = NSRange(
            location: headingLine.lineUTF16Range.lowerBound,
            length: bodyLine.textUTF16Range.lowerBound + 2 - headingLine.lineUTF16Range.lowerBound
        )

        textView.setSelectedRange(selectedRange)

        XCTAssertEqual(textView.currentSelection(), OutlineTextEditorSelection(
            cursor: nil,
            segments: [
                .wholeRow(headingID),
                .textFragment(OutlineTextSelectionFragment(blockID: bodyID, range: 0..<2))
            ]
        ))
    }

    func testCommandTextViewShiftDownExtendsSelectionByOneVisibleRow() throws {
        let aaaID = OutlineBlockID(rawValue: "aaa")
        let bbbID = OutlineBlockID(rawValue: "bbb")
        let cccID = OutlineBlockID(rawValue: "ccc")
        let dddID = OutlineBlockID(rawValue: "ddd")
        let eeeID = OutlineBlockID(rawValue: "eee")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: aaaID, kind: .heading, level: 0, text: "AAA"),
            OutlineTextBlock(id: bbbID, kind: .body, level: 1, text: "BBB"),
            OutlineTextBlock(id: cccID, kind: .heading, level: 1, text: "CCC"),
            OutlineTextBlock(id: dddID, kind: .body, level: 2, text: "DDD"),
            OutlineTextBlock(id: eeeID, kind: .heading, level: 0, text: "EEE")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let bbbLine = projection.lineIndices[1]
        let cccLine = projection.lineIndices[2]
        let dddLine = projection.lineIndices[3]
        let eeeLine = projection.lineIndices[4]
        textView.setSelectedRange(NSRange(location: bbbLine.lineUTF16Range.lowerBound, length: 0))

        textView.moveDownAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: bbbLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))

        textView.moveDownAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: cccLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))

        textView.moveDownAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: dddLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))
        XCTAssertEqual(textView.currentSelection(), OutlineTextEditorSelection(
            cursor: nil,
            segments: [
                .wholeRow(bbbID),
                .wholeRow(cccID),
                .wholeRow(dddID)
            ]
        ))

        textView.moveDownAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: eeeLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))
    }

    func testCommandTextViewShiftUpShrinksVisibleRowSelection() throws {
        let aaaID = OutlineBlockID(rawValue: "aaa")
        let bbbID = OutlineBlockID(rawValue: "bbb")
        let cccID = OutlineBlockID(rawValue: "ccc")
        let dddID = OutlineBlockID(rawValue: "ddd")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: aaaID, kind: .heading, level: 0, text: "AAA"),
            OutlineTextBlock(id: bbbID, kind: .body, level: 1, text: "BBB"),
            OutlineTextBlock(id: cccID, kind: .heading, level: 1, text: "CCC"),
            OutlineTextBlock(id: dddID, kind: .body, level: 2, text: "DDD")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        let aaaLine = projection.lineIndices[0]
        let bbbLine = projection.lineIndices[1]
        let cccLine = projection.lineIndices[2]
        textView.setSelectedRange(NSRange(location: bbbLine.lineUTF16Range.lowerBound, length: 0))
        textView.moveDownAndModifySelection(nil)
        textView.moveDownAndModifySelection(nil)
        textView.moveDownAndModifySelection(nil)

        textView.moveUpAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: cccLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))

        textView.moveUpAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: bbbLine.lineUTF16Range.upperBound - bbbLine.lineUTF16Range.lowerBound
        ))

        textView.moveUpAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: bbbLine.lineUTF16Range.lowerBound,
            length: 0
        ))

        textView.moveUpAndModifySelection(nil)

        XCTAssertEqual(textView.selectedRange(), NSRange(
            location: aaaLine.lineUTF16Range.lowerBound,
            length: aaaLine.lineUTF16Range.upperBound - aaaLine.lineUTF16Range.lowerBound
        ))
        XCTAssertEqual(textView.currentSelection(), OutlineTextEditorSelection(
            cursor: nil,
            segments: [.wholeRow(aaaID)]
        ))
    }

    func testCommandTextViewCommitsInputMethodTextToDelegateAfterUnmark() throws {
        let headingID = OutlineBlockID(rawValue: "heading")
        let bodyID = OutlineBlockID(rawValue: "body")
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(id: headingID, kind: .heading, level: 0, text: "Heading"),
            OutlineTextBlock(id: bodyID, kind: .body, level: 1, text: "body")
        ])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        let projection = OutlineTextViewProjection(visibleRows: rows)
        let textView = OutlineCommandTextView(frame: .zero)
        let delegate = CommandTextViewDelegateSpy()
        textView.commandDelegate = delegate
        textView.visibleRows = rows
        textView.projection = projection
        textView.string = projection.string
        textView.typingAttributesProvider = { _ in
            [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        }
        let bodyEndLocation = try XCTUnwrap(projection.utf16Location(for: bodyID, offset: "body".count))
        textView.setSelectedRange(NSRange(location: bodyEndLocation, length: 0))

        textView.setMarkedText(
            "あ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertEqual(delegate.inputMethodCommitCount, 0)

        textView.unmarkText()

        XCTAssertEqual(delegate.inputMethodCommitCount, 1)
        XCTAssertEqual(delegate.lastCommittedText, "Heading\nbodyあ")
        XCTAssertEqual(delegate.lastCommittedRange, textView.selectedRange())
    }

    private func registerChange(
        coordinator: OutlineEditorUndoCoordinator,
        undoManager: UndoManager,
        undoSnapshot: OutlineEditorSnapshot,
        redoSnapshot: OutlineEditorSnapshot,
        actionName: String,
        apply: @escaping (OutlineEditorSnapshot) -> Void
    ) {
        undoManager.beginUndoGrouping()
        coordinator.registerChange(
            undoManager: undoManager,
            undoSnapshot: undoSnapshot,
            redoSnapshot: redoSnapshot,
            actionName: actionName,
            apply: apply
        )
        undoManager.endUndoGrouping()
    }

    private func registerTextChange(
        coordinator: OutlineEditorUndoCoordinator,
        undoManager: UndoManager,
        undoSnapshot: OutlineEditorSnapshot,
        redoSnapshot: OutlineEditorSnapshot,
        changedBlockID: OutlineBlockID? = nil,
        actionName: String,
        opensUndoGroup: Bool = true,
        apply: @escaping (OutlineEditorSnapshot) -> Void
    ) {
        if opensUndoGroup {
            undoManager.beginUndoGrouping()
        }
        coordinator.registerTextChange(
            undoManager: undoManager,
            undoSnapshot: undoSnapshot,
            redoSnapshot: redoSnapshot,
            changedBlockID: changedBlockID,
            actionName: actionName,
            apply: apply
        )
        if opensUndoGroup {
            undoManager.endUndoGrouping()
        }
    }

    private func keyEvent(
        charactersIgnoringModifiers: String = "\r",
        keyCode: UInt16 = 36,
        modifierFlags: NSEvent.ModifierFlags = .command
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: charactersIgnoringModifiers,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    private func snapshot(
        text: String,
        blockID: OutlineBlockID,
        cursorOffset: Int
    ) -> OutlineEditorSnapshot {
        snapshot(
            text: text,
            blockID: blockID,
            cursorOffset: Optional(cursorOffset),
            editorScope: .document
        )
    }

    private func snapshot(
        text: String,
        blockID: OutlineBlockID,
        cursorOffset: Int,
        editorScope: OutlineEditorScope
    ) -> OutlineEditorSnapshot {
        snapshot(
            text: text,
            blockID: blockID,
            cursorOffset: Optional(cursorOffset),
            editorScope: editorScope
        )
    }

    private func snapshot(
        text: String,
        blockID: OutlineBlockID,
        cursorOffset: Int?,
        editorScope: OutlineEditorScope = .document
    ) -> OutlineEditorSnapshot {
        OutlineEditorSnapshot(
            textDocument: OutlineTextDocument(blocks: [
                OutlineTextBlock(id: blockID, kind: .body, level: 0, text: text)
            ]),
            collapsedIDs: [],
            editorScope: editorScope,
            selection: OutlineTextEditorSelection(
                cursor: cursorOffset.map { OutlineTextCursor(blockID: blockID, offset: $0) },
                segments: []
            )
        )
    }
}

private final class CommandTextViewDelegateSpy: OutlineCommandTextViewDelegate {
    private(set) var undoCount = 0
    private(set) var redoCount = 0
    private(set) var inputMethodCommitCount = 0
    private(set) var structuralCommands: [OutlineEditorStructuralCommand] = []
    private(set) var structuralSelections: [OutlineTextEditorSelection] = []
    private(set) var foldSelections: [OutlineTextEditorSelection] = []
    private(set) var lastCommittedText: String?
    private(set) var lastCommittedRange: NSRange?

    func textView(
        _ textView: OutlineCommandTextView,
        perform command: OutlineEditorStructuralCommand,
        selection: OutlineTextEditorSelection
    ) -> Bool {
        structuralCommands.append(command)
        structuralSelections.append(selection)
        return true
    }

    func textView(
        _ textView: OutlineCommandTextView,
        toggleHeadingIn selectedRange: NSRange
    ) -> Bool {
        false
    }

    func textView(
        _ textView: OutlineCommandTextView,
        toggleFoldIn selection: OutlineTextEditorSelection
    ) -> Bool {
        foldSelections.append(selection)
        return true
    }

    func textView(
        _ textView: OutlineCommandTextView,
        performClipboard command: OutlineTextClipboardCommand,
        selectedRange: NSRange,
        pasteboard: NSPasteboard
    ) -> Bool {
        false
    }

    func textViewDidCommitInputMethodText(_ textView: OutlineCommandTextView) {
        inputMethodCommitCount += 1
        lastCommittedText = textView.string
        lastCommittedRange = textView.selectedRange()
    }

    func textViewPerformUndo(_ textView: OutlineCommandTextView) -> Bool {
        undoCount += 1
        return true
    }

    func textViewPerformRedo(_ textView: OutlineCommandTextView) -> Bool {
        redoCount += 1
        return true
    }
}
