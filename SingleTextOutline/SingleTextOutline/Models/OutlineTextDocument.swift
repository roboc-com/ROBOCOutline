import Foundation

enum OutlineTextFileFormatVersion: Int, Codable, Equatable, Sendable {
    case legacy = 0
    case version1 = 1
}

struct OutlineTextDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var fileFormatVersion: OutlineTextFileFormatVersion
    var blocks: [OutlineTextBlock]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        fileFormatVersion: OutlineTextFileFormatVersion = .legacy,
        blocks: [OutlineTextBlock] = []
    ) {
        self.schemaVersion = schemaVersion
        self.fileFormatVersion = fileFormatVersion
        self.blocks = blocks
    }

    static var empty: OutlineTextDocument {
        OutlineTextDocument(blocks: [emptyEditableBodyBlock()])
    }

    static func emptyEditableBodyBlock() -> OutlineTextBlock {
        OutlineTextBlock(kind: .body, level: 0, text: "")
    }

    static var starterDocument: OutlineTextDocument {
        OutlineTextDocument(blocks: [
            OutlineTextBlock(kind: .heading, level: 0, text: String(localized: "New Outline Title")),
            OutlineTextBlock(kind: .body, level: 1, text: String(localized: "New Outline Body"))
        ])
    }

    mutating func ensureEditableBodyRow() {
        guard blocks.isEmpty else {
            return
        }

        blocks = [Self.emptyEditableBodyBlock()]
    }

    mutating func normalizeBodyLevels() {
        ensureEditableBodyRow()

        var currentHeadingBodyLevel = 0

        for index in blocks.indices {
            switch blocks[index].kind {
            case .heading:
                blocks[index].level = max(blocks[index].level, 0)
                blocks[index].bodyDisplayIndent = 0
                currentHeadingBodyLevel = blocks[index].level + 1
            case .body:
                blocks[index].level = currentHeadingBodyLevel
                blocks[index].bodyDisplayIndent = max(0, blocks[index].bodyDisplayIndent)
                blocks[index].attributes.foldState = nil
            }
        }
    }

    var persistedCollapsedHeadingIDs: Set<OutlineBlockID> {
        Set(blocks.lazy.filter {
            $0.kind == .heading && $0.attributes.foldState == .collapsed
        }.map(\.id))
    }

    mutating func setHeadingCollapsed(
        _ collapsed: Bool,
        ids: Set<OutlineBlockID>
    ) {
        guard !ids.isEmpty else {
            return
        }

        var changed = false
        for index in blocks.indices where
            blocks[index].kind == .heading &&
            ids.contains(blocks[index].id)
        {
            let nextState: OutlineFoldState? = collapsed ? .collapsed : nil
            if blocks[index].attributes.foldState != nextState {
                blocks[index].attributes.foldState = nextState
                changed = true
            }
        }

        if collapsed, changed {
            fileFormatVersion = .version1
        }
    }
}

extension OutlineTextDocument {
    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case fileFormatVersion
        case blocks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .schemaVersion
        ) ?? Self.currentSchemaVersion
        fileFormatVersion = try container.decodeIfPresent(
            OutlineTextFileFormatVersion.self,
            forKey: .fileFormatVersion
        ) ?? .legacy
        blocks = try container.decodeIfPresent(
            [OutlineTextBlock].self,
            forKey: .blocks
        ) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        if fileFormatVersion != .legacy {
            try container.encode(fileFormatVersion, forKey: .fileFormatVersion)
        }
        try container.encode(blocks, forKey: .blocks)
    }
}
