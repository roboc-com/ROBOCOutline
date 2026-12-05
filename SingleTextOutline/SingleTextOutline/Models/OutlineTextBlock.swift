import Foundation

enum OutlineTextBlockKind: String, Codable, Sendable {
    case heading
    case body
}

enum OutlineFoldState: String, Codable, Equatable, Sendable {
    case collapsed
}

struct OutlineBlockAttributes: Codable, Equatable, Sendable {
    var foldState: OutlineFoldState?

    init(foldState: OutlineFoldState? = nil) {
        self.foldState = foldState
    }

    var isEmpty: Bool {
        foldState == nil
    }
}

struct OutlineSourceInfo: Codable, Equatable, Sendable {
    var line: Int
    var headingMarker: String?

    init(line: Int, headingMarker: String? = nil) {
        self.line = line
        self.headingMarker = headingMarker
    }
}

struct OutlineTextBlock: Codable, Identifiable, Equatable, Sendable {
    var id: OutlineBlockID
    var kind: OutlineTextBlockKind
    var level: Int
    var bodyDisplayIndent: Int
    var text: String
    var attributes: OutlineBlockAttributes
    var source: OutlineSourceInfo?

    init(
        id: OutlineBlockID = .generated(),
        kind: OutlineTextBlockKind,
        level: Int,
        text: String,
        bodyDisplayIndent: Int? = nil,
        attributes: OutlineBlockAttributes = OutlineBlockAttributes(),
        source: OutlineSourceInfo? = nil
    ) {
        self.id = id
        self.kind = kind
        self.level = level
        switch kind {
        case .heading:
            self.bodyDisplayIndent = 0
        case .body:
            self.bodyDisplayIndent = max(0, bodyDisplayIndent ?? level)
        }
        self.text = text
        self.attributes = attributes
        if kind == .body {
            self.attributes.foldState = nil
        }
        self.source = source
    }
}

extension OutlineTextBlock {
    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case level
        case bodyDisplayIndent
        case text
        case attributes
        case source
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(OutlineBlockID.self, forKey: .id)
        kind = try container.decode(OutlineTextBlockKind.self, forKey: .kind)
        level = try container.decode(Int.self, forKey: .level)
        switch kind {
        case .heading:
            bodyDisplayIndent = 0
        case .body:
            bodyDisplayIndent = max(0, try container.decodeIfPresent(Int.self, forKey: .bodyDisplayIndent) ?? level)
        }
        text = try container.decode(String.self, forKey: .text)
        attributes = try container.decodeIfPresent(
            OutlineBlockAttributes.self,
            forKey: .attributes
        ) ?? OutlineBlockAttributes()
        if kind == .body {
            attributes.foldState = nil
        }
        source = try container.decodeIfPresent(OutlineSourceInfo.self, forKey: .source)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(level, forKey: .level)
        if kind == .body, bodyDisplayIndent > 0 {
            try container.encode(bodyDisplayIndent, forKey: .bodyDisplayIndent)
        }
        try container.encode(text, forKey: .text)
        if !attributes.isEmpty {
            try container.encode(attributes, forKey: .attributes)
        }
        try container.encodeIfPresent(source, forKey: .source)
    }
}
