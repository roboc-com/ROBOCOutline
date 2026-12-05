import AppKit
import SwiftUI

@MainActor
struct OutlineWorkspaceWindowRoot: View {
    @ObservedObject private var controller: OutlineWorkspaceController
    @StateObject private var window: OutlineWorkspaceWindow
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var fontSettings: OutlineEditorFontSettings

    init(windowID: UUID?) {
        self.init(windowID: windowID, controller: .shared)
    }

    init(windowID: UUID?, controller: OutlineWorkspaceController) {
        _controller = ObservedObject(wrappedValue: controller)
        _window = StateObject(wrappedValue: controller.window(windowID))
    }

    var body: some View {
        HSplitView {
            if window.state.showsFileTree, window.state.fileTreeVisible, let workspace = window.workspaceID.flatMap({ controller.workspaces[$0] }) {
                OutlineWorkspaceSidebar(workspace: workspace, window: window, controller: controller)
                    .frame(minWidth: 180, idealWidth: window.state.fileTreeWidth, maxWidth: 440)
                    .background(OutlineSplitPositionKeeper(position: $window.state.fileTreeWidth, minimumWidth: 180, maximumWidth: 440).frame(width: 0, height: 0))
            }
            VStack(spacing: 0) {
                if !window.state.tabs.isEmpty { tabBar; Divider() }
                if let id = window.state.selectedDocumentID, let session = controller.documents[id] {
                    OutlineWorkspaceDocumentView(controller: controller, session: session, window: window)
                        .id(id)
                } else {
                    welcome.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 420)
        .navigationTitle(window.workspaceID.flatMap { controller.workspaces[$0]?.root.lastPathComponent } ?? window.state.selectedDocumentID.flatMap { controller.documents[$0]?.title } ?? "ROBOC Outline")
        .background(OutlineWorkspaceWindowAccess(model: window, controller: controller).frame(width: 0, height: 0))
        .toolbar {
            if window.state.showsFileTree {
                Button { window.state.fileTreeVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                    .help("Toggle File Tree")
            }
            if !window.state.tabs.isEmpty {
                Button { window.state.headingNavigatorVisible.toggle() } label: { Image(systemName: "list.bullet.indent") }
                    .help("Toggle Heading Navigator")
                Button { Task { if let session = controller.documents[window.state.selectedDocumentID ?? UUID()] { _ = await controller.save(session) } } } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Save")
            }
        }
        .onAppear {
            if controller.windows[window.id] == nil { controller.windows[window.id] = window }
            controller.openWindow = { openWindow(value: $0) }
            controller.activeWindowID = window.id
            Task { await controller.start() }
        }
        .sheet(isPresented: $window.showingUnavailable) {
            VStack(spacing: 16) {
                Text("Folders That Could Not Be Opened").font(.headline)
                unavailableWorkspaces
                Button("Done") { window.showingUnavailable = false }
            }.padding(24).frame(minWidth: 400)
        }
        .sheet(isPresented: $window.showingHistory) {
            if let id = window.state.selectedDocumentID, let session = controller.documents[id] {
                OutlineVersionHistoryView(session: session, store: controller.localStore)
            }
        }
        .onDrop(of: [OutlineTabDragRegion.type], isTargeted: nil) { providers in
            controller.acceptTabDrop(providers, into: window)
        }
        .onChange(of: window.state) { _, _ in controller.persistSoon() }
        .onOpenURL { url in Task { do { _ = try await controller.openDocument(url, in: window.workspaceID == nil ? window : nil) } catch { controller.report(error) } } }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("ROBOC Outline").font(.title)
            Button("Open Folder…") { Task { await controller.chooseFolder() } }
            Button("Open Document…") { Task { await controller.chooseDocument(in: window) } }
            Button("New Document") { controller.newDocument(in: window) }
            unavailableWorkspaces
        }.padding()
        .focusedSceneValue(\.outlineEditorUndoActions, OutlineEditorUndoActions(
            undo: { if let editor = OutlineSearchUndoRouting.activeEditor { editor.undoManager?.undo() }
                else if let workspace = window.workspaceID.flatMap({ controller.workspaces[$0] }) { Task { await controller.undoFiles(workspace, redo: false) } } },
            redo: { if let editor = OutlineSearchUndoRouting.activeEditor { editor.undoManager?.redo() }
                else if let workspace = window.workspaceID.flatMap({ controller.workspaces[$0] }) { Task { await controller.undoFiles(workspace, redo: true) } } },
            canUndo: { OutlineSearchUndoRouting.activeEditor.map { $0.undoManager?.canUndo ?? false } ?? window.workspaceID.flatMap { controller.workspaces[$0]?.history.canUndo } ?? false },
            canRedo: { OutlineSearchUndoRouting.activeEditor.map { $0.undoManager?.canRedo ?? false } ?? window.workspaceID.flatMap { controller.workspaces[$0]?.history.canRedo } ?? false }))
    }

    private var unavailableWorkspaces: some View {
            ForEach(controller.unavailable) { reference in
                VStack {
                    Text(URL(fileURLWithPath: reference.path).lastPathComponent)
                    HStack {
                        Button("Retry") { Task { await controller.resolveUnavailable(reference, action: 0) } }
                        Button("Locate…") { Task { await controller.resolveUnavailable(reference, action: 1) } }
                        Button("Don't Open") { Task { await controller.resolveUnavailable(reference, action: 2) } }
                    }
                }
            }
    }

    private var tabBar: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(window.state.tabs, id: \.documentID) { tab in
                    if let session = controller.documents[tab.documentID] {
                        OutlineWorkspaceTab(session: session, window: window, controller: controller, preview: tab.isPreview)
                    }
                }
                Button { controller.newDocument(in: window) } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain).padding(.horizontal, 10).frame(height: 32).help("New Document")
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
        }
        .scrollIndicators(.hidden)
        .frame(height: 38)
        .background(.bar)
    }
}

@MainActor
private struct OutlineWorkspaceDocumentView: View {
    @ObservedObject var controller: OutlineWorkspaceController
    @ObservedObject var session: OutlineDocumentSession
    @ObservedObject var window: OutlineWorkspaceWindow
    private var navigatorWidth: Binding<Double> {
        Binding(get: { session.editor.navigatorWidth }, set: {
            session.editor.navigatorWidth = $0
            controller.persistSoon()
        })
    }
    private var fileUndoActions: OutlineEditorUndoActions? {
        guard let id = window.workspaceID, controller.fileTreeFocus == id, let workspace = controller.workspaces[id] else { return nil }
        return .init(undo: { Task { await controller.undoFiles(workspace, redo: false) } },
                     redo: { Task { await controller.undoFiles(workspace, redo: true) } },
                     canUndo: { workspace.history.canUndo }, canRedo: { workspace.history.canRedo })
    }
    var body: some View {
        VStack(spacing: 0) {
            if session.externalData != nil || !session.dismissedCloudConflicts.isEmpty {
                Button("Review Conflicting Changes…") { Task { await controller.reviewConflicts(session) } }.padding(6)
            }
            if session.isDeleted {
                Text("This file was deleted. Choose a location when saving.").font(.callout).padding(6).frame(maxWidth: .infinity).background(.yellow.opacity(0.15))
            }
            ContentView(document: $session.document, session: session.editor,
                navigatorVisibility: $window.state.headingNavigatorVisible,
                navigatorWidth: navigatorWidth, usesNativeNavigation: false,
                fileUndoActions: fileUndoActions,
                viewCache: window.editorViewCache,
                onEditorInteraction: { if controller.fileTreeFocus != nil { controller.fileTreeFocus = nil } })
                .environment(\.outlineDocumentUndoManager, session.undoManager)
                .disabled(session.isClosing).allowsHitTesting(!session.isClosing)
        }
    }
}

@MainActor
private struct OutlineWorkspaceTab: View {
    @ObservedObject var session: OutlineDocumentSession
    @ObservedObject var window: OutlineWorkspaceWindow
    let controller: OutlineWorkspaceController
    let preview: Bool
    @State private var isHovered = false

    private var isSelected: Bool { window.state.selectedDocumentID == session.id }

    var body: some View {
        HStack(spacing: 7) {
            Button { Task { await controller.closeTab(session.id, from: window) } } label: { Image(systemName: "xmark").font(.caption).frame(width: 16, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Close Tab")
            Text(session.displayTitle).italic(preview)
                .fontWeight(isSelected ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 200)
                .overlay(OutlineTabDragRegion(title: session.displayTitle, documentID: session.id, source: window, controller: controller))
            if session.isDirty { Circle().fill(.secondary).frame(width: 6, height: 6).accessibilityLabel("Unsaved Changes") }
        }
        .foregroundStyle(isSelected || isHovered ? Color.primary : Color.secondary)
        .padding(.horizontal, 10)
        .frame(minWidth: 120, minHeight: 32)
        .background(OutlineWorkspaceTabBackground(isSelected: isSelected, isHovered: isHovered))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { controller.selectDocument(session.id, in: window) }
        .background(OutlineImmediateClickRegion(excludedRect: NSRect(x: 10, y: 4, width: 16, height: 24)) { count in
            controller.selectDocument(session.id, in: window)
            if count > 1 { controller.pin(session.id) }
        })
        .contextMenu {
            Button("Move to New Window") { controller.detach(session.id, from: window) }
            Button("Close Tab") { Task { await controller.closeTab(session.id, from: window) } }
        }
    }
}

/// Shared tab drawing; selection, closing, and dragging stay in the interactive view.
private struct OutlineWorkspaceTabBackground: View {
    let isSelected: Bool
    let isHovered: Bool

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7)
    }

    var body: some View {
        shape
            .fill(isSelected ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(isHovered ? 0.08 : 0.035))
            .overlay {
                if isSelected { shape.fill(Color.accentColor.opacity(0.08)) }
            }
            .overlay {
                shape.strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .overlay(alignment: .bottom) {
                if isSelected { Rectangle().fill(Color.accentColor).frame(height: 3) }
            }
            .allowsHitTesting(false)
    }
}
