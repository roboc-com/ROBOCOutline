import AppKit

/// Await native window-modal sheets without blocking the main actor. Other
/// workspace windows and the caller's cancellation path remain responsive.
@MainActor
enum OutlineWorkspaceDialogs {
    static var alertHandler: ((NSAlert) async -> NSApplication.ModalResponse)?
    static var saveDestinationHandler: ((NSSavePanel) async -> URL?)?

    static func saveDestination(named name: String, directory: URL?, on window: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.robocOutlineDocument]
        panel.nameFieldStringValue = name
        panel.directoryURL = directory
        if let saveDestinationHandler { return await saveDestinationHandler(panel) }
        guard await present(panel, on: window) == .OK else { return nil }
        return panel.url
    }

    static func present(_ panel: NSSavePanel, on proposed: NSWindow?) async -> NSApplication.ModalResponse {
        let candidate = proposed ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && !$0.isSheet }
        let parent = candidate?.sheetParent ?? candidate
        if let parent {
            while parent.attachedSheet != nil {
                if Task.isCancelled { return .cancel }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: parent) { continuation.resume(returning: $0) }
            }
        }
        return await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
    }

    static func present(_ alert: NSAlert, on proposed: NSWindow?) async -> NSApplication.ModalResponse {
        if let alertHandler { return await alertHandler(alert) }
        let candidate = proposed ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && !$0.isSheet }
        var parent = candidate?.sheetParent ?? candidate
        var temporary: NSWindow?
        if parent == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = String(localized: "ROBOC Outline")
            window.center(); window.makeKeyAndOrderFront(nil)
            parent = window; temporary = window
        }
        guard let parent else { return .alertSecondButtonReturn }
        while parent.attachedSheet != nil {
            if Task.isCancelled { temporary?.close(); return .alertSecondButtonReturn }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let result: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: parent) { continuation.resume(returning: $0) }
        }
        temporary?.close()
        return result
    }
}
