import Foundation

struct OutlineBlockID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    var rawValue: String

    var id: String { rawValue }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static func generated() -> OutlineBlockID {
        OutlineBlockID(rawValue: UUID().uuidString)
    }

    static func sourceLine(_ line: Int, suffix: String = "block") -> OutlineBlockID {
        OutlineBlockID(rawValue: "line-\(line)-\(suffix)")
    }
}
