import AppKit
import SwiftUI

/// Observe presses without taking over SwiftUI's drag, context menu, or button handling.
@MainActor
struct OutlineImmediateClickRegion: NSViewRepresentable {
    var excludedRect: NSRect?
    var onPress: (Int) -> Void

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        view.excludedRect = excludedRect
        view.onPress = onPress
    }
    static func dismantleNSView(_ view: Region, coordinator: ()) {
        OutlinePointerPressDispatcher.shared.remove(view)
        view.onPress = nil
    }

    final class Region: NSView {
        var excludedRect: NSRect?
        var onPress: ((Int) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { OutlinePointerPressDispatcher.shared.add(self) }
            else { OutlinePointerPressDispatcher.shared.remove(self) }
        }
        func contains(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
            let point = convert(event.locationInWindow, from: nil)
            return bounds.contains(point) && visibleRect.contains(point) && !(excludedRect?.contains(point) ?? false)
        }
    }
}

/// One monitor serves all rows; registrations never retain their views.
@MainActor
private final class OutlinePointerPressDispatcher {
    static let shared = OutlinePointerPressDispatcher()
    private struct Registration { weak var view: OutlineImmediateClickRegion.Region? }
    private var regions: [ObjectIdentifier: Registration] = [:]
    private var monitor: Any?

    func add(_ view: OutlineImmediateClickRegion.Region) {
        regions[ObjectIdentifier(view)] = Registration(view: view)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.press(event)
            return event
        }
    }
    func remove(_ view: OutlineImmediateClickRegion.Region) {
        regions.removeValue(forKey: ObjectIdentifier(view))
        regions = regions.filter { $0.value.view != nil }
        if regions.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
    private func press(_ event: NSEvent) {
        // A callback may rebuild the tree and remove registrations.
        let candidates = Array(regions.values)
        for registration in candidates {
            if let view = registration.view, view.contains(event) {
                view.onPress?(event.clickCount)
                return
            }
        }
    }
}
