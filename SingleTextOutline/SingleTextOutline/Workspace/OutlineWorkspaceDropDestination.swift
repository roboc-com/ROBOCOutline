import Foundation

/// One destination is shared by hover feedback, validation and the actual file operation.
enum OutlineWorkspaceDropDestination: Equatable {
    case before(String)
    case after(String)
    case into(String)
    case atEnd(String)

    static func resolve(entry: OutlineWorkspaceEntry?, y: CGFloat, height: CGFloat,
                        mode: OutlineWorkspaceSortMode) -> Self {
        guard let entry else { return mode == .manual ? .atEnd("") : .into("") }
        if mode == .manual {
            if entry.isDirectory {
                let edge = min(7, height / 4)
                if y < edge { return .before(entry.relativePath) }
                if y > height - edge { return .after(entry.relativePath) }
            } else {
                return y < height / 2 ? .before(entry.relativePath) : .after(entry.relativePath)
            }
        }
        return .into(entry.isDirectory ? entry.relativePath : parent(of: entry.relativePath))
    }

    static func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    var anchor: String? {
        switch self { case .before(let path), .after(let path): return path; case .into, .atEnd: return nil }
    }

    var isInsertion: Bool {
        if case .atEnd = self { return true }
        return anchor != nil
    }

    var isRoot: Bool { parent.isEmpty && anchor == nil }

    var parent: String {
        switch self {
        case .before(let path), .after(let path): return Self.parent(of: path)
        case .into(let path), .atEnd(let path): return path
        }
    }

    func accepts(_ urls: [URL], root: URL, tree: OutlineWorkspaceEntry, mode: OutlineWorkspaceSortMode) -> Bool {
        guard !urls.isEmpty, tree.entry(at: parent)?.isDirectory == true else { return false }
        if isInsertion {
            guard mode == .manual else { return false }
            if let anchor, tree.entry(at: anchor) == nil { return false }
        }
        let storage = OutlineWorkspaceStorage(root: root, machineID: "")
        return urls.allSatisfy { url in
            guard url.isFileURL else { return false }
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
            guard let parentURL = try? storage.url(for: parent),
                  !parentURL.path.hasPrefix(canonical.path + "/") else { return false }
            // Do not reinterpret the workspace root or its hidden metadata as an external copy.
            if canonical == canonicalRoot { return false }
            guard let source = try? storage.relativePath(for: url) else {
                return !canonical.path.hasPrefix(canonicalRoot.path + "/")
            }
            guard source != anchor, source != parent, !parent.hasPrefix(source + "/") else { return false }
            if !isInsertion, Self.parent(of: source) == parent { return false }
            return tree.entry(at: source) != nil
        }
    }

    /// Build the complete destination order before moving, preserving all unaffected siblings.
    func inserting(_ path: String, removing source: String?, tree: OutlineWorkspaceEntry,
                   manualOrder: [String: [String]]) -> [String] {
        let siblings = tree.sorted(mode: .manual, manualOrder: manualOrder).entry(at: parent)?.children?.map(\.relativePath) ?? []
        let kept: (String) -> Bool = { $0 != source && $0 != path }
        var paths = siblings.filter(kept)
        var index = anchor.flatMap { siblings.firstIndex(of: $0) } ?? siblings.endIndex
        if case .after = self, index < siblings.endIndex { index += 1 }
        // A replaced item can itself be the anchor; retain its original slot after removing it.
        let insertion = siblings.prefix(index).filter(kept).count
        paths.insert(path, at: insertion)
        return paths
    }
}
