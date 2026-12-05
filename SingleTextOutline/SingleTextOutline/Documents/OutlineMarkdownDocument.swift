import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct OutlineMarkdownDocument: FileDocument, Equatable {
    static var readableContentTypes: [UTType] {
        [.robocOutlineDocument, .singleTextOutlineMarkdown, .plainText]
    }

    static var writableContentTypes: [UTType] {
        [.robocOutlineDocument]
    }

    var textDocument: OutlineTextDocument

    init(textDocument: OutlineTextDocument = .starterDocument) {
        self.textDocument = textDocument
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            textDocument = .empty
            return
        }

        let text = String(decoding: data, as: UTF8.self)
        textDocument = configuration.contentType == .robocOutlineDocument
            ? try MarkdownOutlineDecoder.decodeDocument(text)
            : PlainTextDocumentDecoder.decode(text)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let markdown = MarkdownOutlineEncoder.encode(textDocument)
        return FileWrapper(regularFileWithContents: Data(markdown.utf8))
    }
}
