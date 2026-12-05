import XCTest
@testable import SingleTextOutline

final class MarkdownOutlineCodecTests: XCTestCase {
    func testPlainTextImportPreservesOutlineMarkersAndSurvivesNativeFormatRoundTrip() throws {
        let lines = [
            "com.roboc.outline.version=999",
            "# Heading",
            "#\tChild",
            "\t\tIndented body",
            "\\# Escaped marker",
            "- [ ] Literal list",
            "",
            "本文 😀"
        ]
        let document = PlainTextDocumentDecoder.decode(lines.joined(separator: "\r\n"))
        let reloaded = try MarkdownOutlineDecoder.decodeDocument(MarkdownOutlineEncoder.encode(document))
        for value in [document, reloaded] {
            XCTAssertEqual(value.blocks.map(\.text), lines)
            XCTAssertTrue(value.blocks.allSatisfy { $0.kind == .body && $0.level == 0 && $0.bodyDisplayIndent == 0 })
            XCTAssertTrue(value.persistedCollapsedHeadingIDs.isEmpty)
        }
    }

    func testPlainTextImportKeepsBlankRowsAndNormalizesLineEndings() {
        for (text, expected) in [
            ("", [""]),
            ("\n", [""]),
            ("\r\n\r\n", ["", ""]),
            ("A\r\n\r\nB\r", ["A", "", "B"])
        ] {
            let document = PlainTextDocumentDecoder.decode(text)
            XCTAssertEqual(document.blocks.map(\.text), expected)
            XCTAssertTrue(document.blocks.allSatisfy { $0.kind == .body })
        }
    }

    func testLiteralLeadingTabsRoundTripWithoutChangingDisplayIndent() throws {
        for indent in [0, 2] {
            let value = OutlineTextDocument(blocks: [
                OutlineTextBlock(kind: .body, level: 0, text: "\t\t# literal\\text", bodyDisplayIndent: indent)
            ])
            let encoded = MarkdownOutlineEncoder.encode(value)
            let decoded = try MarkdownOutlineDecoder.decodeDocument(encoded)
            XCTAssertEqual(decoded.blocks[0].text, value.blocks[0].text)
            XCTAssertEqual(decoded.blocks[0].bodyDisplayIndent, indent)
            XCTAssertEqual(decoded.blocks[0].kind, .body)
            XCTAssertEqual(MarkdownOutlineEncoder.encode(decoded), encoded)
        }
    }

    func testLiteralVersionHeaderAtStartIsNotConsumedAsDocumentMetadata() throws {
        let literal = "com.roboc.outline.version=999"
        let value = OutlineTextDocument(blocks: [
            OutlineTextBlock(kind: .body, level: 0, text: literal)
        ])
        let decoded = try MarkdownOutlineDecoder.decodeDocument(MarkdownOutlineEncoder.encode(value))
        XCTAssertEqual(decoded.blocks.map(\.text), [literal])
        XCTAssertEqual(decoded.blocks.map(\.kind), [.body])
    }

    func testVersion1PersistsCollapsedHeadingAsReadableText() throws {
        let markdown = """
        com.roboc.outline.version=1
        #- A
        \tbody
        #\tChild
        """

        let document = try MarkdownOutlineDecoder.decodeDocument(markdown)

        XCTAssertEqual(document.fileFormatVersion, .version1)
        XCTAssertEqual(document.blocks.map(\.text), ["A", "body", "Child"])
        XCTAssertEqual(
            document.blocks.map(\.attributes.foldState),
            [.collapsed, nil, nil]
        )
        XCTAssertEqual(
            document.persistedCollapsedHeadingIDs,
            [document.blocks[0].id]
        )
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), markdown)
    }

    func testVersion1EscapesOpenHeadingTextThatLooksCollapsed() throws {
        let markdown = """
        com.roboc.outline.version=1
        #\\- Literal title
        """

        let document = try MarkdownOutlineDecoder.decodeDocument(markdown)

        XCTAssertEqual(document.blocks.map(\.text), ["- Literal title"])
        XCTAssertEqual(document.blocks.map(\.attributes.foldState), [nil])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), markdown)
    }

    func testLegacyHeadingStartingWithDashRemainsPlainHeadingText() throws {
        let markdown = "#- Legacy title"

        let document = try MarkdownOutlineDecoder.decodeDocument(markdown)

        XCTAssertEqual(document.fileFormatVersion, .legacy)
        XCTAssertEqual(document.blocks.map(\.text), ["- Legacy title"])
        XCTAssertEqual(document.blocks.map(\.attributes.foldState), [nil])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), markdown)
    }

    func testDocumentDecoderRejectsUnsupportedFileFormatVersion() {
        XCTAssertThrowsError(
            try MarkdownOutlineDecoder.decodeDocument(
                "com.roboc.outline.version=2\n#A"
            )
        ) { error in
            XCTAssertEqual(
                error as? MarkdownOutlineDecodingError,
                .unsupportedFileFormatVersion("2")
            )
        }
    }

    func testDecodesBodyDisplayIndentFromHeadingContextAndLeadingTabs() {
        let markdown = "#A\n\tA body\n#\tB\n\t\tB body\n\tA body again\n#C\n\tC body"

        let document = MarkdownOutlineDecoder.decode(markdown)

        XCTAssertEqual(document.blocks.map(\.kind), [
            .heading, .body, .heading, .body, .body, .heading, .body
        ])
        XCTAssertEqual(document.blocks.map(\.level), [0, 1, 1, 2, 2, 0, 1])
        XCTAssertEqual(document.blocks.map(\.bodyDisplayIndent), [0, 1, 0, 2, 1, 0, 1])
        XCTAssertEqual(document.blocks.map(\.text), ["A", "A body", "B", "B body", "A body again", "C", "C body"])
        XCTAssertEqual(
            MarkdownOutlineEncoder.encode(document),
            "#A\n\tA body\n#\tB\n\t\tB body\n\tA body again\n#C\n\tC body"
        )
    }

    func testHeadingLevelComesFromTabsAfterSingleHash() {
        let document = MarkdownOutlineDecoder.decode("#Root\n#\tChild\n#\t\tGrandchild\n## Not level 1")

        XCTAssertEqual(document.blocks.map(\.kind), [.heading, .heading, .heading, .heading])
        XCTAssertEqual(document.blocks.map(\.level), [0, 1, 2, 0])
        XCTAssertEqual(document.blocks.map(\.text), ["Root", "Child", "Grandchild", "# Not level 1"])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), "#Root\n#\tChild\n#\t\tGrandchild\n## Not level 1")
    }

    func testFormerControlMarkersArePlainBodyText() {
        let document = MarkdownOutlineDecoder.decode("AAA\nBBB\n% CCC\n< T\n<< U")

        XCTAssertEqual(document.blocks.map(\.kind), [.body, .body, .body, .body, .body])
        XCTAssertEqual(document.blocks.map(\.level), [0, 0, 0, 0, 0])
        XCTAssertEqual(document.blocks.map(\.bodyDisplayIndent), [0, 0, 0, 0, 0])
        XCTAssertEqual(document.blocks.map(\.text), ["AAA", "BBB", "% CCC", "< T", "<< U"])
        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])
        XCTAssertEqual(OutlineTextViewProjection(visibleRows: rows).string, "AAA\nBBB\n% CCC\n< T\n<< U")
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), "AAA\nBBB\n% CCC\n< T\n<< U")
    }

    func testEscapesLeadingHashAfterDisplayIndent() {
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(kind: .body, level: 0, text: "# literal", bodyDisplayIndent: 1)
        ])

        let markdown = MarkdownOutlineEncoder.encode(document)
        XCTAssertEqual(markdown, "\t\\# literal")

        let decoded = MarkdownOutlineDecoder.decode(markdown)
        XCTAssertEqual(decoded.blocks.map(\.kind), [.body])
        XCTAssertEqual(decoded.blocks.map(\.level), [0])
        XCTAssertEqual(decoded.blocks.map(\.bodyDisplayIndent), [1])
        XCTAssertEqual(decoded.blocks.map(\.text), ["# literal"])
    }

    func testEscapesLeadingBackslashInBodyAndHeadingText() {
        let document = OutlineTextDocument(blocks: [
            OutlineTextBlock(kind: .heading, level: 1, text: "\tTabbed heading"),
            OutlineTextBlock(kind: .body, level: 2, text: "\\# literal backslash", bodyDisplayIndent: 0)
        ])

        let markdown = MarkdownOutlineEncoder.encode(document)
        XCTAssertEqual(markdown, "#\t\\\tTabbed heading\n\\\\# literal backslash")

        let decoded = MarkdownOutlineDecoder.decode(markdown)
        XCTAssertEqual(decoded.blocks.map(\.kind), [.heading, .body])
        XCTAssertEqual(decoded.blocks.map(\.level), [1, 2])
        XCTAssertEqual(decoded.blocks.map(\.bodyDisplayIndent), [0, 0])
        XCTAssertEqual(decoded.blocks.map(\.text), ["\tTabbed heading", "\\# literal backslash"])
    }

    func testVisibleRowsUseDisplayIndentWithoutPuttingTabInProjectionText() {
        var document = OutlineTextDocument(blocks: [
            OutlineTextBlock(kind: .heading, level: 1, text: "A"),
            OutlineTextBlock(kind: .body, level: 1, text: "B", bodyDisplayIndent: 2)
        ])
        document.normalizeBodyLevels()

        let rows = OutlineDocumentModel(textDocument: document).visibleRows(collapsedIDs: [])

        XCTAssertEqual(rows.map(\.visualIndentLevel), [1, 2])
        XCTAssertEqual(OutlineTextViewProjection(visibleRows: rows).string, "A\nB")
    }

    func testDoesNotTreatSetextAsHeadingSyntax() {
        let document = MarkdownOutlineDecoder.decode("Title\n===")

        XCTAssertEqual(document.blocks.map(\.kind), [.body, .body])
        XCTAssertEqual(document.blocks.map(\.level), [0, 0])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), "Title\n===")
    }

    func testDoesNotTreatFencedCodeAsMarkdownBlock() {
        let markdown = "```\n#not heading\n```"
        let document = MarkdownOutlineDecoder.decode(markdown)

        XCTAssertEqual(document.blocks.map(\.kind), [.body, .heading, .body])
        XCTAssertEqual(MarkdownOutlineEncoder.encode(document), markdown)
    }
}
