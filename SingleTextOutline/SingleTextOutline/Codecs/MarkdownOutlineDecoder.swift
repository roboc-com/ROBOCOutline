import Foundation

enum MarkdownOutlineDecodingError: LocalizedError, Equatable {
    case unsupportedFileFormatVersion(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFileFormatVersion(let version):
            return "\(String(localized: "Unsupported ROBOC Outline file version.")) \(version)"
        }
    }
}

enum MarkdownOutlineDecoder {
    private static let versionHeaderPrefix = "com.roboc.outline.version="

    static func decode(_ markdown: String) -> OutlineTextDocument {
        (try? decodeDocument(markdown)) ?? decodeContent(
            normalizedLines(from: markdown),
            fileFormatVersion: .legacy
        )
    }

    static func decodeDocument(_ markdown: String) throws -> OutlineTextDocument {
        var lines = normalizedLines(from: markdown)
        let fileFormatVersion = try consumeFileFormatVersion(from: &lines)
        return decodeContent(lines, fileFormatVersion: fileFormatVersion)
    }

    private static func normalizedLines(from markdown: String) -> [String] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") {
            lines.removeLast()
        }

        return lines
    }

    private static func consumeFileFormatVersion(
        from lines: inout [String]
    ) throws -> OutlineTextFileFormatVersion {
        guard let firstLine = lines.first,
              firstLine.hasPrefix(versionHeaderPrefix)
        else {
            return .legacy
        }

        let version = String(firstLine.dropFirst(versionHeaderPrefix.count))
        guard version == String(OutlineTextFileFormatVersion.version1.rawValue) else {
            throw MarkdownOutlineDecodingError.unsupportedFileFormatVersion(version)
        }

        lines.removeFirst()
        return .version1
    }

    private static func decodeContent(
        _ lines: [String],
        fileFormatVersion: OutlineTextFileFormatVersion
    ) -> OutlineTextDocument {
        var blocks: [OutlineTextBlock] = []
        var currentLevel = 0
        var lineIndex = 0

        while lineIndex < lines.count {
            let line = lines[lineIndex]

            if let heading = parseHeadingLine(
                line,
                fileFormatVersion: fileFormatVersion
            ) {
                currentLevel = heading.level + 1
                blocks.append(OutlineTextBlock(
                    id: .sourceLine(lineIndex, suffix: "heading"),
                    kind: .heading,
                    level: heading.level,
                    text: heading.text,
                    attributes: OutlineBlockAttributes(foldState: heading.foldState),
                    source: OutlineSourceInfo(line: lineIndex, headingMarker: heading.marker)
                ))
            } else if let displayIndentedBody = parseDisplayIndentedBodyLine(line, currentLevel: currentLevel) {
                blocks.append(displayIndentedBody.block(lineIndex: lineIndex))
            } else {
                blocks.append(bodyBlock(line, lineIndex: lineIndex, level: currentLevel))
            }

            lineIndex += 1
        }

        var document = OutlineTextDocument(
            fileFormatVersion: fileFormatVersion,
            blocks: blocks
        )
        document.ensureEditableBodyRow()
        return document
    }

    private static func bodyBlock(
        _ line: String,
        lineIndex: Int,
        level: Int
    ) -> OutlineTextBlock {
        let displayIndentedLine = splitDisplayIndent(from: line)
        return OutlineTextBlock(
            id: .sourceLine(lineIndex),
            kind: .body,
            level: level,
            text: unescapeLeadingBodyControlMarker(in: displayIndentedLine.text),
            bodyDisplayIndent: displayIndentedLine.indent,
            source: OutlineSourceInfo(line: lineIndex)
        )
    }

    private static func unescapeLeadingBodyControlMarker(in text: String) -> String {
        guard let unescaped = unescapeLeadingReservedCharacter(in: text) else {
            return text
        }

        return unescaped
    }

    private static func unescapeLeadingReservedCharacter(in text: String) -> String? {
        guard text.first == "\\" else {
            return nil
        }

        let escapedIndex = text.index(after: text.startIndex)
        guard escapedIndex < text.endIndex,
              text[escapedIndex] == "#" || text[escapedIndex] == "\\" || text[escapedIndex] == "\t"
        else {
            return nil
        }

        return String(text.dropFirst())
    }
}

private extension MarkdownOutlineDecoder {
    struct ParsedHeading {
        var level: Int
        var text: String
        var marker: String
        var foldState: OutlineFoldState?
    }

    struct ParsedDisplayIndentedBody {
        var level: Int
        var bodyDisplayIndent: Int
        var text: String

        func block(lineIndex: Int) -> OutlineTextBlock {
            OutlineTextBlock(
                id: .sourceLine(lineIndex),
                kind: .body,
                level: level,
                text: MarkdownOutlineDecoder.unescapeLeadingBodyControlMarker(in: text),
                bodyDisplayIndent: bodyDisplayIndent,
                source: OutlineSourceInfo(line: lineIndex)
            )
        }
    }

    static func parseDisplayIndentedBodyLine(_ line: String, currentLevel: Int) -> ParsedDisplayIndentedBody? {
        guard startsWithTab(line) else {
            return nil
        }

        let displayIndentedLine = splitDisplayIndent(from: line)
        return ParsedDisplayIndentedBody(
            level: currentLevel,
            bodyDisplayIndent: displayIndentedLine.indent,
            text: displayIndentedLine.text
        )
    }

    static func splitDisplayIndent(from line: String) -> (indent: Int, text: String) {
        var cursor = line.startIndex
        var indent = 0
        while cursor < line.endIndex, line[cursor] == "\t" {
            indent += 1
            cursor = line.index(after: cursor)
        }

        guard indent > 0 else {
            return (0, line)
        }

        return (indent, String(line[cursor...]))
    }

    static func parseHeadingLine(
        _ line: String,
        fileFormatVersion: OutlineTextFileFormatVersion
    ) -> ParsedHeading? {
        guard line.first == "#" else {
            return nil
        }

        var cursor = line.index(after: line.startIndex)
        var level = 0
        while cursor < line.endIndex, line[cursor] == "\t" {
            level += 1
            cursor = line.index(after: cursor)
        }

        let marker = "#" + String(repeating: "\t", count: level)
        let encodedText = String(line[cursor...])
        let foldState: OutlineFoldState?
        let textAfterFoldMarker: String
        if fileFormatVersion == .version1, encodedText.hasPrefix("- ") {
            foldState = .collapsed
            textAfterFoldMarker = String(encodedText.dropFirst(2))
        } else {
            foldState = nil
            textAfterFoldMarker = encodedText
        }
        let text = unescapeLeadingHeadingText(
            in: textAfterFoldMarker,
            fileFormatVersion: fileFormatVersion
        )
        return ParsedHeading(
            level: level,
            text: text,
            marker: marker,
            foldState: foldState
        )
    }

    static func unescapeLeadingHeadingText(
        in text: String,
        fileFormatVersion: OutlineTextFileFormatVersion
    ) -> String {
        if fileFormatVersion == .version1, text.hasPrefix("\\- ") {
            return String(text.dropFirst())
        }
        return MarkdownOutlineDecoder.unescapeLeadingReservedCharacter(in: text) ?? text
    }

    static func startsWithTab(_ line: String) -> Bool {
        line.first == "\t"
    }
}
