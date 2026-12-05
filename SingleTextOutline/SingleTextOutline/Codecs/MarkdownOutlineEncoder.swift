import Foundation

enum MarkdownOutlineEncoder {
    private static let version1Header = "com.roboc.outline.version=1"

    static func encode(_ document: OutlineTextDocument) -> String {
        let fileFormatVersion = document.fileFormatVersion == .version1 ||
            !document.persistedCollapsedHeadingIDs.isEmpty ||
            (document.blocks.first?.kind == .body &&
             document.blocks.first?.bodyDisplayIndent == 0 &&
             document.blocks.first?.text.hasPrefix("com.roboc.outline.version=") == true)
            ? OutlineTextFileFormatVersion.version1
            : .legacy
        return encode(
            document,
            fileFormatVersion: fileFormatVersion,
            includesVersionHeader: true
        )
    }

    static func encodeFragment(_ document: OutlineTextDocument) -> String {
        encode(
            document,
            fileFormatVersion: .legacy,
            includesVersionHeader: false
        )
    }

    private static func encode(
        _ document: OutlineTextDocument,
        fileFormatVersion: OutlineTextFileFormatVersion,
        includesVersionHeader: Bool
    ) -> String {
        var lines: [String] = []

        if includesVersionHeader, fileFormatVersion == .version1 {
            lines.append(version1Header)
        }

        for block in document.blocks {
            switch block.kind {
            case .heading:
                let line = encodeHeading(
                    block,
                    fileFormatVersion: fileFormatVersion
                )
                lines.append(line)
            case .body:
                lines.append(encodeBody(block))
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func encodeHeading(
        _ block: OutlineTextBlock,
        fileFormatVersion: OutlineTextFileFormatVersion
    ) -> String {
        let level = max(block.level, 0)
        let marker = "#" + String(repeating: "\t", count: level)
        let foldMarker = fileFormatVersion == .version1 &&
            block.attributes.foldState == .collapsed
            ? "- "
            : ""
        return marker + foldMarker + escapeLeadingHeadingText(
            in: block.text,
            fileFormatVersion: fileFormatVersion
        )
    }

    private static func encodeBody(_ block: OutlineTextBlock) -> String {
        let displayIndent = String(repeating: "\t", count: max(0, block.bodyDisplayIndent))
        return displayIndent + escapeLeadingBodyControlMarkers(in: block.text)
    }

    private static func escapeLeadingBodyControlMarkers(in text: String) -> String {
        escapeLeadingReservedBodyCharacter(in: text)
    }

    private static func escapeLeadingReservedBodyCharacter(in text: String) -> String {
        guard text.hasPrefix("#") || text.hasPrefix("\\") || text.hasPrefix("\t") else {
            return text
        }

        return "\\" + text
    }

    private static func escapeLeadingHeadingText(
        in text: String,
        fileFormatVersion: OutlineTextFileFormatVersion
    ) -> String {
        let startsWithVersion1FoldMarker = fileFormatVersion == .version1 &&
            text.hasPrefix("- ")
        guard text.hasPrefix("\t") ||
                text.hasPrefix("\\") ||
                startsWithVersion1FoldMarker
        else {
            return text
        }

        return "\\" + text
    }
}
