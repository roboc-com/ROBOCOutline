import AppKit
import SwiftUI

@MainActor
struct OutlineTabDragRegion: NSViewRepresentable {
    static let type = "com.roboc.apple.roboc-outline.document-tab"
    let title: String
    let documentID: UUID
    let source: OutlineWorkspaceWindow
    let controller: OutlineWorkspaceController
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.title = title; view.documentID = documentID; view.source = source; view.controller = controller
    }
    final class DragView: NSView, NSDraggingSource {
        var title = ""
        var documentID = UUID()
        weak var source: OutlineWorkspaceWindow?
        weak var controller: OutlineWorkspaceController?
        var mouseDownEvent: NSEvent?
        var initialPoint = NSPoint.zero
        var dragging = false
        var cancelled = false
        var monitor: Any?
        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let detach = NSMenuItem(title: String(localized: "Move to New Window"), action: #selector(moveToNewWindow), keyEquivalent: "")
            let close = NSMenuItem(title: String(localized: "Close Tab"), action: #selector(closeTab), keyEquivalent: "")
            detach.target = self; close.target = self
            menu.items = [detach, close]
            return menu
        }
        @objc private func moveToNewWindow() {
            if let controller, let source { controller.detach(documentID, from: source) }
        }
        @objc private func closeTab() {
            if let controller, let source { Task { await controller.closeTab(documentID, from: source) } }
        }
        override func mouseDown(with event: NSEvent) {
            mouseDownEvent = event
            initialPoint = event.locationInWindow; dragging = false; cancelled = false
        }
        override func mouseDragged(with event: NSEvent) {
            guard !dragging, hypot(event.locationInWindow.x - initialPoint.x, event.locationInWindow.y - initialPoint.y) > 4 else { return }
            dragging = true
            let item = NSPasteboardItem()
            item.setString(documentID.uuidString, forType: NSPasteboard.PasteboardType(OutlineTabDragRegion.type))
            let draggingItem = NSDraggingItem(pasteboardWriter: item)
            let image = NSImage(size: NSSize(width: max(bounds.width, 100), height: 26))
            image.lockFocus()
            NSColor.controlBackgroundColor.setFill(); NSRect(origin: .zero, size: image.size).fill()
            (title as NSString).draw(at: NSPoint(x: 8, y: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
            image.unlockFocus()
            draggingItem.setDraggingFrame(bounds, contents: image)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] value in
                if value.keyCode == 53 { self?.cancelled = true }
                return value
            }
            beginDraggingSession(with: [draggingItem], event: mouseDownEvent ?? event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard operation.isEmpty, !cancelled, let controller, let source else { return }
            if !controller.windows.values.contains(where: { $0.nativeWindow?.frame.contains(screenPoint) == true }) {
                controller.detach(documentID, from: source)
            }
        }
    }
}
