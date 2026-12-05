import Foundation

enum PlainTextDocumentDecoder {
    static func decode(_ text: String) -> OutlineTextDocument {
        let normalized = text.normalizedLineEndings()
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") {
            lines.removeLast()
        }

        let blocks = lines.enumerated().map { index, line in
            OutlineTextBlock(
                id: .sourceLine(index),
                kind: .body,
                level: 0,
                text: line,
                bodyDisplayIndent: 0,
                source: OutlineSourceInfo(line: index)
            )
        }
        var document = OutlineTextDocument(blocks: blocks)
        document.ensureEditableBodyRow()
        return document
    }
}
