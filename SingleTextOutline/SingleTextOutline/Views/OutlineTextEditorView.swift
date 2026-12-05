import AppKit
import OSLog
import SwiftUI

private let textViewUndoLogger = Logger(
    subsystem: "com.roboc.apple.RobocOutline",
    category: "Undo"
)

enum OutlineEditorFont {
    static let preferredFontName = "Osaka-Mono"

    static func font(ofSize size: CGFloat) -> NSFont {
        font(named: preferredFontName, size: size)
    }

    static func font(named name: String, size: CGFloat) -> NSFont {
        NSFont(name: name, size: size)
            ?? NSFont(name: preferredFontName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

struct OutlineTextEditorSelection: Equatable {
    var cursor: OutlineTextCursor?
    var segments: [OutlineTextSelectionSegment]
    var preservesTextFragments = false

    static let empty = OutlineTextEditorSelection(cursor: nil, segments: [])
}

enum OutlineTextSelectionScrollBehavior {
    case revealSelection
    case preserveViewport
    case preservePosition(of: OutlineTextEditorSelection)
}

struct OutlineTextViewportAnchor {
    var cursor: OutlineTextCursor
    var distanceFromVisibleTop: CGFloat
}

enum OutlineFoldSelectionResolver {
    static func selection(
        afterFolding selection: OutlineTextEditorSelection,
        previousVisibleRows: [OutlineVisibleRow],
        nextVisibleRows: [OutlineVisibleRow],
        targetHeadingIDs: [OutlineBlockID]
    ) -> OutlineTextEditorSelection {
        guard !nextVisibleRows.isEmpty else {
            return .empty
        }

        if selectsAllVisibleRows(selection, visibleRows: previousVisibleRows) {
            return OutlineTextEditorSelection(
                cursor: nil,
                segments: nextVisibleRows.map { .wholeRow($0.id) }
            )
        }

        let nextVisibleIDs = Set(nextVisibleRows.map(\.id))
        if let cursor = selection.cursor,
           nextVisibleIDs.contains(cursor.blockID) {
            return OutlineTextEditorSelection(cursor: cursor, segments: [])
        }

        if !selection.segments.isEmpty {
            let segmentsByID = Dictionary(
                grouping: selection.segments,
                by: \.blockID
            )
            let survivingSegments = nextVisibleRows.compactMap {
                segmentsByID[$0.id]?.first
            }
            let nextProjection = OutlineTextViewProjection(visibleRows: nextVisibleRows)
            if let range = nextProjection.utf16Range(forSelectionSegments: survivingSegments) {
                let survivingSelection = OutlineTextEditorSelection(
                    cursor: nil, segments: survivingSegments,
                    preservesTextFragments: selection.preservesTextFragments
                )
                let normalizedSegments = nextProjection.textSelectionSegments(
                    forUTF16Range: range, preserving: survivingSelection
                )
                if !normalizedSegments.isEmpty {
                    return OutlineTextEditorSelection(
                        cursor: nil,
                        segments: normalizedSegments,
                        preservesTextFragments: selection.preservesTextFragments
                    )
                }
            }
        }

        let fallbackID = targetHeadingIDs.first(where: nextVisibleIDs.contains)
            ?? nextVisibleRows[0].id
        return OutlineTextEditorSelection(
            cursor: OutlineTextCursor(blockID: fallbackID, offset: 0),
            segments: []
        )
    }

    private static func selectsAllVisibleRows(
        _ selection: OutlineTextEditorSelection,
        visibleRows: [OutlineVisibleRow]
    ) -> Bool {
        guard selection.cursor == nil,
              !visibleRows.isEmpty,
              selection.segments.count == visibleRows.count
        else {
            return false
        }

        return zip(selection.segments, visibleRows).allSatisfy { segment, row in
            if case .wholeRow(let id) = segment {
                return id == row.id
            }
            return false
        }
    }
}

struct OutlineTextRowPresentation: Equatable {
    var id: OutlineBlockID
    var kind: OutlineTextBlockKind
    var level: Int
    var visualIndentLevel: Int
    var hasChildren: Bool
    var isCollapsed: Bool

    init(row: OutlineVisibleRow) {
        id = row.id
        kind = row.block.kind
        level = row.block.level
        visualIndentLevel = row.visualIndentLevel
        hasChildren = row.hasChildren
        isCollapsed = row.isCollapsed
    }
}

struct OutlineTextEditorView: NSViewRepresentable {
    var text: String
    var visibleRows: [OutlineVisibleRow]
    var projection: OutlineTextViewProjection
    var editorFont: NSFont
    var selection: OutlineTextEditorSelection
    var selectionRestoreRevision: Int
    var selectionScrollBehavior: OutlineTextSelectionScrollBehavior = .revealSelection
    var focusRequestRevision = 0
    var onFocusSearch: (() -> Void)? = nil
    var onRevealSelection: ((OutlineTextEditorSelection) -> OutlineEditorProjectionContext)? = nil
    var onTextChange: (
        ProjectionTextMutationInput,
        NSRange,
        OutlineTextEditorSelection?
    ) -> Void
    var onSelectionChange: (OutlineTextEditorSelection) -> Void
    var onCommand: (OutlineEditorStructuralCommand, OutlineTextEditorSelection) -> Bool
    var onToggleHeading: (NSRange) -> Bool
    var onToggleFold: (OutlineTextEditorSelection) -> Bool
    var onClipboardCommand: (OutlineTextClipboardCommand, NSRange, NSPasteboard) -> Bool
    var onUndo: () -> Bool
    var onRedo: () -> Bool
    weak var presentationEntry: OutlineEditorViewCache.Entry?

    func makeCoordinator() -> Coordinator {
        if let cached = presentationEntry?.coordinator { return cached }
        let coordinator = Coordinator(
            onTextChange: onTextChange,
            onSelectionChange: onSelectionChange,
            onCommand: onCommand,
            onToggleHeading: onToggleHeading,
            onToggleFold: onToggleFold,
            onClipboardCommand: onClipboardCommand,
            onUndo: onUndo,
            onRedo: onRedo
        )
        presentationEntry?.coordinator = coordinator
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        if let cached = presentationEntry?.scrollView { return cached }
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false

        let textView = OutlineCommandTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.commandDelegate = context.coordinator
        textView.onFocusSearch = onFocusSearch
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.editorBaseFont = editorFont
        textView.font = editorFont
        textView.textContainerInset = NSSize(width: 24, height: 24)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        presentationEntry?.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? OutlineCommandTextView else {
            return
        }

        updateTextView(textView, coordinator: context.coordinator)
    }

    private func updateTextView(_ textView: OutlineCommandTextView, coordinator: Coordinator) {
        textView.onFocusSearch = onFocusSearch
        textView.onRevealConcealedSelection = { [weak textView, weak coordinator] in
            guard let textView, let coordinator,
                  let onRevealSelection else { return }
            let selection = textView.currentSelection()
            let context = onRevealSelection(selection)
            var revealed = self
            revealed.text = context.projection.string
            revealed.visibleRows = context.visibleRows
            revealed.projection = context.projection
            revealed.selection = selection
            revealed.selectionRestoreRevision += 1
            revealed.selectionScrollBehavior = .revealSelection
            // Input must use the revealed projection immediately, before SwiftUI's next update.
            revealed.updateTextView(textView, coordinator: coordinator)
        }
        coordinator.onTextChange = onTextChange
        coordinator.onSelectionChange = onSelectionChange
        coordinator.onCommand = onCommand
        coordinator.onToggleHeading = onToggleHeading
        coordinator.onToggleFold = onToggleFold
        coordinator.onClipboardCommand = onClipboardCommand
        coordinator.onUndo = onUndo
        coordinator.onRedo = onRedo
        coordinator.isApplyingProgrammaticUpdate = true
        defer { coordinator.isApplyingProgrammaticUpdate = false }
        let canApplyProjection = !textView.isHandlingInputMethodText && !textView.hasMarkedText()
        let preservesViewport: Bool
        if case .preserveViewport = selectionScrollBehavior { preservesViewport = true }
        else { preservesViewport = false }
        let viewportOrigin = preservesViewport ? textView.enclosingScrollView?.contentView.bounds.origin : nil
        let viewportAnchor: OutlineTextViewportAnchor?
        if canApplyProjection,
           coordinator.appliedSelectionRestoreRevision != selectionRestoreRevision,
           case .preservePosition(let previousSelection) = selectionScrollBehavior {
            // Capture against the old projection, before replacing text or rows.
            viewportAnchor = textView.captureViewportAnchor(
                for: previousSelection,
                survivingIn: projection
            )
        } else {
            viewportAnchor = nil
        }
        let didChangeFont = coordinator.appliedEditorFont != editorFont
        textView.visibleRows = visibleRows
        textView.projection = projection
        textView.editorBaseFont = editorFont
        textView.typingAttributesProvider = typingAttributes(atUTF16Location:)
        var shouldScrollSelectionToVisible = false
        let didSynchronizeNativeEdit = canApplyProjection &&
            coordinator.expectsProjectionSync &&
            textView.textStorage?.length == projection.utf16Count
        let didReplaceText = canApplyProjection &&
            !didSynchronizeNativeEdit &&
            textView.string != text
        let rowPresentation: [OutlineTextRowPresentation]
        let didChangePresentation: Bool
        if didSynchronizeNativeEdit &&
            coordinator.expectsLocalizedProjectionSync {
            rowPresentation = coordinator.appliedRowPresentation
            didChangePresentation = false
        } else {
            rowPresentation = visibleRows.map(OutlineTextRowPresentation.init)
            didChangePresentation =
                coordinator.appliedRowPresentation != rowPresentation
        }
        if didReplaceText {
            textView.string = text
        }
        if didSynchronizeNativeEdit &&
            coordinator.expectsAttributeRefreshAfterProjectionSync {
            coordinator.requiresAttributeRefresh = true
        }
        if didSynchronizeNativeEdit || didReplaceText {
            textView.pendingDisplayTextEdit = nil
            coordinator.expectsProjectionSync = false
            coordinator.expectsLocalizedProjectionSync = false
            coordinator.expectsAttributeRefreshAfterProjectionSync = false
        }
        if didReplaceText || didChangePresentation {
            textView.needsDisplay = true
        }
        if canApplyProjection {
            if didReplaceText ||
                didChangePresentation ||
                didChangeFont ||
                coordinator.requiresAttributeRefresh {
                applyAttributes(to: textView)
                coordinator.requiresAttributeRefresh = false
            }
            let shouldRestoreSelection = didReplaceText ||
                coordinator.requiresSelectionRestore ||
                coordinator.appliedSelectionRestoreRevision != selectionRestoreRevision
            if shouldRestoreSelection {
                shouldScrollSelectionToVisible = applySelection(selection, to: textView)
                textView.updateTypingAttributesForSelection()
                coordinator.requiresSelectionRestore = false
                coordinator.appliedSelectionRestoreRevision = selectionRestoreRevision
            } else if didSynchronizeNativeEdit {
                textView.updateTypingAttributesForSelection()
            }
        } else {
            if didChangePresentation || didChangeFont {
                coordinator.requiresAttributeRefresh = true
            }
            textView.updateTypingAttributesForSelection()
            textView.refreshMarkedTextAttributes()
        }
        coordinator.appliedRowPresentation = rowPresentation
        coordinator.appliedEditorFont = editorFont
        if coordinator.appliedFocusRequestRevision != focusRequestRevision,
           textView.acceptsFirstResponder,
           let window = textView.window,
           window.makeFirstResponder(textView), window.firstResponder === textView {
            coordinator.appliedFocusRequestRevision = focusRequestRevision
        }
        if let viewportOrigin, let scrollView = textView.enclosingScrollView {
            var bounds = scrollView.contentView.bounds
            bounds.origin = viewportOrigin
            scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(bounds).origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else if shouldScrollSelectionToVisible {
            if let viewportAnchor,
               textView.restoreViewportAnchor(viewportAnchor) {
                return
            }
            textView.scrollSelectionToVisible()
        }
    }

    private func applySelection(_ selection: OutlineTextEditorSelection, to textView: OutlineCommandTextView) -> Bool {
        textView.concealedSelection = nil
        let hasHiddenSegments = selection.segments.contains {
            projection.utf16Location(for: $0.blockID, offset: 0) == nil
        }
        if !hasHiddenSegments, let range = projection.utf16Range(forSelectionSegments: selection.segments) {
            textView.setSelectedRange(range)
            textView.preservedTextSelection = selection.preservesTextFragments ? selection : nil
            return true
        }

        guard let cursor = selection.cursor,
              let location = projection.utf16Location(for: cursor.blockID, offset: cursor.offset)
        else {
            if selection != .empty {
                // The logical selection remains in the document while its rows are folded away.
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.concealedSelection = selection
            }
            return false
        }
        textView.setSelectedRange(NSRange(location: location, length: 0))
        return true
    }

    private func applyAttributes(to textView: NSTextView) {
        guard let textStorage = textView.textStorage else {
            return
        }

        let fullRange = NSRange(location: 0, length: textStorage.length)
        textStorage.beginEditing()
        textStorage.setAttributes(textAttributes(), range: fullRange)

        for (row, lineIndex) in zip(visibleRows, projection.lineIndices) {
            let lineRange = NSRange(
                location: lineIndex.lineUTF16Range.lowerBound,
                length: max(0, lineIndex.lineUTF16Range.upperBound - lineIndex.lineUTF16Range.lowerBound)
            )
            if lineRange.length > 0, NSMaxRange(lineRange) <= textStorage.length {
                textStorage.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle(indentLevel: row.visualIndentLevel),
                    range: lineRange
                )
            }

            let textRange = NSRange(
                location: lineIndex.textUTF16Range.lowerBound,
                length: max(0, lineIndex.textUTF16Range.upperBound - lineIndex.textUTF16Range.lowerBound)
            )
            guard textRange.length > 0, NSMaxRange(textRange) <= textStorage.length else {
                continue
            }

            textStorage.addAttributes([
                .font: font(for: row),
                .foregroundColor: foregroundColor(for: row)
            ], range: textRange)
        }
        textStorage.endEditing()
        if let textView = textView as? OutlineCommandTextView {
            textView.updateTypingAttributesForSelection()
        }
    }

    private func typingAttributes(atUTF16Location location: Int) -> [NSAttributedString.Key: Any] {
        guard let lineIndex = projection.lineIndex(containingUTF16Location: location),
              visibleRows.indices.contains(lineIndex.rowIndex)
        else {
            return textAttributes()
        }

        let row = visibleRows[lineIndex.rowIndex]
        return textAttributes(
            font: font(for: row),
            foregroundColor: foregroundColor(for: row),
            paragraphStyle: paragraphStyle(indentLevel: row.visualIndentLevel)
        )
    }

    private func textAttributes(
        font: NSFont? = nil,
        foregroundColor: NSColor = NSColor.labelColor,
        paragraphStyle: NSParagraphStyle? = nil
    ) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? editorFont,
            .foregroundColor: foregroundColor
        ]
        if let paragraphStyle {
            attributes[.paragraphStyle] = paragraphStyle
        }
        return attributes
    }

    private func font(for row: OutlineVisibleRow) -> NSFont {
        switch row.block.kind {
        case .heading:
            let size = max(editorFont.pointSize + 1, editorFont.pointSize + CGFloat(3 - min(row.block.level, 3)))
            return OutlineEditorFont.font(named: editorFont.fontName, size: size)
        case .body:
            return editorFont
        }
    }

    private func foregroundColor(for row: OutlineVisibleRow) -> NSColor {
        row.block.kind == .heading ? NSColor.labelColor : NSColor.secondaryLabelColor
    }

    private func paragraphStyle(indentLevel: Int) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let indent = OutlineDisclosureGlyphLayout.textIndent(forVisualIndentLevel: indentLevel)
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.lineSpacing = 3
        style.paragraphSpacing = 2
        return style
    }

    final class Coordinator: NSObject, NSTextViewDelegate, OutlineCommandTextViewDelegate {
        var onTextChange: (
            ProjectionTextMutationInput,
            NSRange,
            OutlineTextEditorSelection?
        ) -> Void
        var onSelectionChange: (OutlineTextEditorSelection) -> Void
        var onCommand: (OutlineEditorStructuralCommand, OutlineTextEditorSelection) -> Bool
        var onToggleHeading: (NSRange) -> Bool
        var onToggleFold: (OutlineTextEditorSelection) -> Bool
        var onClipboardCommand: (OutlineTextClipboardCommand, NSRange, NSPasteboard) -> Bool
        var onUndo: () -> Bool
        var onRedo: () -> Bool
        var isApplyingProgrammaticUpdate = false
        var requiresSelectionRestore = false
        var requiresAttributeRefresh = true
        var expectsProjectionSync = false
        var expectsLocalizedProjectionSync = false
        var expectsAttributeRefreshAfterProjectionSync = false
        var appliedSelectionRestoreRevision = -1
        var appliedFocusRequestRevision = 0
        fileprivate var appliedRowPresentation: [OutlineTextRowPresentation] = []
        var appliedEditorFont: NSFont?
        private var pendingTextMutationSelection: OutlineTextEditorSelection?
        private var pendingTextEdit: ProjectionTextEdit?

        init(
            onTextChange: @escaping (
                ProjectionTextMutationInput,
                NSRange,
                OutlineTextEditorSelection?
            ) -> Void,
            onSelectionChange: @escaping (OutlineTextEditorSelection) -> Void,
            onCommand: @escaping (OutlineEditorStructuralCommand, OutlineTextEditorSelection) -> Bool,
            onToggleHeading: @escaping (NSRange) -> Bool,
            onToggleFold: @escaping (OutlineTextEditorSelection) -> Bool,
            onClipboardCommand: @escaping (OutlineTextClipboardCommand, NSRange, NSPasteboard) -> Bool,
            onUndo: @escaping () -> Bool,
            onRedo: @escaping () -> Bool
        ) {
            self.onTextChange = onTextChange
            self.onSelectionChange = onSelectionChange
            self.onCommand = onCommand
            self.onToggleHeading = onToggleHeading
            self.onToggleFold = onToggleFold
            self.onClipboardCommand = onClipboardCommand
            self.onUndo = onUndo
            self.onRedo = onRedo
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isApplyingProgrammaticUpdate,
                  let textView = textView as? OutlineCommandTextView,
                  !textView.isHandlingInputMethodText
            else {
                return true
            }

            pendingTextMutationSelection = textView.currentSelection()
            let edit = ProjectionTextEdit(
                affectedRange: affectedCharRange,
                replacementText: replacementString ?? ""
            )
            pendingTextEdit = edit
            textView.pendingDisplayTextEdit = edit
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate,
                  let textView = notification.object as? OutlineCommandTextView,
                  !textView.isHandlingInputMethodText,
                  !textView.hasMarkedText()
            else {
                return
            }

            let input: ProjectionTextMutationInput
            if let pendingTextEdit,
               ProjectionTextMutation.canApplyIncrementally(
                pendingTextEdit,
                projection: textView.projection
               ) {
                input = .incremental(pendingTextEdit)
            } else {
                input = .fullText(textView.string)
            }
            expectsProjectionSync = true
            if case .incremental = input {
                expectsLocalizedProjectionSync = true
                expectsAttributeRefreshAfterProjectionSync = false
            } else {
                expectsLocalizedProjectionSync = false
                expectsAttributeRefreshAfterProjectionSync = true
            }
            onTextChange(input, textView.selectedRange(), pendingTextMutationSelection)
            pendingTextMutationSelection = nil
            pendingTextEdit = nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingProgrammaticUpdate,
                  let textView = notification.object as? OutlineCommandTextView
            else {
                return
            }
            // AppKit moves the caret before the document projection catches up
            // with a native edit. The mutation callback owns that selection.
            guard textView.pendingDisplayTextEdit == nil else {
                return
            }

            textView.updateTypingAttributesForSelection()
            onSelectionChange(textView.currentSelection())
        }

        func textView(
            _ textView: OutlineCommandTextView,
            perform command: OutlineEditorStructuralCommand,
            selection: OutlineTextEditorSelection
        ) -> Bool {
            guard onCommand(command, selection) else {
                return false
            }

            requiresSelectionRestore = true
            return true
        }

        func textView(
            _ textView: OutlineCommandTextView,
            toggleHeadingIn selectedRange: NSRange
        ) -> Bool {
            guard onToggleHeading(selectedRange) else {
                return false
            }

            requiresSelectionRestore = true
            return true
        }

        func textView(
            _ textView: OutlineCommandTextView,
            toggleFoldIn selection: OutlineTextEditorSelection
        ) -> Bool {
            guard onToggleFold(selection) else {
                return false
            }

            requiresSelectionRestore = true
            return true
        }

        func textView(
            _ textView: OutlineCommandTextView,
            performClipboard command: OutlineTextClipboardCommand,
            selectedRange: NSRange,
            pasteboard: NSPasteboard
        ) -> Bool {
            onSelectionChange(textView.currentSelection())
            guard onClipboardCommand(command, selectedRange, pasteboard) else {
                return false
            }

            if command.mutatesDocument {
                requiresSelectionRestore = true
            }
            return true
        }

        func textViewDidCommitInputMethodText(_ textView: OutlineCommandTextView) {
            guard !isApplyingProgrammaticUpdate else {
                return
            }

            expectsProjectionSync = true
            expectsLocalizedProjectionSync = true
            expectsAttributeRefreshAfterProjectionSync = false
            onTextChange(
                .fullText(textView.string),
                textView.selectedRange(),
                pendingTextMutationSelection
            )
            pendingTextMutationSelection = nil
            pendingTextEdit = nil
        }

        func textViewPerformUndo(_ textView: OutlineCommandTextView) -> Bool {
            onUndo()
        }

        func textViewPerformRedo(_ textView: OutlineCommandTextView) -> Bool {
            onRedo()
        }
    }
}

protocol OutlineCommandTextViewDelegate: AnyObject {
    func textView(
        _ textView: OutlineCommandTextView,
        perform command: OutlineEditorStructuralCommand,
        selection: OutlineTextEditorSelection
    ) -> Bool

    func textView(
        _ textView: OutlineCommandTextView,
        toggleHeadingIn selectedRange: NSRange
    ) -> Bool

    func textView(
        _ textView: OutlineCommandTextView,
        toggleFoldIn selection: OutlineTextEditorSelection
    ) -> Bool

    func textView(
        _ textView: OutlineCommandTextView,
        performClipboard command: OutlineTextClipboardCommand,
        selectedRange: NSRange,
        pasteboard: NSPasteboard
    ) -> Bool

    func textViewDidCommitInputMethodText(_ textView: OutlineCommandTextView)

    func textViewPerformUndo(_ textView: OutlineCommandTextView) -> Bool

    func textViewPerformRedo(_ textView: OutlineCommandTextView) -> Bool
}

final class OutlineCommandTextView: NSTextView {
    weak var commandDelegate: OutlineCommandTextViewDelegate?
    var onFocusSearch: (() -> Void)?
    private(set) var isHandlingInputMethodText = false
    var editorBaseFont = OutlineEditorFont.font(ofSize: NSFont.systemFontSize)
    var typingAttributesProvider: (Int) -> [NSAttributedString.Key: Any] = { _ in
        [
            .font: OutlineEditorFont.font(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor
        ]
    }
    var visibleRows: [OutlineVisibleRow] = []
    var projection = OutlineTextViewProjection(visibleRows: [])
    var pendingDisplayTextEdit: ProjectionTextEdit?
    var preservedTextSelection: OutlineTextEditorSelection?
    var concealedSelection: OutlineTextEditorSelection? {
        didSet { needsDisplay = true }
    }
    var onRevealConcealedSelection: (() -> Void)?

    override var shouldDrawInsertionPoint: Bool {
        concealedSelection == nil && super.shouldDrawInsertionPoint
    }

    private func revealConcealedSelection() {
        guard concealedSelection != nil else { return }
        onRevealConcealedSelection?()
    }
    private var visibleRowSelectionState: VisibleRowSelectionState?
    private var isApplyingVisibleRowSelection = false
    private var lastViewportAnchorCursor: OutlineTextCursor?
    private var viewportRestorationGeneration = 0

    private var displayedUTF16Count: Int {
        textStorage?.length ?? (string as NSString).length
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Choose the body for the window's first presentation only. Later
        // activation must preserve the responder chosen by the user.
        window?.initialFirstResponder = self
    }

    override func setSelectedRange(_ charRange: NSRange) {
        concealedSelection = nil
        if charRange != selectedRange() { preservedTextSelection = nil }
        viewportRestorationGeneration += 1
        lastViewportAnchorCursor = nil
        if !isApplyingVisibleRowSelection {
            visibleRowSelectionState = nil
        }
        super.setSelectedRange(charRange)
    }

    func currentCursor() -> OutlineTextCursor? {
        if let concealedSelection { return concealedSelection.cursor }
        let range = selectedRange()
        guard range.length == 0,
              let location = projection.resolvedLocation(atUTF16Location: range.location)
        else {
            return nil
        }

        return OutlineTextCursor(blockID: location.blockID, offset: location.offset)
    }

    func currentSelection() -> OutlineTextEditorSelection {
        if let concealedSelection { return concealedSelection }
        let range = selectedRange()
        guard range.length > 0 else {
            return OutlineTextEditorSelection(cursor: currentCursor(), segments: [])
        }

        let segments = projection.textSelectionSegments(forUTF16Range: range, preserving: preservedTextSelection)
        return OutlineTextEditorSelection(
            cursor: nil, segments: segments,
            preservesTextFragments: preservedTextSelection.map {
                projection.utf16Range(forSelectionSegments: $0.segments) == range
            } ?? false
        )
    }

    func updateTypingAttributesForSelection() {
        typingAttributes = currentTypingAttributes()
    }

    func refreshMarkedTextAttributes() {
        guard hasMarkedText(),
              let textStorage,
              textStorage.length > 0
        else {
            return
        }

        let markedRange = markedRange()
        guard markedRange.location != NSNotFound else {
            return
        }
        let clampedMarkedRange = NSIntersectionRange(
            markedRange,
            NSRange(location: 0, length: textStorage.length)
        )
        guard clampedMarkedRange.length > 0 else {
            return
        }

        let location = markedRange.location
        let clampedLocation = max(0, min(location, textStorage.length - 1))
        let attributes = typingAttributesProvider(clampedLocation)
        textStorage.addAttributes(attributes, range: clampedMarkedRange)

        let paragraphRange = (string as NSString).paragraphRange(for: NSRange(location: clampedLocation, length: 0))
        let clampedRange = NSRange(
            location: max(0, min(paragraphRange.location, textStorage.length)),
            length: max(0, min(paragraphRange.length, textStorage.length - min(paragraphRange.location, textStorage.length)))
        )
        guard clampedRange.length > 0 else {
            return
        }

        guard let paragraphStyle = attributes[.paragraphStyle] else {
            return
        }
        textStorage.addAttribute(.paragraphStyle, value: paragraphStyle, range: clampedRange)
    }

    func scrollSelectionToVisible() {
        let range = selectedRange()
        guard range.location != NSNotFound else {
            return
        }

        scrollRangeToVisible(range)
        guard let caretLineRect = caretLineRectForSelection()
        else {
            return
        }

        let font = editorBaseFont
        scrollToVisible(caretLineRect.insetBy(dx: 0, dy: -max(4, font.defaultLineHeight / 2)))
    }

    func caretLineRectForSelection() -> NSRect? {
        let range = selectedRange()
        guard range.location != NSNotFound, range.length == 0 else {
            return nil
        }

        return caretLineRect(atUTF16Location: range.location)
    }

    func captureViewportAnchor(
        for selection: OutlineTextEditorSelection,
        survivingIn nextProjection: OutlineTextViewProjection
    ) -> OutlineTextViewportAnchor? {
        guard let visibleRect = unobscuredVisibleRect else { return nil }

        func anchor(at location: Int) -> OutlineTextViewportAnchor? {
            guard let cursor = projection.resolvedLocation(atUTF16Location: location),
                  let rect = caretLineRect(atUTF16Location: location),
                  rect.maxY > visibleRect.minY, rect.minY < visibleRect.maxY else { return nil }
            return OutlineTextViewportAnchor(
                cursor: OutlineTextCursor(blockID: cursor.blockID, offset: cursor.offset),
                distanceFromVisibleTop: rect.minY - visibleRect.minY
            )
        }

        if let cursor = selection.cursor,
           let location = projection.utf16Location(for: cursor.blockID, offset: cursor.offset) {
            return anchor(at: location)
        }
        guard let selectedRange = projection.utf16Range(forSelectionSegments: selection.segments) else {
            return nil
        }
        if let previousCursor = lastViewportAnchorCursor,
           let location = projection.utf16Location(for: previousCursor.blockID, offset: previousCursor.offset),
           NSLocationInRange(location, selectedRange),
           nextProjection.utf16Location(for: previousCursor.blockID, offset: previousCursor.offset) != nil,
           let previousAnchor = anchor(at: location) {
            return previousAnchor
        }

        // For a selection extending beyond the viewport, anchor visible selected
        // text that survives the edit instead of scrolling to its distant start.
        var fallback: OutlineTextViewportAnchor?
        if let textLayoutManager,
           let contentManager = textLayoutManager.textContentManager,
           let viewport = viewportUTF16Range() {
            let range = NSIntersectionRange(selectedRange, NSRange(
                location: viewport.lowerBound, length: viewport.count
            ))
            let start = contentManager.documentRange.location
            if range.length > 0,
               let lower = contentManager.location(start, offsetBy: range.location),
               let upper = contentManager.location(lower, offsetBy: range.length),
               let textRange = NSTextRange(location: lower, end: upper) {
                var survivingAnchor: OutlineTextViewportAnchor?
                textLayoutManager.enumerateTextSegments(in: textRange, type: .selection, options: []) {
                    segmentRange, _, _, _ in
                    guard let segmentRange,
                          let candidate = anchor(at: contentManager.offset(
                            from: start, to: segmentRange.location
                          )) else { return true }
                    if fallback == nil { fallback = candidate }
                    if nextProjection.utf16Location(
                        for: candidate.cursor.blockID, offset: candidate.cursor.offset
                    ) != nil {
                        survivingAnchor = candidate
                        return false
                    }
                    return true
                }
                if let survivingAnchor { return survivingAnchor }
            }
        }
        return fallback ?? anchor(at: selectedRange.location)
            ?? anchor(at: max(selectedRange.location, NSMaxRange(selectedRange) - 1))
    }

    @discardableResult
    func restoreViewportAnchor(_ anchor: OutlineTextViewportAnchor) -> Bool {
        guard let scrollView = enclosingScrollView else { return false }
        let location = projection.utf16Location(for: anchor.cursor.blockID, offset: anchor.cursor.offset)
            ?? selectedRange().location
        guard location != NSNotFound, location <= displayedUTF16Count else { return false }

        prepareLayoutForViewportAnchor(atUTF16Location: location)

        // Make TextKit lay out the destination even if the old viewport lies
        // beyond the shortened document. Do not reveal the whole selection.
        scrollRangeToVisible(NSRange(location: location, length: 0))
        layoutSubtreeIfNeeded()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard adjustViewport(to: anchor, atUTF16Location: location) else { return false }
        lastViewportAnchorCursor = projection.resolvedLocation(atUTF16Location: location).map {
            OutlineTextCursor(blockID: $0.blockID, offset: $0.offset)
        }

        // TextKit 2 may refine estimated fragment positions in the next layout
        // pass. Correct once more, unless a later selection or scroll took over.
        let generation = viewportRestorationGeneration
        let restoredRange = selectedRange()
        let clipView = scrollView.contentView
        let restoredOrigin = clipView.bounds.origin
        DispatchQueue.main.async { [weak self, weak clipView] in
            guard let self, let clipView,
                  self.viewportRestorationGeneration == generation,
                  self.selectedRange() == restoredRange,
                  abs(clipView.bounds.minX - restoredOrigin.x) < 0.5,
                  abs(clipView.bounds.minY - restoredOrigin.y) < 0.5 else { return }
            self.textLayoutManager?.textViewportLayoutController.layoutViewport()
            _ = self.adjustViewport(to: anchor, atUTF16Location: location)
        }
        return true
    }

    private func prepareLayoutForViewportAnchor(atUTF16Location location: Int) {
        // Range selections can make TextKit revise the heights preceding the
        // anchor after the viewport has been restored. Resolve those heights
        // before measuring the anchor, but leave the suffix lazily laid out.
        // A single caret keeps the existing viewport-only layout path.
        guard selectedRange().length > 0,
              let textLayoutManager,
              let contentManager = textLayoutManager.textContentManager else { return }
        let paragraph = (string as NSString).paragraphRange(for: NSRange(location: location, length: 0))
        let start = contentManager.documentRange.location
        guard let end = contentManager.location(start, offsetBy: NSMaxRange(paragraph)),
              let range = NSTextRange(location: start, end: end) else { return }
        textLayoutManager.ensureLayout(for: range)
    }

    private func adjustViewport(
        to anchor: OutlineTextViewportAnchor,
        atUTF16Location location: Int
    ) -> Bool {
        guard let scrollView = enclosingScrollView,
              let caretRect = caretLineRect(atUTF16Location: location),
              let visibleRect = unobscuredVisibleRect else { return false }
        let clipView = scrollView.contentView
        var bounds = clipView.bounds
        bounds.origin.y += caretRect.minY - visibleRect.minY - anchor.distanceFromVisibleTop
        clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clipView)
        // The native insertion indicator can retain its old frame when TextKit
        // refines fragment positions after selection restoration. Refresh its
        // geometry after both the immediate and deferred viewport corrections.
        updateInsertionPointStateAndRestartTimer(true)
        return true
    }

    private var unobscuredVisibleRect: NSRect? {
        guard let clipView = enclosingScrollView?.contentView else { return nil }
        let insets = clipView.contentInsets
        var rect = clipView.bounds
        rect.origin.x += insets.left
        rect.origin.y += insets.top
        rect.size.width = max(0, rect.width - insets.left - insets.right)
        rect.size.height = max(0, rect.height - insets.top - insets.bottom)
        return convert(rect, from: clipView)
    }

    func currentDisplayLineIndices() -> [OutlineTextViewLineIndex] {
        lineIndices(forDisplayedText: string)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawDisclosureGlyphs(in: dirtyRect)
    }

    override func mouseDown(with event: NSEvent) {
        preservedTextSelection = nil
        visibleRowSelectionState = nil
        guard !hasMarkedText() else {
            super.mouseDown(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        if let cursor = disclosureCursor(at: point),
           commandDelegate?.textView(
               self,
               toggleFoldIn: OutlineTextEditorSelection(cursor: cursor, segments: [])
           ) == true {
            return
        }

        concealedSelection = nil
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else {
            return nil
        }

        removeUnavailableContextMenuItems(from: menu)
        return menu
    }

    func removeUnavailableContextMenuItems(from menu: NSMenu) {
        for item in menu.items where item.hasFontEditingCommand {
            menu.removeItem(item)
        }
        menu.removeRedundantSeparators()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleSearchShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleSearchShortcut(_ event: NSEvent) -> Bool {
        // Key equivalents visit the entire view hierarchy, including an unfocused editor.
        guard event.isCommandF, window?.firstResponder === self,
              !hasMarkedText(), let onFocusSearch else { return false }
        onFocusSearch()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if handleSearchShortcut(event) { return }
        if !(event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "z") {
            revealConcealedSelection()
        }
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }

        if event.isCommandReturn {
            _ = performToggleHeading()
            return
        }

        if event.isControlReturn {
            _ = performToggleFoldForCurrentSelection()
            return
        }

        if event.isCommandRightBracket, performStructuralCommand(.indent) {
            return
        }

        if event.isCommandLeftBracket, performStructuralCommand(.outdent) {
            return
        }

        super.keyDown(with: event)
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        guard !hasMarkedText(),
              extendVisibleRowSelection(.down)
        else {
            visibleRowSelectionState = nil
            super.moveDownAndModifySelection(sender)
            return
        }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        guard !hasMarkedText(),
              extendVisibleRowSelection(.up)
        else {
            visibleRowSelectionState = nil
            super.moveUpAndModifySelection(sender)
            return
        }
    }

    override func insertNewline(_ sender: Any?) {
        revealConcealedSelection()
        guard !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }

        if performStructuralCommand(.splitBlock) {
            return
        }

        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        revealConcealedSelection()
        guard !hasMarkedText() else {
            super.insertTab(sender)
            return
        }

        if performStructuralCommand(.indent) {
            return
        }
    }

    override func insertBacktab(_ sender: Any?) {
        revealConcealedSelection()
        guard !hasMarkedText() else {
            super.insertBacktab(sender)
            return
        }

        if performStructuralCommand(.outdent) {
            return
        }
    }

    @objc override func copy(_ sender: Any?) {
        if performClipboardCommand(.copy) {
            return
        }

        super.copy(sender)
    }

    override func selectAll(_ sender: Any?) {
        concealedSelection = nil
        preservedTextSelection = nil
        super.selectAll(sender)
    }

    @objc override func cut(_ sender: Any?) {
        if performClipboardCommand(.cut) {
            return
        }

        super.cut(sender)
    }

    @objc override func delete(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.delete(sender)
            return
        }

        if performClipboardCommand(.delete) {
            return
        }

        super.delete(sender)
    }

    @objc override func paste(_ sender: Any?) {
        if performClipboardCommand(.paste, requiresSelection: false) {
            return
        }

        super.paste(sender)
    }

    @objc func undo(_ sender: Any?) {
        let handled = performApplicationUndo()
        textViewUndoLogger.info("textView.undo action handled=\(handled, privacy: .public)")
        if handled {
            return
        }

        _ = nextResponder?.tryToPerform(#selector(undo(_:)), with: sender)
    }

    @objc func redo(_ sender: Any?) {
        let handled = performApplicationRedo()
        textViewUndoLogger.info("textView.redo action handled=\(handled, privacy: .public)")
        if handled {
            return
        }

        _ = nextResponder?.tryToPerform(#selector(redo(_:)), with: sender)
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(undo(_:)) {
            let handled = performApplicationUndo()
            textViewUndoLogger.info("textView.doCommand undo handled=\(handled, privacy: .public)")
            if handled {
                return
            }
        }

        if selector == #selector(redo(_:)) {
            let handled = performApplicationRedo()
            textViewUndoLogger.info("textView.doCommand redo handled=\(handled, privacy: .public)")
            if handled {
                return
            }
        }

        revealConcealedSelection()
        super.doCommand(by: selector)
    }

    override func deleteBackward(_ sender: Any?) {
        revealConcealedSelection()
        guard !hasMarkedText() else {
            super.deleteBackward(sender)
            return
        }

        if selectedRange().length > 0,
           performClipboardCommand(.delete) {
            return
        }

        if let cursor = currentCursor(),
           cursor.offset == 0,
           performStructuralCommand(.mergeBackward, cursor: cursor) {
            return
        }

        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        revealConcealedSelection()
        guard !hasMarkedText() else {
            super.deleteForward(sender)
            return
        }

        if selectedRange().length > 0,
           performClipboardCommand(.delete) {
            return
        }

        if let cursor = currentCursor(),
           let lineIndex = projection.lineIndex(for: cursor.blockID),
           cursor.offset == lineIndex.textCharacterCount,
           performStructuralCommand(.mergeForward, cursor: cursor) {
            return
        }

        super.deleteForward(sender)
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        let wasConcealed = concealedSelection != nil
        revealConcealedSelection()
        let replacementRange = wasConcealed ? self.selectedRange() : replacementRange
        performInputMethodTextChange {
            let attributes = typingAttributes(forReplacementRange: replacementRange)
            typingAttributes = attributes
            super.setMarkedText(
                textWithTypingAttributes(string, attributes: attributes),
                selectedRange: selectedRange,
                replacementRange: replacementRange
            )
        }
    }

    override func unmarkText() {
        performInputMethodTextChange(commitsAfterChange: true) {
            super.unmarkText()
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let wasConcealed = concealedSelection != nil
        revealConcealedSelection()
        let replacementRange = wasConcealed ? selectedRange() : replacementRange
        guard hasMarkedText() else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }

        performInputMethodTextChange(commitsAfterChange: true) {
            let attributes = typingAttributes(forReplacementRange: replacementRange)
            typingAttributes = attributes
            super.insertText(
                textWithTypingAttributes(insertString, attributes: attributes),
                replacementRange: replacementRange
            )
        }
    }

    private func performInputMethodTextChange(
        commitsAfterChange: Bool = false,
        _ body: () -> Void
    ) {
        isHandlingInputMethodText = true
        body()
        isHandlingInputMethodText = false
        refreshMarkedTextAttributes()
        needsDisplay = true

        if commitsAfterChange, !hasMarkedText() {
            commandDelegate?.textViewDidCommitInputMethodText(self)
        }
    }

    private func currentTypingAttributes() -> [NSAttributedString.Key: Any] {
        typingAttributesProvider(currentTypingAttributeLocation())
    }

    private func currentTypingAttributeLocation() -> Int {
        if hasMarkedText() {
            let location = markedRange().location
            if location != NSNotFound {
                return location
            }
        }
        return selectedRange().location
    }

    private func typingAttributes(
        forReplacementRange replacementRange: NSRange
    ) -> [NSAttributedString.Key: Any] {
        let location = replacementRange.location == NSNotFound
            ? currentTypingAttributeLocation()
            : replacementRange.location
        return typingAttributesProvider(location)
    }

    private func textWithTypingAttributes(
        _ text: Any,
        attributes: [NSAttributedString.Key: Any]
    ) -> Any {
        if let attributedText = text as? NSAttributedString {
            let result = NSMutableAttributedString(attributedString: attributedText)
            result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
            return result
        }
        if let string = text as? String {
            return NSAttributedString(string: string, attributes: attributes)
        }
        return text
    }

    private func extendVisibleRowSelection(_ direction: VisibleRowSelectionDirection) -> Bool {
        let range = selectedRange()
        guard let state = visibleRowSelectionState(for: range, direction: direction),
              let nextFocusLocation = visibleRowSelectionFocus(
                from: state.focusLocation,
                moving: direction
              )
        else {
            return false
        }

        let nextState = VisibleRowSelectionState(
            anchorLocation: state.anchorLocation,
            focusLocation: nextFocusLocation
        )
        applyVisibleRowSelection(nextState)
        return true
    }

    private func visibleRowSelectionState(
        for range: NSRange,
        direction: VisibleRowSelectionDirection
    ) -> VisibleRowSelectionState? {
        guard range.location != NSNotFound else {
            return nil
        }

        let clampedLocation = max(0, min(range.location, displayedUTF16Count))
        let clampedRange = NSRange(
            location: clampedLocation,
            length: max(
                0,
                min(range.length, displayedUTF16Count - clampedLocation)
            )
        )
        guard clampedRange == range else {
            return nil
        }

        if let visibleRowSelectionState,
           selectionRange(for: visibleRowSelectionState) == clampedRange,
           isVisibleRowSelectionBoundary(visibleRowSelectionState.anchorLocation),
           isVisibleRowSelectionBoundary(visibleRowSelectionState.focusLocation) {
            return visibleRowSelectionState
        }

        let lowerBound = clampedRange.location
        let upperBound = clampedRange.location + clampedRange.length
        if clampedRange.length == 0 {
            guard isVisibleRowLineStart(lowerBound) else {
                return nil
            }
            return VisibleRowSelectionState(
                anchorLocation: lowerBound,
                focusLocation: lowerBound
            )
        }

        guard isVisibleRowSelectionBoundary(lowerBound),
              isVisibleRowSelectionBoundary(upperBound)
        else {
            return nil
        }

        switch direction {
        case .down:
            return VisibleRowSelectionState(anchorLocation: lowerBound, focusLocation: upperBound)
        case .up:
            return VisibleRowSelectionState(anchorLocation: upperBound, focusLocation: lowerBound)
        }
    }

    private func visibleRowSelectionFocus(
        from location: Int,
        moving direction: VisibleRowSelectionDirection
    ) -> Int? {
        switch direction {
        case .down:
            if let row = projection.lineIndex(startingAtUTF16Location: location) {
                return row.lineUTF16Range.upperBound
            }
            return location >= displayedUTF16Count && isVisibleRowSelectionBoundary(location)
                ? location
                : nil
        case .up:
            if let row = projection.lineIndex(endingAtUTF16Location: location),
               row.lineUTF16Range.lowerBound < row.lineUTF16Range.upperBound {
                return row.lineUTF16Range.lowerBound
            }
            return location <= 0 && isVisibleRowSelectionBoundary(location) ? location : nil
        }
    }

    private func applyVisibleRowSelection(_ state: VisibleRowSelectionState) {
        visibleRowSelectionState = state
        isApplyingVisibleRowSelection = true
        defer {
            isApplyingVisibleRowSelection = false
        }
        setSelectedRange(selectionRange(for: state))
        updateTypingAttributesForSelection()
        scrollRangeToVisible(NSRange(
            location: max(0, min(state.focusLocation, displayedUTF16Count)),
            length: 0
        ))
    }

    private func selectionRange(for state: VisibleRowSelectionState) -> NSRange {
        let lowerBound = min(state.anchorLocation, state.focusLocation)
        let upperBound = max(state.anchorLocation, state.focusLocation)
        return NSRange(location: lowerBound, length: upperBound - lowerBound)
    }

    private func isVisibleRowLineStart(_ location: Int) -> Bool {
        projection.isLineStart(location)
    }

    private func isVisibleRowSelectionBoundary(_ location: Int) -> Bool {
        projection.isLineBoundary(location)
    }

    private func performStructuralCommand(_ command: OutlineEditorStructuralCommand) -> Bool {
        revealConcealedSelection()
        let selection = currentSelection()
        guard selection.cursor != nil || !selection.segments.isEmpty else {
            return false
        }
        return commandDelegate?.textView(self, perform: command, selection: selection) ?? false
    }

    private func performStructuralCommand(
        _ command: OutlineEditorStructuralCommand,
        cursor: OutlineTextCursor
    ) -> Bool {
        commandDelegate?.textView(
            self,
            perform: command,
            selection: OutlineTextEditorSelection(cursor: cursor, segments: [])
        ) ?? false
    }

    private func performToggleHeading() -> Bool {
        revealConcealedSelection()
        return commandDelegate?.textView(self, toggleHeadingIn: selectedRange()) ?? false
    }

    private func performToggleFoldForCurrentSelection() -> Bool {
        revealConcealedSelection()
        let selection = currentSelection()
        guard selection.cursor != nil || !selection.segments.isEmpty else {
            return false
        }

        return commandDelegate?.textView(self, toggleFoldIn: selection) ?? false
    }

    private func performClipboardCommand(
        _ command: OutlineTextClipboardCommand,
        requiresSelection: Bool = true
    ) -> Bool {
        revealConcealedSelection()
        let range = selectedRange()
        guard !requiresSelection || range.length > 0 else {
            return false
        }

        return commandDelegate?.textView(
            self,
            performClipboard: command,
            selectedRange: range,
            pasteboard: .general
        ) ?? false
    }

    private func performApplicationUndo() -> Bool {
        commandDelegate?.textViewPerformUndo(self) ?? false
    }

    private func performApplicationRedo() -> Bool {
        commandDelegate?.textViewPerformRedo(self) ?? false
    }

    private func drawDisclosureGlyphs(in dirtyRect: NSRect) {
        for (row, lineIndex) in displayRowsNearViewport() where row.showsDisclosureGlyph {
            let rect = disclosureRect(for: row, lineIndex: lineIndex)
            guard rect.intersects(dirtyRect) else {
                continue
            }

            drawDisclosureGlyph(in: rect, isCollapsed: row.isCollapsed)
        }
    }

    private func disclosureCursor(at point: NSPoint) -> OutlineTextCursor? {
        for (row, lineIndex) in displayRowsNearViewport() where row.showsDisclosureGlyph {
            let rect = disclosureRect(for: row, lineIndex: lineIndex)
                .insetBy(
                    dx: -OutlineDisclosureGlyphLayout.disclosureHitOutset,
                    dy: -OutlineDisclosureGlyphLayout.disclosureHitOutset
                )
            guard rect.contains(point) else {
                continue
            }

            let current = currentCursor()
            let offset = current?.blockID == row.id ? current?.offset ?? 0 : 0
            return OutlineTextCursor(blockID: row.id, offset: offset)
        }

        return nil
    }

    private func disclosureRect(
        for row: OutlineVisibleRow,
        lineIndex: OutlineTextViewLineIndex
    ) -> NSRect {
        let lineRect = firstLineFragmentRect(for: lineIndex)
        let x = OutlineDisclosureGlyphLayout.disclosureMinX(
            textContainerOriginX: textContainerOrigin.x,
            visualIndentLevel: row.visualIndentLevel
        )
        return NSRect(
            x: x,
            y: lineRect.midY - OutlineDisclosureGlyphLayout.disclosureSize / 2,
            width: OutlineDisclosureGlyphLayout.disclosureSize,
            height: OutlineDisclosureGlyphLayout.disclosureSize
        )
    }

    private func firstLineFragmentRect(for lineIndex: OutlineTextViewLineIndex) -> NSRect {
        if textLayoutManager != nil {
            return textKit2LineFragmentRect(
                atUTF16Location: lineIndex.lineUTF16Range.lowerBound,
                isUpstreamAffinity: false
            ) ?? fallbackLineRect(for: lineIndex)
        }

        return textKit1LineFragmentRect(for: lineIndex)
    }

    private func textKit1LineFragmentRect(for lineIndex: OutlineTextViewLineIndex) -> NSRect {
        guard let layoutManager, let textContainer else {
            return fallbackLineRect(for: lineIndex)
        }

        layoutManager.ensureLayout(for: textContainer)
        if string.isEmpty ||
            (lineIndex.lineUTF16Range.isEmpty &&
                lineIndex.lineUTF16Range.lowerBound >= displayedUTF16Count) {
            return offsetTextContainerRect(layoutManager.extraLineFragmentRect)
        }

        let textLength = max(0, textStorage?.length ?? 0)
        guard textLength > 0 else {
            return offsetTextContainerRect(layoutManager.extraLineFragmentRect)
        }

        let characterLocation = max(0, min(lineIndex.lineUTF16Range.lowerBound, textLength - 1))
        let characterRange = NSRange(location: characterLocation, length: 1)
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: characterRange,
            actualCharacterRange: nil
        )
        guard glyphRange.location < layoutManager.numberOfGlyphs else {
            return fallbackLineRect(for: lineIndex)
        }

        return offsetTextContainerRect(layoutManager.lineFragmentUsedRect(
            forGlyphAt: glyphRange.location,
            effectiveRange: nil
        ))
    }

    private func caretLineRect(atUTF16Location location: Int) -> NSRect? {
        if textLayoutManager != nil {
            return textKit2CaretLineRect(atUTF16Location: location)
        }

        return textKit1CaretLineRect(atUTF16Location: location)
    }

    private func textKit1CaretLineRect(atUTF16Location location: Int) -> NSRect? {
        guard let layoutManager, let textContainer else {
            return nil
        }

        layoutManager.ensureLayout(for: textContainer)
        let textLength = max(0, textStorage?.length ?? 0)
        guard textLength > 0 else {
            return offsetTextContainerRect(layoutManager.extraLineFragmentRect)
        }

        let characterLocation: Int
        if location < textLength {
            characterLocation = max(0, location)
        } else if string.hasSuffix("\n") {
            return offsetTextContainerRect(layoutManager.extraLineFragmentRect)
        } else {
            characterLocation = textLength - 1
        }

        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: characterLocation, length: 1),
            actualCharacterRange: nil
        )
        guard glyphRange.location < layoutManager.numberOfGlyphs else {
            return offsetTextContainerRect(layoutManager.extraLineFragmentRect)
        }

        return offsetTextContainerRect(layoutManager.lineFragmentUsedRect(
            forGlyphAt: glyphRange.location,
            effectiveRange: nil
        ))
    }

    private func textKit2CaretLineRect(atUTF16Location location: Int) -> NSRect? {
        let textLength = displayedUTF16Count
        let clampedLocation = max(0, min(location, textLength))
        if textLength == 0 {
            return textKit2LineFragmentRect(
                atUTF16Location: 0,
                isUpstreamAffinity: false
            ) ?? fallbackLineRect(rowIndex: 0)
        }

        if clampedLocation == textLength, string.hasSuffix("\n") {
            if let trailingLineRect = textKit2LineFragmentRect(
                atUTF16Location: clampedLocation,
                isUpstreamAffinity: false
            ) {
                return trailingLineRect
            }
            if let previousLineRect = textKit2LineFragmentRect(
                atUTF16Location: max(0, clampedLocation - 1),
                isUpstreamAffinity: true
            ) {
                return previousLineRect.offsetBy(
                    dx: 0,
                    dy: max(previousLineRect.height, editorBaseFont.defaultLineHeight)
                )
            }
            return nil
        }

        return textKit2LineFragmentRect(
            atUTF16Location: clampedLocation,
            isUpstreamAffinity: clampedLocation == textLength
        )
    }

    private func textKit2LineFragmentRect(
        atUTF16Location location: Int,
        isUpstreamAffinity: Bool
    ) -> NSRect? {
        guard let textLayoutManager,
              let textContentManager = textLayoutManager.textContentManager
        else {
            return nil
        }

        let documentRange = textContentManager.documentRange
        let textLength = displayedUTF16Count
        let clampedLocation = max(0, min(location, textLength))
        guard let textLocation = textContentManager.location(
            documentRange.location,
            offsetBy: clampedLocation
        ) else {
            return nil
        }

        textLayoutManager.ensureLayout(for: NSTextRange(location: textLocation))
        guard let layoutFragment = textLayoutManager.textLayoutFragment(
            for: textLocation
        ), let lineFragment = layoutFragment.textLineFragment(
            for: textLocation,
            isUpstreamAffinity: isUpstreamAffinity
        ) else {
            return nil
        }

        var rect = lineFragment.typographicBounds
        rect.origin.x += layoutFragment.layoutFragmentFrame.minX
        rect.origin.y += layoutFragment.layoutFragmentFrame.minY
        return offsetTextContainerRect(rect)
    }

    private func displayRowsNearViewport() -> [(OutlineVisibleRow, OutlineTextViewLineIndex)] {
        guard !visibleRows.isEmpty else {
            return []
        }

        let displayIndexState = displayIndexState()
        guard let displayedRange = viewportUTF16Range(),
              let rowRange = displayedRowRange(
                intersectingUTF16Range: displayedRange,
                displayIndexState: displayIndexState
              )
        else {
            return Array(zip(visibleRows, currentDisplayLineIndices()))
        }

        return rowRange.map { rowIndex in
            (
                visibleRows[rowIndex],
                displayedLineIndex(
                    at: rowIndex,
                    displayIndexState: displayIndexState
                )
            )
        }
    }

    private func viewportUTF16Range() -> Range<Int>? {
        guard let textLayoutManager,
              let textContentManager = textLayoutManager.textContentManager
        else {
            return nil
        }

        let viewportController = textLayoutManager.textViewportLayoutController
        if viewportController.viewportRange == nil {
            viewportController.layoutViewport()
        }
        guard let viewportRange = viewportController.viewportRange else {
            return nil
        }

        let documentStart = textContentManager.documentRange.location
        let lowerBound = textContentManager.offset(
            from: documentStart,
            to: viewportRange.location
        )
        let upperBound = textContentManager.offset(
            from: documentStart,
            to: viewportRange.endLocation
        )
        guard lowerBound != NSNotFound, upperBound != NSNotFound else {
            return nil
        }

        let textLength = displayedUTF16Count
        let clampedLowerBound = max(0, min(lowerBound, textLength))
        let clampedUpperBound = max(clampedLowerBound, min(upperBound, textLength))
        if clampedLowerBound == clampedUpperBound {
            return clampedLowerBound..<min(textLength, clampedUpperBound + 1)
        }
        return clampedLowerBound..<clampedUpperBound
    }

    private func displayedRowRange(
        intersectingUTF16Range range: Range<Int>,
        displayIndexState: DisplayIndexState
    ) -> Range<Int>? {
        switch displayIndexState {
        case .synchronized:
            let normalizedRange = normalizedNonEmptyUTF16Range(range)
            return projection.rowRange(intersectingUTF16Range: normalizedRange)
        case .simpleEdit(let editContext):
            let lowerBound = projectionLocation(
                forDisplayedLocation: range.lowerBound,
                editContext: editContext
            )
            let upperBound = projectionLocation(
                forDisplayedLocation: max(range.lowerBound, range.upperBound - 1),
                editContext: editContext
            )
            let lowerRow = projection.rowIndex(containingUTF16Location: lowerBound) ?? 0
            let upperRow = projection.rowIndex(containingUTF16Location: upperBound) ?? lowerRow
            let rowLowerBound = max(0, min(lowerRow, upperRow))
            let rowUpperBound = min(
                visibleRows.count,
                max(lowerRow, upperRow) + 1
            )
            return rowLowerBound..<rowUpperBound
        case .requiresFullReindex:
            return nil
        }
    }

    private func displayedLineIndex(
        at rowIndex: Int,
        displayIndexState: DisplayIndexState
    ) -> OutlineTextViewLineIndex {
        let lineIndex = projection.lineIndices[rowIndex]
        guard case .simpleEdit(let editContext) = displayIndexState else {
            return lineIndex
        }

        let lowerShift = rowIndex > editContext.rowIndex ? editContext.utf16Delta : 0
        let upperShift = rowIndex >= editContext.rowIndex ? editContext.utf16Delta : 0
        let textLowerBound = lineIndex.textUTF16Range.lowerBound + lowerShift
        let textUpperBound = max(
            textLowerBound,
            lineIndex.textUTF16Range.upperBound + upperShift
        )
        let lineLowerBound = lineIndex.lineUTF16Range.lowerBound + lowerShift
        let lineUpperBound = max(
            lineLowerBound,
            lineIndex.lineUTF16Range.upperBound + upperShift
        )
        return OutlineTextViewLineIndex(
            blockID: lineIndex.blockID,
            rowIndex: lineIndex.rowIndex,
            text: lineIndex.text,
            textUTF16Range: textLowerBound..<textUpperBound,
            lineUTF16Range: lineLowerBound..<lineUpperBound
        )
    }

    private func displayIndexState() -> DisplayIndexState {
        if let pendingDisplayTextEdit {
            guard ProjectionTextMutation.canApplyIncrementally(
                pendingDisplayTextEdit,
                projection: projection
            ), let rowIndex = projection.rowIndex(
                containingUTF16Location: pendingDisplayTextEdit.affectedRange.location
            ) else {
                return .requiresFullReindex
            }
            return .simpleEdit(DisplayEditContext(
                rowIndex: rowIndex,
                utf16Delta: displayedUTF16Count - projection.utf16Count
            ))
        }

        if hasMarkedText() {
            let markedRange = markedRange()
            guard markedRange.location != NSNotFound,
                  !displayedTextContainsLineBreak(in: markedRange),
                  let rowIndex = projection.rowIndex(
                    containingUTF16Location: min(
                        markedRange.location,
                        projection.utf16Count
                    )
                  )
            else {
                return .requiresFullReindex
            }
            return .simpleEdit(DisplayEditContext(
                rowIndex: rowIndex,
                utf16Delta: displayedUTF16Count - projection.utf16Count
            ))
        }

        return .synchronized
    }

    private func displayedTextContainsLineBreak(in range: NSRange) -> Bool {
        guard let textStorage else {
            return true
        }
        let clampedRange = NSIntersectionRange(
            range,
            NSRange(location: 0, length: textStorage.length)
        )
        guard clampedRange.length > 0 else {
            return false
        }
        let text = (textStorage.string as NSString).substring(with: clampedRange)
        return text.contains("\n") || text.contains("\r")
    }

    private func projectionLocation(
        forDisplayedLocation location: Int,
        editContext: DisplayEditContext
    ) -> Int {
        let lineIndex = projection.lineIndices[editContext.rowIndex]
        let displayedEditedLineEnd =
            lineIndex.lineUTF16Range.upperBound + editContext.utf16Delta
        if location <= lineIndex.lineUTF16Range.lowerBound {
            return location
        }
        if location >= displayedEditedLineEnd {
            return location - editContext.utf16Delta
        }
        return lineIndex.lineUTF16Range.lowerBound
    }

    private func normalizedNonEmptyUTF16Range(_ range: Range<Int>) -> Range<Int> {
        guard range.isEmpty else {
            return range
        }
        let textLength = displayedUTF16Count
        let location = max(0, min(range.lowerBound, textLength))
        if textLength == 0 {
            return 0..<1
        }
        return min(location, textLength - 1)..<min(textLength, location + 1)
    }

    private func lineIndices(forDisplayedText text: String) -> [OutlineTextViewLineIndex] {
        guard !visibleRows.isEmpty else {
            return []
        }

        let nsString = text as NSString
        let utf16Length = nsString.length
        var nextUTF16Location = 0

        return visibleRows.enumerated().map { rowIndex, row in
            let lineStart = min(nextUTF16Location, utf16Length)
            let remainingLength = max(0, utf16Length - lineStart)
            let newlineRange: NSRange
            if rowIndex < visibleRows.count - 1, remainingLength > 0 {
                newlineRange = nsString.range(
                    of: "\n",
                    options: [],
                    range: NSRange(location: lineStart, length: remainingLength)
                )
            } else {
                newlineRange = NSRange(location: NSNotFound, length: 0)
            }

            let textEnd: Int
            let lineEnd: Int
            if newlineRange.location != NSNotFound {
                textEnd = newlineRange.location
                lineEnd = min(utf16Length, newlineRange.location + newlineRange.length)
            } else {
                textEnd = utf16Length
                lineEnd = utf16Length
            }

            nextUTF16Location = lineEnd

            return OutlineTextViewLineIndex(
                blockID: row.id,
                rowIndex: rowIndex,
                text: nsString.substring(
                    with: NSRange(location: lineStart, length: max(0, textEnd - lineStart))
                ),
                textUTF16Range: lineStart..<textEnd,
                lineUTF16Range: lineStart..<lineEnd
            )
        }
    }

    private func offsetTextContainerRect(_ rect: NSRect) -> NSRect {
        var next = rect
        next.origin.x += textContainerOrigin.x
        next.origin.y += textContainerOrigin.y
        return next
    }

    private func fallbackLineRect(for lineIndex: OutlineTextViewLineIndex) -> NSRect {
        fallbackLineRect(rowIndex: lineIndex.rowIndex)
    }

    private func fallbackLineRect(rowIndex: Int) -> NSRect {
        let font = editorBaseFont
        let lineHeight = font.defaultLineHeight
        return NSRect(
            x: textContainerOrigin.x,
            y: textContainerOrigin.y + CGFloat(rowIndex) * lineHeight,
            width: bounds.width,
            height: lineHeight
        )
    }

    private func drawDisclosureGlyph(in rect: NSRect, isCollapsed: Bool) {
        let path = NSBezierPath()
        if isCollapsed {
            path.move(to: NSPoint(x: rect.minX + 2, y: rect.minY + 1))
            path.line(to: NSPoint(x: rect.minX + 2, y: rect.maxY - 1))
            path.line(to: NSPoint(x: rect.maxX - 1, y: rect.midY))
        } else {
            path.move(to: NSPoint(x: rect.minX + 1, y: rect.minY + 2))
            path.line(to: NSPoint(x: rect.maxX - 1, y: rect.minY + 2))
            path.line(to: NSPoint(x: rect.midX, y: rect.maxY - 1))
        }
        path.close()
        NSColor.tertiaryLabelColor.setFill()
        path.fill()
    }

    private enum VisibleRowSelectionDirection {
        case up
        case down
    }

    private struct VisibleRowSelectionState {
        var anchorLocation: Int
        var focusLocation: Int
    }

    private struct DisplayEditContext {
        var rowIndex: Int
        var utf16Delta: Int
    }

    private enum DisplayIndexState {
        case synchronized
        case simpleEdit(DisplayEditContext)
        case requiresFullReindex
    }
}

private extension NSEvent {
    var isCommandF: Bool {
        normalizedStructuralModifiers == .command && charactersIgnoringModifiers?.lowercased() == "f"
    }

    var isCommandReturn: Bool {
        normalizedStructuralModifiers == .command && (keyCode == 36 || keyCode == 76)
    }

    var isControlReturn: Bool {
        normalizedStructuralModifiers == .control && (keyCode == 36 || keyCode == 76)
    }

    var isCommandLeftBracket: Bool {
        normalizedStructuralModifiers == .command && charactersIgnoringModifiers == "["
    }

    var isCommandRightBracket: Bool {
        normalizedStructuralModifiers == .command && charactersIgnoringModifiers == "]"
    }

    private var normalizedStructuralModifiers: NSEvent.ModifierFlags {
        modifierFlags.intersection([.command, .option, .control, .shift])
    }
}

private extension NSMenu {
    func removeRedundantSeparators() {
        var previousItemWasSeparator = true
        for item in items {
            guard item.isSeparatorItem else {
                previousItemWasSeparator = false
                continue
            }

            if previousItemWasSeparator {
                removeItem(item)
            } else {
                previousItemWasSeparator = true
            }
        }

        while let lastItem = items.last, lastItem.isSeparatorItem {
            removeItem(lastItem)
        }
    }
}

private extension NSMenuItem {
    var hasFontEditingCommand: Bool {
        if let action, Self.fontEditingSelectors.contains(action) {
            return true
        }

        return submenu?.items.contains { $0.hasFontEditingCommand } ?? false
    }

    static let fontEditingSelectors: [Selector] = [
        #selector(NSFontManager.orderFrontFontPanel(_:)),
        #selector(NSFontChanging.changeFont(_:)),
        Selector(("toggleBoldface:")),
        Selector(("toggleItalics:")),
        Selector(("toggleUnderline:")),
        Selector(("increaseFontSize:")),
        Selector(("decreaseFontSize:")),
        #selector(NSTextView.raiseBaseline(_:)),
        #selector(NSTextView.lowerBaseline(_:)),
        #selector(NSText.superscript(_:)),
        #selector(NSText.subscript(_:)),
        #selector(NSText.unscript(_:))
    ]
}

enum OutlineDisclosureGlyphLayout {
    static let indentWidth: CGFloat = 24
    static let disclosureSize: CGFloat = 9
    static let disclosureHitOutset: CGFloat = 5
    static let disclosureTextGap: CGFloat = 4

    private static var disclosureColumnWidth: CGFloat {
        disclosureSize + disclosureTextGap
    }

    static func textIndent(forVisualIndentLevel visualIndentLevel: Int) -> CGFloat {
        disclosureColumnWidth + CGFloat(max(0, visualIndentLevel)) * indentWidth
    }

    static func disclosureMinX(textContainerOriginX: CGFloat, visualIndentLevel: Int) -> CGFloat {
        textContainerOriginX
            + textIndent(forVisualIndentLevel: visualIndentLevel)
            - disclosureColumnWidth
    }
}

private extension NSFont {
    var defaultLineHeight: CGFloat {
        ascender - descender + leading
    }
}
