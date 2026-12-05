import AppKit
import SwiftUI

@MainActor
final class OutlineWorkspaceWindowBridge: NSObject, NSWindowDelegate {
    weak var previous: NSWindowDelegate?
    weak var model: OutlineWorkspaceWindow?
    var closing = false
    let controller: OutlineWorkspaceController
    init(model: OutlineWorkspaceWindow, controller: OutlineWorkspaceController, previous: NSWindowDelegate?) {
        self.model = model; self.controller = controller; self.previous = previous
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closing, let model else { return true }
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift), event.charactersIgnoringModifiers == "w", let id = model.state.selectedDocumentID {
            Task { await controller.closeTab(id, from: model) }
        } else {
            Task {
                if await controller.closeWindow(model) { closing = true; sender.close() }
            }
        }
        return false
    }
    func windowWillClose(_ notification: Notification) {
        if let model { controller.didCloseWindow(model.id) }
        previous?.windowWillClose?(notification)
    }
    func windowDidBecomeKey(_ notification: Notification) {
        controller.activeWindowID = model?.id
        previous?.windowDidBecomeKey?(notification)
    }
    func windowDidMove(_ notification: Notification) { controller.persistSoon(); previous?.windowDidMove?(notification) }
    func windowDidResize(_ notification: Notification) { controller.persistSoon(); previous?.windowDidResize?(notification) }
}

@MainActor
struct OutlineWorkspaceWindowAccess: NSViewRepresentable {
    let model: OutlineWorkspaceWindow
    let controller: OutlineWorkspaceController
    func makeNSView(context: Context) -> Resolver { Resolver(model: model, controller: controller) }
    func updateNSView(_ nsView: Resolver, context: Context) {}
    final class Resolver: NSView {
        let model: OutlineWorkspaceWindow
        let controller: OutlineWorkspaceController
        init(model: OutlineWorkspaceWindow, controller: OutlineWorkspaceController) {
            self.model = model; self.controller = controller
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.model.nativeWindow = window
                window.isRestorable = false
                window.tabbingMode = .disallowed
                if self.model.bridge == nil {
                    let bridge = OutlineWorkspaceWindowBridge(model: self.model, controller: self.controller, previous: window.delegate)
                    self.model.bridge = bridge; window.delegate = bridge
                    if let frame = self.model.state.frame {
                        let rect = NSRectFromString(frame)
                        if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) { window.setFrame(rect, display: true) }
                        else { window.center() }
                    }
                }
            }
        }
    }
}
