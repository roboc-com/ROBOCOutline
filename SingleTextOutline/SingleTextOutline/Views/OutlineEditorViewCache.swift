import AppKit
import SwiftUI

/// A small per-window cache. Editing/Undo state remains owned by the document session.
@MainActor
final class OutlineEditorViewCache {
    final class Entry {
        weak var session: OutlineEditorSession?
        var scrollView: NSScrollView?
        var coordinator: OutlineTextEditorView.Coordinator?
        var projection: OutlineEditorProjectionCache?
        var navigatorView: NSHostingView<HeadingNavigatorView>?
        var navigatorInput: OutlineHeadingNavigatorInput?
        init(session: OutlineEditorSession) { self.session = session }
    }

    let capacity: Int
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var recent: [ObjectIdentifier] = []
    var count: Int { entries.count }

    init(capacity: Int = 3) { self.capacity = max(1, capacity) }

    func entry(for session: OutlineEditorSession) -> Entry {
        // SwiftUI may finish an old view update after its document has closed.
        guard !session.isClosed else { return Entry(session: session) }
        let key = ObjectIdentifier(session)
        let entry = entries[key] ?? Entry(session: session)
        entries[key] = entry
        recent.removeAll { $0 == key }
        recent.append(key)
        while recent.count > capacity { entries.removeValue(forKey: recent.removeFirst()) }
        return entry
    }

    func remove(_ session: OutlineEditorSession) {
        let key = ObjectIdentifier(session)
        entries.removeValue(forKey: key)
        recent.removeAll { $0 == key }
    }

    func removeAll() {
        entries.removeAll()
        recent.removeAll()
    }
}

struct OutlineEditorProjectionCache {
    var document: OutlineTextDocument
    var scope: OutlineEditorScope
    var collapsedIDs: Set<OutlineBlockID>
    var context: OutlineEditorProjectionContext
}

struct OutlineHeadingNavigatorInput: Equatable {
    var document: OutlineTextDocument
    var scope: OutlineEditorScope
    var selectedIDs: Set<OutlineBlockID>
    var collapsedIDs: Set<OutlineBlockID> = []
}

/// The navigator has no scene commands; keep its view state and layout with the editor.
@MainActor
struct OutlineCachedHeadingNavigator: NSViewRepresentable {
    var content: HeadingNavigatorView
    var input: OutlineHeadingNavigatorInput
    weak var entry: OutlineEditorViewCache.Entry?

    func makeNSView(context: Context) -> NSHostingView<HeadingNavigatorView> {
        if let cached = entry?.navigatorView { return cached }
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        entry?.navigatorView = view
        entry?.navigatorInput = input
        return view
    }

    func updateNSView(_ view: NSHostingView<HeadingNavigatorView>, context: Context) {
        guard entry?.navigatorInput != input else { return }
        view.rootView = content
        entry?.navigatorInput = input
    }
}
