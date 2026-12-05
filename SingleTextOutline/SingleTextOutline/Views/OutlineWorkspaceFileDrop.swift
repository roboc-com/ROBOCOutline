import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A sidebar owns exactly one hover destination, including when the pointer crosses nested rows.
@MainActor
final class OutlineWorkspaceDropFeedback: ObservableObject {
    @Published var destination: OutlineWorkspaceDropDestination?
    private var dragChangeCount: Int?
    private var requestID = UUID()
    private var urls: [URL]?
    private var pendingDestination: OutlineWorkspaceDropDestination?
    private var owner: String?
    private var hoverRevision = UUID()

    func update(_ candidate: OutlineWorkspaceDropDestination, owner: String, providers incoming: [NSItemProvider],
                workspace: OutlineWorkspaceSession, dragChangeCount: Int = NSPasteboard(name: .drag).changeCount) {
        hoverRevision = UUID()
        self.owner = owner
        pendingDestination = candidate
        // SwiftUI can return fresh NSItemProvider wrappers for the same drag. The drag
        // pasteboard's ownership count is stable across row updates and redraws.
        if self.dragChangeCount != dragChangeCount {
            self.dragChangeCount = dragChangeCount; urls = nil
            let request = UUID(); requestID = request
            Task {
                let loaded = await Self.load(incoming)
                guard requestID == request else { return }
                urls = loaded
                refresh(workspace)
            }
        }
        refresh(workspace)
    }

    private func refresh(_ workspace: OutlineWorkspaceSession) {
        let valid = pendingDestination.flatMap { candidate in
            urls.map { candidate.accepts($0, root: workspace.root, tree: workspace.tree, mode: workspace.state.sortMode) } == true ? candidate : nil
        }
        if destination != valid { destination = valid }
    }

    func exit(owner: String) {
        guard self.owner == owner else { return }
        let revision = hoverRevision
        // A redraw or a row boundary can send exit immediately followed by enter.
        // Coalesce that handoff instead of publishing a temporary empty destination.
        Task { @MainActor in
            await Task.yield()
            guard hoverRevision == revision, self.owner == owner else { return }
            self.owner = nil; pendingDestination = nil
            if destination != nil { destination = nil }
        }
    }

    func clear() {
        requestID = UUID(); hoverRevision = UUID(); dragChangeCount = nil
        urls = nil; owner = nil; pendingDestination = nil
        if destination != nil { destination = nil }
    }

    func proposal(root: URL) -> DropProposal {
        guard let urls else { return DropProposal(operation: .copy) }
        guard destination != nil else { return DropProposal(operation: .forbidden) }
        let storage = OutlineWorkspaceStorage(root: root, machineID: "")
        return DropProposal(operation: urls.allSatisfy { (try? storage.relativePath(for: $0)) != nil } ? .move : .copy)
    }

    static func load(_ providers: [NSItemProvider]) async -> [URL] {
        // Preserve the drag's item order, rather than the completion order of asynchronous providers.
        var urls: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { value, _ in
                    continuation.resume(returning: value as? URL)
                }
            }
            guard let url else { return [] }
            urls.append(url)
        }
        return urls
    }
}

@MainActor
struct OutlineWorkspaceFileDrop: DropDelegate {
    let entry: OutlineWorkspaceEntry?
    let height: CGFloat
    let workspace: OutlineWorkspaceSession
    let controller: OutlineWorkspaceController
    let feedback: OutlineWorkspaceDropFeedback

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [UTType.fileURL]) }
    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return feedback.proposal(root: workspace.root)
    }
    func dropExited(info: DropInfo) { feedback.exit(owner: entry?.relativePath ?? "") }
    func performDrop(info: DropInfo) -> Bool {
        let destination = candidate(info)
        let providers = info.itemProviders(for: [UTType.fileURL])
        feedback.clear()
        guard !providers.isEmpty else { return false }
        Task {
            let urls = await OutlineWorkspaceDropFeedback.load(providers)
            await controller.dropFiles(urls, destination: destination, workspace: workspace)
        }
        return true
    }
    private func candidate(_ info: DropInfo) -> OutlineWorkspaceDropDestination {
        .resolve(entry: entry, y: info.location.y, height: height, mode: workspace.state.sortMode)
    }
    private func update(_ info: DropInfo) {
        feedback.update(candidate(info), owner: entry?.relativePath ?? "", providers: info.itemProviders(for: [UTType.fileURL]), workspace: workspace)
    }
}

/// Drop feedback is independent of selection, click handling and file mutation.
struct OutlineWorkspaceDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.accentColor.opacity(0.12))
            .overlay { RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 2) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct OutlineWorkspaceDropLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
            Rectangle().fill(Color.accentColor).frame(height: 2)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
