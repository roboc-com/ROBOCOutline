import UniformTypeIdentifiers

extension UTType {
    static let robocOutlineDocument = UTType(
        exportedAs: "com.roboc.apple.roboc-outline",
        conformingTo: .plainText
    )

    static var singleTextOutlineMarkdown: UTType {
        UTType(filenameExtension: "md") ?? .plainText
    }
}
