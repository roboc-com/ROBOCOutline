import AppKit
import SwiftUI

/// Keep user-selected widths when switching tabs changes a pane's intrinsic size.
@MainActor
struct OutlineSplitPositionKeeper: NSViewRepresentable {
    @Binding var position: Double
    var minimumWidth: CGFloat
    var maximumWidth: CGFloat

    func makeNSView(context: Context) -> Resolver {
        Resolver(position: $position, minimumWidth: minimumWidth, maximumWidth: maximumWidth)
    }
    func updateNSView(_ view: Resolver, context: Context) {
        view.position = $position
        view.minimumWidth = minimumWidth
        view.maximumWidth = maximumWidth
        view.restore()
    }

    final class Resolver: NSView {
        var position: Binding<Double>
        var minimumWidth: CGFloat
        var maximumWidth: CGFloat
        weak var split: NSSplitView?
        private var observer: NSObjectProtocol?
        private var mouseMonitor: Any?
        private struct DividerDrag {
            let id = UUID()
            let initialWidth: Double
            var hasMoved = false
        }
        private var dividerDrag: DividerDrag?
        private var isDraggingDivider: Bool { dividerDrag != nil }
        private var isRestoring = false

        init(position: Binding<Double>, minimumWidth: CGFloat, maximumWidth: CGFloat) {
            self.position = position
            self.minimumWidth = minimumWidth
            self.maximumWidth = maximumWidth
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); restore() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); restore() }
        override func layout() { super.layout(); restore() }

        private func connect() {
            var current = superview
            var ancestor: NSSplitView?
            while let view = current {
                if let found = view as? NSSplitView { ancestor = found; break }
                current = view.superview
            }
            guard ancestor !== split else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            split = ancestor
            dividerDrag = nil
            guard let split else { observer = nil; return }
            observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didResize() }
            }
            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                    self?.trackDivider(event)
                    return event
                }
            }
        }

        func trackDivider(_ event: NSEvent) {
            if event.type == .leftMouseUp { finishDividerDrag(); return }
            guard event.type == .leftMouseDown else { return }
            finishDividerDrag()
            guard let split, let parent = split.superview,
                  event.window === split.window, split.arrangedSubviews.count > 1 else { return }
            // Let AppKit's hit testing account for the native divider's full drag area.
            // SwiftUI can give the divider its own view, so also accept hits on
            // split-owned chrome that belongs to neither content pane.
            guard let hit = split.hitTest(parent.convert(event.locationInWindow, from: nil)),
                  !split.arrangedSubviews.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) else { return }
            let drag = DividerDrag(initialWidth: Double(split.arrangedSubviews[0].frame.width))
            dividerDrag = drag

            // NSSplitView consumes mouse-up in its nested event-tracking loop,
            // outside local event monitors. Default-mode work runs after that
            // tracking loop ends; do not infer tracking from hardware buttons.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard self?.dividerDrag?.id == drag.id else { return }
                    self?.finishDividerDrag()
                }
            }
        }

        private func recordDraggedWidth() {
            guard var drag = dividerDrag, let split, let pane = split.arrangedSubviews.first else { return }
            let width = Double(pane.frame.width)
            if abs(width - drag.initialWidth) > 0.5 { drag.hasMoved = true }
            dividerDrag = drag
            guard drag.hasMoved else { return }
            if abs(position.wrappedValue - width) > 0.5 { position.wrappedValue = width }
        }

        private func finishDividerDrag() {
            guard isDraggingDivider else { return }
            recordDraggedWidth()
            dividerDrag = nil
        }

        private func didResize() {
            guard !isRestoring, let split, split.arrangedSubviews.count > 1 else { return }
            if isDraggingDivider {
                recordDraggedWidth()
            } else {
                restore()
            }
        }

        func restore() {
            connect()
            guard !isRestoring, !isDraggingDivider, let split, split.arrangedSubviews.count > 1,
                  split.bounds.width > 0 else { return }
            let available = max(split.bounds.width - split.dividerThickness - 200, minimumWidth)
            let preferred = position.wrappedValue.isFinite ? CGFloat(position.wrappedValue) : minimumWidth
            let desired = min(max(preferred, minimumWidth), min(maximumWidth, available))
            guard abs(split.arrangedSubviews[0].frame.width - desired) > 0.5 else { return }
            // Apply within layout/resize, before drawing; never defer a visible correction.
            isRestoring = true
            defer { isRestoring = false }
            split.setPosition(desired, ofDividerAt: 0)
        }
    }
}
