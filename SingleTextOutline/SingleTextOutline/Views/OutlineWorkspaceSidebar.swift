import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct OutlineWorkspaceSidebar: View {
    @ObservedObject var workspace: OutlineWorkspaceSession
    @ObservedObject var window: OutlineWorkspaceWindow
    @ObservedObject var controller: OutlineWorkspaceController
    @State private var showsSearch = false
    @State private var query = ""
    @State private var hits: [OutlineWorkspaceSearchHit] = []
    @State private var missing = 0
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchRequestID = UUID()
    @StateObject private var dropFeedback = OutlineWorkspaceDropFeedback()

    var body: some View {
        VStack(spacing: 8) {
            Picker("Navigator", selection: $showsSearch) {
                Text("Files").tag(false); Text("Search Results").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if showsSearch {
                OutlineSearchFieldView(query: query, status: .idle, isPresented: true,
                    showsDoneButton: false, placeholder: String(localized: "Search in Folder"),
                    onQueryChange: { query = $0 }, onSubmit: { runSearch(download: false) }, onEndSearch: { showsSearch = false })
                    .frame(height: 26)
                if searching { HStack { ProgressView().controlSize(.small); Button("Cancel") { searchRequestID = UUID(); searchTask?.cancel(); searching = false } } }
                if missing > 0 {
                    Text("Some Documents Were Not Searched").font(.caption).foregroundStyle(.secondary)
                    Button("Download and Search All") { runSearch(download: true) }.disabled(searching)
                }
                List(hits) { hit in
                    Button { Task { await controller.openSearchHit(hit, in: window) } } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(hit.title).lineLimit(1)
                            if !hit.snippet.isEmpty { Text(hit.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            } else {
                HStack {
                    ForEach(OutlineWorkspaceSortMode.allCases) { mode in
                        Button { workspace.state.sortMode = mode; controller.persistSoon() } label: {
                            Image(systemName: mode == .foldersFirst ? "folder" : (mode == .name ? "textformat.abc" : "hand.draw"))
                                .foregroundStyle(workspace.state.sortMode == mode ? Color.accentColor : .secondary)
                        }.help(mode == .foldersFirst ? String(localized: "Folders First") : (mode == .name ? String(localized: "Sort by Name") : String(localized: "Manual Order")))
                    }
                    Spacer()
                    Button { controller.newDocument(in: window) } label: { Image(systemName: "doc.badge.plus") }.help("New Document")
                    Button { Task { await controller.newFolder(in: workspace, parent: "") } } label: { Image(systemName: "folder.badge.plus") }.help("New Folder")
                }.buttonStyle(.borderless)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(workspace.tree.sorted(mode: workspace.state.sortMode, manualOrder: workspace.metadata.manualOrder).children ?? []) { entry in
                            OutlineWorkspaceTreeRow(entry: entry, workspace: workspace, window: window, controller: controller, dropFeedback: dropFeedback)
                        }
                        ZStack {
                            Color.clear
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                Text(workspace.root.lastPathComponent).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(Color.accentColor).padding(8)
                            .opacity(dropFeedback.destination?.isRoot == true ? 1 : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(dropFeedback.destination?.isRoot != true)
                        }
                        .frame(height: 60).contentShape(Rectangle())
                        .overlay(alignment: .top) {
                            OutlineWorkspaceDropLine().padding(.leading, 16)
                                .opacity(dropFeedback.destination == .atEnd("") ? 1 : 0)
                                .allowsHitTesting(false)
                        }
                        .onDrop(of: [UTType.fileURL], delegate: OutlineWorkspaceFileDrop(entry: nil, height: 60, workspace: workspace, controller: controller, feedback: dropFeedback))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    OutlineWorkspaceDropHighlight()
                        .opacity(dropFeedback.destination?.isRoot == true ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            if let error = workspace.syncError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
                    Text("Folder Settings Could Not Be Synced").font(.caption)
                    Spacer(minLength: 0)
                    Button("Retry") { Task { await controller.persistNow() } }
                }.help(error).padding(.vertical, 6)
            }
        }.padding(.horizontal, 8)
        .background(OutlineWorkspaceSidebarRedraw(window: window).frame(width: 0, height: 0))
        .onTapGesture { if controller.fileTreeFocus != workspace.id { controller.fileTreeFocus = workspace.id } }
        .onDisappear { searchRequestID = UUID(); searchTask?.cancel(); dropFeedback.clear() }
        .onChange(of: showsSearch) { _, _ in dropFeedback.clear() }
        .onChange(of: workspace.state.sortMode) { _, _ in dropFeedback.clear() }
    }

    private func runSearch(download: Bool) {
        searchTask?.cancel(); searching = true; missing = 0
        let requestID = UUID()
        searchRequestID = requestID
        searchTask = Task {
            do {
                let result = try await controller.search(query, workspace: workspace, downloadMissing: download)
                guard !Task.isCancelled, searchRequestID == requestID else { return }
                hits = result.hits; missing = result.missing; searching = false
            } catch is CancellationError {
                if searchRequestID == requestID { searching = false }
            } catch {
                guard searchRequestID == requestID else { return }
                searching = false; controller.report(error)
            }
        }
    }

}

/// Refresh the native sidebar pane after selection changes, even when a tab swap
/// leaves its hosting view's previously rendered row backgrounds on screen.
@MainActor
private struct OutlineWorkspaceSidebarRedraw: NSViewRepresentable {
    let window: OutlineWorkspaceWindow

    func makeNSView(context: Context) -> Resolver { Resolver(window: window) }
    func updateNSView(_ view: Resolver, context: Context) {}

    final class Resolver: NSView {
        private var selection: AnyCancellable?
        private var redrawScheduled = false

        init(window: OutlineWorkspaceWindow) {
            super.init(frame: .zero)
            selection = window.$selectedPath.removeDuplicates().sink { [weak self] _ in self?.requestRedraw() }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestRedraw() }
        }

        private func requestRedraw() {
            guard !redrawScheduled else { return }
            redrawScheduled = true
            // Published emits before the new path is stored. Let the selection
            // operation and editor replacement finish before refreshing the pane.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.redrawScheduled = false
                guard self.window != nil else { return }
                var pane: NSView = self
                while let parent = pane.superview, !(parent is NSSplitView) { pane = parent }
                self.invalidate(pane)
                pane.layoutSubtreeIfNeeded()
                pane.displayIfNeeded()
            }
        }

        private func invalidate(_ view: NSView) {
            view.needsLayout = true
            view.needsDisplay = true
            for child in view.subviews { invalidate(child) }
        }
    }
}

@MainActor
private struct OutlineWorkspaceTreeRow: View {
    let entry: OutlineWorkspaceEntry
    @ObservedObject var workspace: OutlineWorkspaceSession
    @ObservedObject var window: OutlineWorkspaceWindow
    let controller: OutlineWorkspaceController
    @ObservedObject var dropFeedback: OutlineWorkspaceDropFeedback

    // Read selection in the observing row, rather than capturing a snapshot in ForEach.
    private var isHighlighted: Bool {
        workspace.state.visibleSelectionPath(for: window.selectedPath) == entry.relativePath
    }

    private var cloudState: OutlineCloudFileState { controller.downloadState(for: entry, workspace: workspace) }

    var body: some View {
        Group {
            if entry.isDirectory {
                DisclosureGroup(isExpanded: Binding(get: { workspace.state.expandedFolders.contains(entry.relativePath) }, set: {
                    controller.setFolderExpanded($0, path: entry.relativePath, in: workspace)
                })) {
                    ForEach(entry.children ?? []) { child in
                        OutlineWorkspaceTreeRow(entry: child, workspace: workspace, window: window, controller: controller, dropFeedback: dropFeedback)
                    }
                } label: { rowLabel }
                .disclosureGroupStyle(OutlineWorkspaceTreeDisclosureStyle())
            } else {
                rowLabel.padding(.leading, OutlineWorkspaceTreeDisclosureStyle.indentation)
            }
        }
        .overlay(alignment: .top) {
            OutlineWorkspaceDropLine().padding(.leading, 16)
                .opacity(dropFeedback.destination == .before(entry.relativePath) ? 1 : 0)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            OutlineWorkspaceDropLine().padding(.leading, 16)
                .opacity(dropFeedback.destination == .after(entry.relativePath) ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contextMenu {
            if !entry.isDirectory, !cloudState.isAvailable {
                Button("Download to Open") { open(preview: true) }.disabled(cloudState.isInProgress)
            }
            if entry.isDirectory {
                Button("New Document") { controller.selectFileEntry(entry, in: window); controller.newDocument(in: window) }
                Button("New Folder") { Task { await controller.newFolder(in: workspace, parent: entry.relativePath) } }
            }
            Button("Rename") { Task { await controller.rename(entry, workspace: workspace) } }
            Button("Move to Trash") { Task { await controller.delete(entry, workspace: workspace) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([workspace.root.appendingPathComponent(entry.relativePath)]) }
        }
    }
    private var rowLabel: some View {
        GeometryReader { proxy in
            rowContent
                .frame(width: proxy.size.width, height: proxy.size.height)
                .onDrop(of: [UTType.fileURL], delegate: OutlineWorkspaceFileDrop(entry: entry, height: proxy.size.height, workspace: workspace, controller: controller, feedback: dropFeedback))
        }.frame(height: 28)
    }

    private var rowContent: some View {
        HStack(spacing: 5) {
            Image(systemName: entry.isDirectory ? "folder" : "doc")
                .foregroundStyle(entry.isDirectory ? .blue : .secondary)
                .frame(width: 16)
            Text(entry.displayName).lineLimit(1)
            Spacer(minLength: 0)
            if cloudState.isInProgress {
                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
            } else if case .failed = cloudState {
                Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
            } else if case .delayed = cloudState {
                Image(systemName: "clock").foregroundStyle(.secondary)
            } else if !cloudState.isAvailable {
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 3)
        .background(isHighlighted ? Color.accentColor.opacity(0.15) : .clear)
        .overlay {
            OutlineWorkspaceDropHighlight()
                .opacity(dropFeedback.destination == .into(entry.relativePath) ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .background(OutlineImmediateClickRegion { count in open(preview: count < 2) })
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .accessibilityValue(cloudState.detail)
        .help(cloudState.detail)
        .accessibilityAction { open(preview: true) }
        .onDrag { NSItemProvider(object: workspace.root.appendingPathComponent(entry.relativePath) as NSURL) }
    }
    private func open(preview: Bool) {
        controller.openFileEntry(entry, workspace: workspace, in: window, preview: preview)
    }
}

/// Keep hierarchy spacing independent of the system disclosure group's container style.
private struct OutlineWorkspaceTreeDisclosureStyle: DisclosureGroupStyle {
    static let indentation: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(width: Self.indentation, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(configuration.isExpanded ? Text("Collapse") : Text("Expand"))
                configuration.label
            }
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    configuration.content
                }
                .padding(.leading, Self.indentation)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
