import AppKit
import SwiftUI

struct OutlineWorkspaceCommands: Commands {
    @ObservedObject private var controller = OutlineWorkspaceController.shared
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Document") { controller.newDocument(in: controller.activeWindow) }.keyboardShortcut("n")
            Button("Open Document…") { Task { await controller.chooseDocument(in: controller.activeWindow) } }.keyboardShortcut("o")
            Divider()
            Button("Open Folder…") { Task { await controller.chooseFolder() } }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .sidebar) {
            Button("Toggle File Tree") { controller.activeWindow?.state.fileTreeVisible.toggle() }
                .keyboardShortcut("1", modifiers: [.command, .control])
                .disabled(controller.activeWindow?.state.showsFileTree != true)
            Button("Toggle Heading Navigator") { controller.activeWindow?.state.headingNavigatorVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(controller.activeDocument == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { Task { if let session = controller.activeDocument { _ = await controller.save(session) } } }
                .keyboardShortcut("s").disabled(controller.activeDocument == nil)
            Button("Save All") { Task { for session in controller.documents.values where session.isDirty { _ = await controller.save(session) } } }
                .keyboardShortcut("s", modifiers: [.command, .option]).disabled(controller.documents.isEmpty)
            Button("Version History…") { controller.activeWindow?.showingHistory = true }.disabled(controller.activeDocument == nil)
            Divider()
            Button {
                Task {
                    guard let window = controller.activeWindow else { return }
                    if let id = window.state.selectedDocumentID { await controller.closeTab(id, from: window) }
                    else { window.nativeWindow?.performClose(nil) }
                }
            } label: { Text(controller.activeDocument == nil ? String(localized: "Close Window") : String(localized: "Close Tab")) }
                .keyboardShortcut("w").disabled(controller.activeWindow == nil)
            Button("Close Window") { controller.activeWindow?.nativeWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift]).disabled(controller.activeWindow == nil)
            Button("Unavailable Folders…") { controller.activeWindow?.showingUnavailable = true }.disabled(controller.unavailable.isEmpty)
            Button("Close Folder") { Task { await controller.closeActiveWorkspace() } }.disabled(controller.activeWindow?.workspaceID == nil)
        }
    }
}

@MainActor
final class OutlineWorkspaceApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if NSClassFromString("XCTestCase") != nil { return .terminateNow }
        Task { let result = await OutlineWorkspaceController.shared.requestTermination(); sender.reply(toApplicationShouldTerminate: result) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldRestoreSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func application(_ application: NSApplication, open urls: [URL]) {
        Task {
            let controller = OutlineWorkspaceController.shared
            for _ in 0..<100 where controller.openWindow == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            for url in urls {
                do { _ = try await controller.openDocument(url) } catch { controller.report(error) }
            }
        }
    }
}
