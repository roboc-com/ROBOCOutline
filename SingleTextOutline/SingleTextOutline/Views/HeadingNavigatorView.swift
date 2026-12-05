import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

private let headingNavigatorAutoScrollLogger = Logger(
    subsystem: "com.roboc.apple.RobocOutline",
    category: "HeadingNavigatorAutoScroll"
)

private let headingNavigatorRowHeight: CGFloat = 32
private let headingNavigatorBaseIndent: CGFloat = 8
private let headingNavigatorChildIndent: CGFloat = 20
private let headingNavigatorDisclosureWidth: CGFloat = 16
private let headingNavigatorDisclosureSpacing: CGFloat = 6
private let headingNavigatorRowTrailingPadding: CGFloat = 16
private let headingNavigatorMinimumVisibleTitleWidth: CGFloat = 96
private let headingNavigatorAutoScrollEdgeThreshold: CGFloat = 36
private let headingNavigatorAutoScrollMaxStep: CGFloat = 14
private let headingNavigatorAutoScrollInterval: TimeInterval = 1.0 / 60.0
private let headingNavigatorDropLineHeight: CGFloat = 4
private let headingNavigatorExpansionAnimation = Animation.easeInOut(duration: 0.16)

struct HeadingNavigatorView: View {
    var showsNavigationTitle = true
    var document: OutlineTextDocument
    var collapsedHeadingIDs: Set<OutlineBlockID> = []
    var onSetHeadingCollapsed: (OutlineBlockID, Bool) -> Void = { _, _ in }
    var onInteraction: () -> Void = {}
    @Binding var selection: OutlineEditorScope
    @Binding var selectedHeadingIDs: Set<OutlineBlockID>
    var canMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool
    var onMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool

    @State private var draggingHeadingIDs: [OutlineBlockID] = []
    @State private var activeDropDestination: OutlineHeadingMoveDestination?
    @State private var selectionAnchorID: OutlineBlockID?
    @State private var temporaryDropExpandedHeadingIDs: Set<OutlineBlockID> = []
    @State private var sidebarAutoScroller = HeadingNavigatorAutoScroller()
    @State private var horizontalContentViewport: HeadingNavigatorContentClip.Viewport?
    @Namespace private var scrollCoordinateSpace

    private var headingTree: [HeadingNavigatorNode] {
        HeadingNavigatorNode.tree(from: document.blocks)
    }

    private var effectiveCollapsedHeadingIDs: Set<OutlineBlockID> {
        collapsedHeadingIDs.subtracting(temporaryDropExpandedHeadingIDs)
    }

    private var visibleHeadingRows: [HeadingNavigatorVisibleRow] {
        HeadingNavigatorVisibleRow.rows(
            from: headingTree,
            collapsedIDs: effectiveCollapsedHeadingIDs
        )
    }

    private var visibleHeadingRowIDs: [OutlineBlockID] {
        visibleHeadingRows.map(\.id)
    }

    private var orderedHeadingIDs: [OutlineBlockID] {
        document.blocks.compactMap { block in
            block.kind == .heading ? block.id : nil
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let contentWidth = navigatorContentWidth(for: proxy.size.width)
            let allowsHorizontalScroll = needsHorizontalScroll(for: proxy.size.width)
            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HeadingNavigatorScrollViewResolver { scrollView in
                        configureSidebarScrollView(
                            scrollView,
                            allowsHorizontalScroll: allowsHorizontalScroll
                        )
                    }
                    .frame(width: 0, height: 0)

                    HeadingNavigatorRootRow(isSelected: selectedHeadingIDs.isEmpty)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectDocument()
                        }

                    ForEach(visibleHeadingRows) { row in
                        headingNavigatorRow(for: row)
                            .transition(.headingNavigatorRowExpansion)
                    }
                }
                .frame(width: contentWidth, alignment: .topLeading)
                .frame(minHeight: proxy.size.height, alignment: .topLeading)
                .mask {
                    GeometryReader { contentGeometry in
                        HeadingNavigatorContentClip(
                            viewport: allowsHorizontalScroll ? horizontalContentViewport?.frame : nil,
                            contentOrigin: contentGeometry.frame(in: .named(scrollCoordinateSpace)).origin
                        )
                    }
                }
                .padding(.leading, allowsHorizontalScroll ? horizontalContentViewport?.leadingScrollPadding ?? 0 : 0)
                .padding(.trailing, allowsHorizontalScroll ? horizontalContentViewport?.trailingScrollPadding ?? 0 : 0)
                .animation(headingNavigatorExpansionAnimation, value: visibleHeadingRowIDs)
            }
            .frame(
                width: proxy.size.width,
                height: proxy.size.height,
                alignment: .topLeading
            )
            .coordinateSpace(name: scrollCoordinateSpace)
        }
        .modifier(HeadingNavigatorTitle(isVisible: showsNavigationTitle))
        .simultaneousGesture(TapGesture().onEnded { onInteraction() })
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 360)
        #endif
    }

    private func navigatorContentWidth(for viewportWidth: CGFloat) -> CGFloat {
        let viewportWidth = max(viewportWidth, 0)
        return max(viewportWidth, deepestHeadingMinimumReadableWidth)
    }

    private func needsHorizontalScroll(for viewportWidth: CGFloat) -> Bool {
        deepestHeadingMinimumReadableWidth > max(viewportWidth, 0)
    }

    private var deepestHeadingMinimumReadableWidth: CGFloat {
        let maxDepth = visibleHeadingRows.map(\.depth).max() ?? 0
        return headingNavigatorBaseIndent
            + CGFloat(maxDepth) * headingNavigatorChildIndent
            + headingNavigatorDisclosureWidth
            + headingNavigatorDisclosureSpacing
            + headingNavigatorMinimumVisibleTitleWidth
            + headingNavigatorRowTrailingPadding
    }

    private func configureSidebarScrollView(
        _ scrollView: NSScrollView?,
        allowsHorizontalScroll: Bool
    ) {
        guard let scrollView else {
            headingNavigatorAutoScrollLogger.debug("scrollView unresolved")
            return
        }

        sidebarAutoScroller.scrollView = scrollView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = allowsHorizontalScroll
        scrollView.autohidesScrollers = true
        scrollView.horizontalScrollElasticity = allowsHorizontalScroll ? .automatic : .none

        let viewport = allowsHorizontalScroll
            ? HeadingNavigatorContentClip.viewport(in: scrollView)
            : nil
        if horizontalContentViewport != viewport {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                horizontalContentViewport = viewport
            }
        }

        if !allowsHorizontalScroll {
            let clipView = scrollView.contentView
            let visibleRect = clipView.documentVisibleRect
            guard visibleRect.origin.x != 0 else {
                return
            }

            clipView.scroll(to: NSPoint(x: 0, y: visibleRect.origin.y))
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    private func headingNavigatorRow(for row: HeadingNavigatorVisibleRow) -> some View {
        HeadingNavigatorRow(
            node: row.node,
            depth: row.depth,
            hasChildren: row.hasChildren,
            isExpanded: row.isExpanded,
            isSelected: selectedHeadingIDs.contains(row.node.id),
            isActiveDropTarget: activeDropDestination?.targets(row.node.id) ?? false,
            dropDestination: activeDropDestination,
            draggingHeadingIDs: $draggingHeadingIDs,
            activeDropDestination: $activeDropDestination,
            canMoveHeadings: canMoveHeadings,
            onMoveHeadings: onMoveHeadings,
            onDropDestinationChange: updateActiveDropDestination,
            onDropLocationChange: updateSidebarAutoScroll,
            onDropExited: clearActiveDropDestination,
            onDropFinished: finishDrop,
            onSelect: {
                selectHeading(row.node.id)
            },
            onBeginDrag: {
                beginDrag(from: row.node.id)
            },
            onToggleExpansion: {
                toggleNavigatorExpansion(row.node.id)
            }
        )
    }

    private func toggleNavigatorExpansion(_ id: OutlineBlockID) {
        withAnimation(headingNavigatorExpansionAnimation) {
            onSetHeadingCollapsed(id, !effectiveCollapsedHeadingIDs.contains(id))
            temporaryDropExpandedHeadingIDs.remove(id)
        }
    }

    private func selectDocument() {
        selectedHeadingIDs = []
        selectionAnchorID = nil
        selection = .document
    }

    private func selectHeading(_ id: OutlineBlockID) {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        let isCommandClick = modifiers.contains(.command)
        let isShiftClick = modifiers.contains(.shift)

        if isShiftClick,
           let anchorID = selectionAnchorID,
           let rangeSelection = headingIDRange(from: anchorID, to: id) {
            selectedHeadingIDs = Set(rangeSelection)
        } else if isCommandClick {
            if selectedHeadingIDs.contains(id) {
                selectedHeadingIDs.remove(id)
            } else {
                selectedHeadingIDs.insert(id)
                selectionAnchorID = id
            }
        } else {
            selectedHeadingIDs = [id]
            selectionAnchorID = id
        }

        updateEditorScopeFromNavigatorSelection()
    }

    private func beginDrag(from id: OutlineBlockID) -> NSItemProvider {
        let sourceIDs: [OutlineBlockID]
        if selectedHeadingIDs.contains(id) {
            sourceIDs = orderedHeadingIDs(in: selectedHeadingIDs)
        } else {
            sourceIDs = [id]
        }

        draggingHeadingIDs = sourceIDs
        temporaryDropExpandedHeadingIDs = []
        headingNavigatorAutoScrollLogger.info("beginDrag sourceCount=\(sourceIDs.count, privacy: .public) visibleRows=\(visibleHeadingRows.count, privacy: .public)")
        updateSidebarAutoScroll()
        let payload = sourceIDs.map(\.rawValue).joined(separator: "\n")
        return NSItemProvider(object: payload as NSString)
    }

    private func headingIDRange(
        from anchorID: OutlineBlockID,
        to id: OutlineBlockID
    ) -> [OutlineBlockID]? {
        guard let anchorIndex = orderedHeadingIDs.firstIndex(of: anchorID),
              let targetIndex = orderedHeadingIDs.firstIndex(of: id)
        else {
            return nil
        }

        let bounds = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        return bounds.map { orderedHeadingIDs[$0] }
    }

    private func updateEditorScopeFromNavigatorSelection() {
        if let firstSelected = orderedHeadingIDs(in: selectedHeadingIDs).first {
            selection = .headingSubtree(firstSelected)
        } else {
            selection = .document
        }
    }

    private func orderedHeadingIDs(in ids: Set<OutlineBlockID>) -> [OutlineBlockID] {
        document.blocks.compactMap { block in
            block.kind == .heading && ids.contains(block.id) ? block.id : nil
        }
    }

    private func updateActiveDropDestination(_ destination: OutlineHeadingMoveDestination?) {
        activeDropDestination = destination
        updateTemporaryDropExpansion(for: destination)
        restoreTemporaryDropExpansionIfNeeded(for: destination)
    }

    private func clearActiveDropDestination() {
        activeDropDestination = nil
        headingNavigatorAutoScrollLogger.debug("dropExited pointer=\(telemetryPoint(NSEvent.mouseLocation), privacy: .public)")
        sidebarAutoScroller.stopIfPointerOutside(NSEvent.mouseLocation)
    }

    private func finishDrop() {
        headingNavigatorAutoScrollLogger.info("finishDrop sourceCount=\(draggingHeadingIDs.count, privacy: .public)")
        activeDropDestination = nil
        draggingHeadingIDs = []
        temporaryDropExpandedHeadingIDs = []
        sidebarAutoScroller.stop()
    }

    private func updateSidebarAutoScroll() {
        guard !draggingHeadingIDs.isEmpty else {
            sidebarAutoScroller.stop()
            return
        }

        headingNavigatorAutoScrollLogger.debug("trackRequested sourceCount=\(draggingHeadingIDs.count, privacy: .public) pointer=\(telemetryPoint(NSEvent.mouseLocation), privacy: .public)")
        sidebarAutoScroller.track(pointerScreenLocation: NSEvent.mouseLocation)
    }

    private func updateTemporaryDropExpansion(for destination: OutlineHeadingMoveDestination?) {
        guard case .asChild(of: let targetID) = destination,
              effectiveCollapsedHeadingIDs.contains(targetID),
              headingHasNavigatorChildren(targetID)
        else {
            return
        }

        withAnimation(headingNavigatorExpansionAnimation) {
            _ = temporaryDropExpandedHeadingIDs.insert(targetID)
        }
    }

    private func restoreTemporaryDropExpansionIfNeeded(for destination: OutlineHeadingMoveDestination?) {
        guard let destination,
              let destinationIndex = headingOrderIndex(for: destination.targetID)
        else {
            return
        }

        let idsToRestore = temporaryDropExpandedHeadingIDs.filter { expandedID in
            guard let expandedIndex = headingOrderIndex(for: expandedID) else {
                return true
            }
            return destinationIndex < expandedIndex
        }
        guard !idsToRestore.isEmpty else {
            return
        }

        withAnimation(headingNavigatorExpansionAnimation) {
            temporaryDropExpandedHeadingIDs.subtract(idsToRestore)
        }
    }

    private func headingOrderIndex(for id: OutlineBlockID) -> Int? {
        orderedHeadingIDs.firstIndex(of: id)
    }

    private func headingHasNavigatorChildren(_ id: OutlineBlockID) -> Bool {
        guard let node = HeadingNavigatorNode.find(id, in: headingTree) else {
            return false
        }

        return node.children?.isEmpty == false
    }
}

/// Clips the scrolling rows, leaving the scroll view's own indicators untouched.
struct HeadingNavigatorContentClip: Shape {
    struct Viewport: Equatable {
        var frame: CGRect
        var leadingScrollPadding: CGFloat
        var trailingScrollPadding: CGFloat
    }

    var viewport: CGRect?
    var contentOrigin: CGPoint

    func path(in rect: CGRect) -> Path {
        guard let viewport else {
            return Path(rect)
        }
        return Path(CGRect(
            x: viewport.minX - contentOrigin.x,
            y: rect.minY,
            width: viewport.width,
            height: rect.height
        ))
    }

    static func viewport(in scrollView: NSScrollView) -> Viewport {
        let contentFrame = scrollView.contentView.frame
        var viewport = contentFrame
        if scrollView.hasVerticalScroller,
           let scroller = scrollView.verticalScroller,
           !scroller.isHidden {
            let overlap = viewport.intersection(scroller.frame)
            if !overlap.isNull, overlap.width > 0 {
                if overlap.midX > viewport.midX {
                    viewport.size.width = max(0, overlap.minX - viewport.minX)
                } else {
                    let rightEdge = viewport.maxX
                    viewport.origin.x = overlap.maxX
                    viewport.size.width = max(0, rightEdge - overlap.maxX)
                }
            }
        }
        // A full-size content view can keep its frame underneath legacy
        // scrollers and reserve their space through contentInsets instead.
        // Add only the space the clip view has not already reserved, otherwise
        // the row ends one scroller width early at the horizontal scroll limit.
        let insets = scrollView.contentView.contentInsets
        return Viewport(
            frame: viewport,
            leadingScrollPadding: max(0, viewport.minX - contentFrame.minX - insets.left),
            trailingScrollPadding: max(0, contentFrame.maxX - viewport.maxX - insets.right)
        )
    }
}

private struct HeadingNavigatorScrollViewResolver: NSViewRepresentable {
    var onResolve: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> ResolverView {
        let view = ResolverView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ResolverView, context: Context) {
        nsView.onResolve = onResolve
        nsView.resolveSoon()
    }

    final class ResolverView: NSView {
        var onResolve: ((NSScrollView?) -> Void)?
        private weak var observedScrollView: NSScrollView?
        private var observations: [NSObjectProtocol] = []
        private var contentInsetsObservation: NSKeyValueObservation?
        private var resolutionPending = false

        deinit {
            observations.forEach(NotificationCenter.default.removeObserver)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolveSoon()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveSoon()
        }

        func resolveSoon() {
            guard !resolutionPending else {
                return
            }
            resolutionPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }

                resolutionPending = false
                let scrollView = resolvedScrollView
                observeLayout(of: scrollView)
                onResolve?(scrollView)
            }
        }

        private func observeLayout(of scrollView: NSScrollView?) {
            guard observedScrollView !== scrollView else {
                return
            }
            observations.forEach(NotificationCenter.default.removeObserver)
            observations.removeAll()
            contentInsetsObservation = nil
            observedScrollView = scrollView
            guard let scrollView else {
                return
            }

            // Scroller tiling may finish after SwiftUI's size update, and the
            // system can change the scroller style without a SwiftUI update.
            let clipView = scrollView.contentView
            clipView.postsFrameChangedNotifications = true
            // In a full-size content view, changing scroller style can change
            // only the insets while leaving the clip view's frame unchanged.
            contentInsetsObservation = clipView.observe(\.contentInsets) { [weak self] _, _ in
                self?.resolveSoon()
            }
            observations.append(NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in self?.resolveSoon() })
            observations.append(NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.resolveSoon() })
        }

        private var resolvedScrollView: NSScrollView? {
            if let enclosingScrollView {
                return enclosingScrollView
            }

            var currentSuperview = superview
            while let view = currentSuperview {
                if let scrollView = view as? NSScrollView {
                    return scrollView
                }
                if let scrollView = view.enclosingScrollView {
                    return scrollView
                }
                currentSuperview = view.superview
            }

            return nil
        }
    }
}

private func telemetryPoint(_ point: NSPoint) -> String {
    "\(Int(point.x.rounded())),\(Int(point.y.rounded()))"
}

private final class HeadingNavigatorAutoScroller {
    weak var scrollView: NSScrollView? {
        didSet {
            if scrollView == nil {
                stop()
                headingNavigatorAutoScrollLogger.info("scrollView cleared")
            } else if oldValue !== scrollView {
                headingNavigatorAutoScrollLogger.info("scrollView resolved")
            }
        }
    }

    private var timer: Timer?
    private var lastDiagnostic: String?

    func track(pointerScreenLocation: NSPoint) {
        if timer == nil {
            headingNavigatorAutoScrollLogger.debug("timer start pointer=\(telemetryPoint(pointerScreenLocation), privacy: .public)")
        }
        startTimerIfNeeded()
        scrollIfNeeded(pointerScreenLocation: pointerScreenLocation)
    }

    func stop() {
        if timer != nil {
            headingNavigatorAutoScrollLogger.debug("timer stop")
        }
        timer?.invalidate()
        timer = nil
        lastDiagnostic = nil
    }

    func stopIfPointerOutside(_ pointerScreenLocation: NSPoint) {
        guard !contains(pointerScreenLocation: pointerScreenLocation) else {
            headingNavigatorAutoScrollLogger.debug("keepTracking pointerInside")
            return
        }

        headingNavigatorAutoScrollLogger.debug("stop pointerOutside pointer=\(telemetryPoint(pointerScreenLocation), privacy: .public)")
        stop()
    }

    private func startTimerIfNeeded() {
        guard timer == nil else {
            return
        }

        let timer = Timer(timeInterval: headingNavigatorAutoScrollInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func tick() {
        scrollIfNeeded(pointerScreenLocation: NSEvent.mouseLocation)
    }

    private func scrollIfNeeded(pointerScreenLocation: NSPoint) {
        guard let action = autoScrollAction(for: pointerScreenLocation) else {
            return
        }

        scroll(direction: action.direction, step: action.step)
    }

    private func autoScrollAction(for pointerScreenLocation: NSPoint) -> AutoScrollAction? {
        guard let scrollView else {
            logDiagnostic("noScrollView")
            return nil
        }
        guard let window = scrollView.window else {
            logDiagnostic("noWindow")
            return nil
        }

        let windowPoint = window.convertPoint(fromScreen: pointerScreenLocation)
        let localPoint = scrollView.convert(windowPoint, from: nil)
        let bounds = scrollView.bounds
        guard bounds.contains(localPoint) else {
            logDiagnostic("outside pointer=\(telemetryPoint(pointerScreenLocation)) bounds=\(telemetryRect(bounds))")
            return nil
        }

        let distanceToTop: CGFloat
        let distanceToBottom: CGFloat
        if scrollView.isFlipped {
            distanceToTop = localPoint.y - bounds.minY
            distanceToBottom = bounds.maxY - localPoint.y
        } else {
            distanceToTop = bounds.maxY - localPoint.y
            distanceToBottom = localPoint.y - bounds.minY
        }

        if distanceToTop < headingNavigatorAutoScrollEdgeThreshold {
            logDiagnostic("edgeTop distance=\(Int(distanceToTop.rounded()))")
            return AutoScrollAction(
                direction: .up,
                step: scrollStep(distanceToEdge: distanceToTop)
            )
        }
        if distanceToBottom < headingNavigatorAutoScrollEdgeThreshold {
            logDiagnostic("edgeBottom distance=\(Int(distanceToBottom.rounded()))")
            return AutoScrollAction(
                direction: .down,
                step: scrollStep(distanceToEdge: distanceToBottom)
            )
        }
        logDiagnostic("insideNoEdge top=\(Int(distanceToTop.rounded())) bottom=\(Int(distanceToBottom.rounded()))")
        return nil
    }

    private func contains(pointerScreenLocation: NSPoint) -> Bool {
        guard let scrollView,
              let window = scrollView.window
        else {
            return false
        }

        let windowPoint = window.convertPoint(fromScreen: pointerScreenLocation)
        let localPoint = scrollView.convert(windowPoint, from: nil)
        return scrollView.bounds.contains(localPoint)
    }

    private func scrollStep(distanceToEdge: CGFloat) -> CGFloat {
        let remaining = headingNavigatorAutoScrollEdgeThreshold - max(distanceToEdge, 0)
        let ratio = min(max(remaining / headingNavigatorAutoScrollEdgeThreshold, 0), 1)
        return 3 + ratio * headingNavigatorAutoScrollMaxStep
    }

    private func scroll(direction: AutoScrollDirection, step: CGFloat) {
        guard let scrollView else {
            logDiagnostic("scrollSkipped noScrollView")
            return
        }
        guard let documentView = scrollView.documentView else {
            logDiagnostic("scrollSkipped noDocumentView")
            return
        }

        let clipView = scrollView.contentView
        let visibleRect = clipView.documentVisibleRect
        let documentBounds = documentView.bounds
        guard documentBounds.height > visibleRect.height else {
            logDiagnostic("scrollSkipped noVerticalOverflow documentHeight=\(Int(documentBounds.height.rounded())) visibleHeight=\(Int(visibleRect.height.rounded()))")
            return
        }

        let signedStep: CGFloat
        switch direction {
        case .up:
            signedStep = documentView.isFlipped ? -step : step
        case .down:
            signedStep = documentView.isFlipped ? step : -step
        }

        let minY = documentBounds.minY
        let maxY = max(minY, documentBounds.maxY - visibleRect.height)
        let nextY = min(max(visibleRect.origin.y + signedStep, minY), maxY)
        guard nextY != visibleRect.origin.y else {
            logDiagnostic("scrollSkipped boundary direction=\(direction.telemetryName)")
            return
        }

        clipView.scroll(to: NSPoint(x: visibleRect.origin.x, y: nextY))
        scrollView.reflectScrolledClipView(clipView)
        logDiagnostic("scrolled direction=\(direction.telemetryName) y=\(Int(nextY.rounded()))")
    }

    private func logDiagnostic(_ diagnostic: String) {
        guard diagnostic != lastDiagnostic else {
            return
        }

        lastDiagnostic = diagnostic
        headingNavigatorAutoScrollLogger.debug("autoScroll \(diagnostic, privacy: .public)")
    }

    private struct AutoScrollAction {
        var direction: AutoScrollDirection
        var step: CGFloat
    }

    private enum AutoScrollDirection {
        case up
        case down

        var telemetryName: String {
            switch self {
            case .up:
                return "up"
            case .down:
                return "down"
            }
        }
    }
}

private func telemetryRect(_ rect: NSRect) -> String {
    "x=\(Int(rect.origin.x.rounded())),y=\(Int(rect.origin.y.rounded())),w=\(Int(rect.width.rounded())),h=\(Int(rect.height.rounded()))"
}

struct HeadingNavigatorVisibleRow: Identifiable, Hashable {
    var node: HeadingNavigatorNode
    var depth: Int
    var hasChildren: Bool
    var isExpanded: Bool

    var id: OutlineBlockID {
        node.id
    }

    static func rows(
        from nodes: [HeadingNavigatorNode],
        collapsedIDs: Set<OutlineBlockID>
    ) -> [HeadingNavigatorVisibleRow] {
        var rows: [HeadingNavigatorVisibleRow] = []
        append(
            nodes,
            depth: 0,
            collapsedIDs: collapsedIDs,
            rows: &rows
        )
        return rows
    }

    private static func append(
        _ nodes: [HeadingNavigatorNode],
        depth: Int,
        collapsedIDs: Set<OutlineBlockID>,
        rows: inout [HeadingNavigatorVisibleRow]
    ) {
        for node in nodes {
            let children = node.children ?? []
            let hasChildren = !children.isEmpty || node.hasFoldableContent
            let isExpanded = hasChildren && !collapsedIDs.contains(node.id)
            rows.append(
                HeadingNavigatorVisibleRow(
                    node: node,
                    depth: depth,
                    hasChildren: hasChildren,
                    isExpanded: isExpanded
                )
            )

            if isExpanded {
                append(
                    children,
                    depth: depth + 1,
                    collapsedIDs: collapsedIDs,
                    rows: &rows
                )
            }
        }
    }
}

struct HeadingNavigatorNode: Identifiable, Hashable {
    var id: OutlineBlockID
    var title: String
    var level: Int
    var hasFoldableContent: Bool
    var children: [HeadingNavigatorNode]?

    static func tree(from blocks: [OutlineTextBlock]) -> [HeadingNavigatorNode] {
        let model = OutlineDocumentModel(textDocument: OutlineTextDocument(blocks: blocks))
        let headings = blocks.enumerated().compactMap { index, block -> HeadingNavigatorNode? in
            guard block.kind == .heading else {
                return nil
            }

            return HeadingNavigatorNode(
                id: block.id,
                title: block.text.isEmpty ? String(localized: "Untitled Heading") : block.text,
                level: block.level,
                hasFoldableContent: model.hasChildren(at: index),
                children: nil
            )
        }

        var index = headings.startIndex
        return children(from: headings, parentLevel: -1, index: &index)
    }

    private static func children(
        from headings: [HeadingNavigatorNode],
        parentLevel: Int,
        index: inout Int
    ) -> [HeadingNavigatorNode] {
        var nodes: [HeadingNavigatorNode] = []
        while index < headings.endIndex {
            let heading = headings[index]
            if heading.level <= parentLevel {
                break
            }

            index += 1
            var node = heading
            let childNodes = children(from: headings, parentLevel: heading.level, index: &index)
            node.children = childNodes.isEmpty ? nil : childNodes
            nodes.append(node)
        }
        return nodes
    }

    static func find(
        _ id: OutlineBlockID,
        in nodes: [HeadingNavigatorNode]
    ) -> HeadingNavigatorNode? {
        for node in nodes {
            if node.id == id {
                return node
            }
            if let found = find(id, in: node.children ?? []) {
                return found
            }
        }

        return nil
    }

}

private struct HeadingNavigatorRootRow: View {
    var isSelected: Bool

    var body: some View {
        HStack {
            Label(String(localized: "All"), systemImage: "doc.text")
            Spacer(minLength: 0)
        }
            .padding(.leading, rootContentLeadingPadding)
            .padding(.trailing, headingNavigatorRowTrailingPadding)
            .frame(maxWidth: .infinity, minHeight: headingNavigatorRowHeight, alignment: .leading)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
            .background(selectionBackground)
    }

    @ViewBuilder
    private var selectionBackground: some View {
        if isSelected {
            Color.accentColor
        } else {
            Color.clear
        }
    }

    private var rootContentLeadingPadding: CGFloat {
        headingNavigatorBaseIndent
    }
}

private struct HeadingNavigatorRowExpansionModifier: ViewModifier {
    var isVisible: Bool

    func body(content: Content) -> some View {
        content
            .frame(height: isVisible ? headingNavigatorRowHeight : 0, alignment: .top)
            .opacity(isVisible ? 1 : 0)
            .clipped()
    }
}

private extension AnyTransition {
    static var headingNavigatorRowExpansion: AnyTransition {
        .modifier(
            active: HeadingNavigatorRowExpansionModifier(isVisible: false),
            identity: HeadingNavigatorRowExpansionModifier(isVisible: true)
        )
    }
}

private struct HeadingNavigatorRow: View {
    var node: HeadingNavigatorNode
    var depth: Int
    var hasChildren: Bool
    var isExpanded: Bool
    var isSelected: Bool
    var isActiveDropTarget: Bool
    var dropDestination: OutlineHeadingMoveDestination?
    @Binding var draggingHeadingIDs: [OutlineBlockID]
    @Binding var activeDropDestination: OutlineHeadingMoveDestination?
    var canMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool
    var onMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool
    var onDropDestinationChange: (OutlineHeadingMoveDestination?) -> Void
    var onDropLocationChange: () -> Void
    var onDropExited: () -> Void
    var onDropFinished: () -> Void
    var onSelect: () -> Void
    var onBeginDrag: () -> NSItemProvider
    var onToggleExpansion: () -> Void

    var body: some View {
        GeometryReader { proxy in
            rowContent
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                .onTapGesture(perform: onSelect)
                .onDrag {
                    onBeginDrag()
                } preview: {
                    dragPreview
                }
                .onDrop(
                    of: [.plainText],
                    delegate: HeadingNavigatorDropDelegate(
                        targetID: node.id,
                        targetSize: proxy.size,
                        draggingHeadingIDs: $draggingHeadingIDs,
                        activeDropDestination: $activeDropDestination,
                        canMoveHeadings: canMoveHeadings,
                        onMoveHeadings: onMoveHeadings,
                        onDropDestinationChange: onDropDestinationChange,
                        onDropLocationChange: onDropLocationChange,
                        onDropExited: onDropExited,
                        onDropFinished: onDropFinished
                    )
                )
        }
        .frame(height: headingNavigatorRowHeight)
    }

    private var rowContent: some View {
        HStack(spacing: headingNavigatorDisclosureSpacing) {
            Color.clear
                .frame(width: leadingIndent)
            disclosureControl
            Text(node.title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
            .padding(.trailing, headingNavigatorRowTrailingPadding)
            .frame(maxWidth: .infinity, minHeight: headingNavigatorRowHeight, alignment: .leading)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
            .background(selectionBackground)
            .overlay(alignment: .top) {
                if dropDestination == .before(node.id) {
                    dropLine
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if dropDestination == .after(node.id) {
                    dropLine
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if dropDestination == .asChild(of: node.id) {
                    childDropLine
                        .allowsHitTesting(false)
                }
            }
            .opacity(isActiveDropTarget ? 0.95 : 1)
    }

    private var dragPreview: some View {
        Text(node.title)
            .lineLimit(1)
            .foregroundStyle(Color.primary)
    }

    @ViewBuilder
    private var disclosureControl: some View {
        if hasChildren {
            Button(action: onToggleExpansion) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: headingNavigatorDisclosureWidth, height: headingNavigatorRowHeight)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
        } else {
            Color.clear
                .frame(width: headingNavigatorDisclosureWidth, height: headingNavigatorRowHeight)
        }
    }

    @ViewBuilder
    private var selectionBackground: some View {
        if isSelected {
            Color.accentColor
        } else {
            Color.clear
        }
    }

    private var dropLine: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(height: headingNavigatorDropLineHeight)
    }

    private var childDropLine: some View {
        HStack(spacing: 0) {
            Spacer()
                .frame(width: childDropLineLeadingPadding)
            Capsule()
                .fill(Color.accentColor)
                .frame(height: headingNavigatorDropLineHeight)
            Spacer()
                .frame(width: headingNavigatorRowTrailingPadding)
        }
    }

    private var childDropLineLeadingPadding: CGFloat {
        leadingIndent
            + headingNavigatorChildIndent
            + headingNavigatorDisclosureWidth
            + headingNavigatorDisclosureSpacing
    }

    private var leadingIndent: CGFloat {
        headingNavigatorBaseIndent + CGFloat(depth) * headingNavigatorChildIndent
    }
}

private struct HeadingNavigatorDropDelegate: DropDelegate {
    var targetID: OutlineBlockID
    var targetSize: CGSize
    @Binding var draggingHeadingIDs: [OutlineBlockID]
    @Binding var activeDropDestination: OutlineHeadingMoveDestination?
    var canMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool
    var onMoveHeadings: ([OutlineBlockID], OutlineHeadingMoveDestination) -> Bool
    var onDropDestinationChange: (OutlineHeadingMoveDestination?) -> Void
    var onDropLocationChange: () -> Void
    var onDropExited: () -> Void
    var onDropFinished: () -> Void

    func validateDrop(info: DropInfo) -> Bool {
        let destination = destination(for: info)
        return !draggingHeadingIDs.isEmpty && canMoveHeadings(draggingHeadingIDs, destination)
    }

    func dropEntered(info: DropInfo) {
        updateActiveDestination(for: info)
        onDropLocationChange()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateActiveDestination(for: info)
        onDropLocationChange()
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        activeDropDestination = nil
        onDropExited()
    }

    func performDrop(info: DropInfo) -> Bool {
        let destination = destination(for: info)
        let didMove = canMoveHeadings(draggingHeadingIDs, destination)
            && onMoveHeadings(draggingHeadingIDs, destination)
        onDropFinished()
        return didMove
    }

    private func updateActiveDestination(for info: DropInfo) {
        let destination = destination(for: info)
        let validDestination = canMoveHeadings(draggingHeadingIDs, destination) ? destination : nil
        activeDropDestination = validDestination
        onDropDestinationChange(validDestination)
    }

    private func destination(for info: DropInfo) -> OutlineHeadingMoveDestination {
        let location = info.location
        let targetHeight = max(targetSize.height, headingNavigatorRowHeight)
        if location.y < targetHeight / 2 {
            return .before(targetID)
        }

        let targetWidth = max(targetSize.width, 1)
        if location.x >= targetWidth / 2 {
            return .asChild(of: targetID)
        }
        return .after(targetID)
    }
}

private extension OutlineHeadingMoveDestination {
    var targetID: OutlineBlockID {
        switch self {
        case .before(let targetID), .after(let targetID), .asChild(of: let targetID):
            return targetID
        }
    }

    func targets(_ id: OutlineBlockID) -> Bool {
        targetID == id
    }
}

private struct HeadingNavigatorTitle: ViewModifier {
    let isVisible: Bool
    func body(content: Content) -> some View {
        if isVisible { content.navigationTitle(String(localized: "All")) }
        else { content }
    }
}
