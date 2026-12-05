import AppKit
import OSLog
import SwiftUI

private let contentUndoLogger = Logger(
    subsystem: "com.roboc.apple.RobocOutline",
    category: "Undo"
)

private extension NSPasteboard.PasteboardType {
    static let robocOutlineStructuredText = NSPasteboard.PasteboardType(
        "com.roboc.apple.roboc-outline.structured-text"
    )
}

struct OutlineEditorProjectionContext {
    var resolvedScope: OutlineResolvedEditorScope
    var visibleRows: [OutlineVisibleRow]
    var projection: OutlineTextViewProjection
}

@MainActor
struct ContentView: View {
    @Binding var document: OutlineMarkdownDocument
    @Environment(\.undoManager) private var windowUndoManager
    @Environment(\.outlineDocumentUndoManager) private var documentUndoManager
    private var undoManager: UndoManager? { documentUndoManager ?? windowUndoManager }
    @EnvironmentObject private var fontSettings: OutlineEditorFontSettings
    @StateObject private var editorSession: OutlineEditorSession
    private var externalNavigatorVisibility: Binding<Bool>?
    private var externalNavigatorWidth: Binding<Double>?
    private var usesNativeNavigation: Bool
    private var externalUndoActions: OutlineEditorUndoActions?
    private var onEditorInteraction: () -> Void
    private weak var viewCache: OutlineEditorViewCache?

    private var undoCoordinator: OutlineEditorUndoCoordinator { editorSession.undoCoordinator }
    private var collapsedIDs: Set<OutlineBlockID> {
        get { editorSession.collapsedIDs }
        nonmutating set { editorSession.collapsedIDs = newValue }
    }
    private var searchSession: OutlineSearchSession {
        get { editorSession.searchSession }
        nonmutating set { editorSession.searchSession = newValue }
    }
    private var isSearchPresented: Bool {
        get { editorSession.isSearchPresented }
        nonmutating set { editorSession.isSearchPresented = newValue }
    }
    private var editorScope: OutlineEditorScope {
        get { editorSession.editorScope }
        nonmutating set { editorSession.editorScope = newValue }
    }
    private var navigatorSelectionIDs: Set<OutlineBlockID> {
        get { editorSession.navigatorSelectionIDs }
        nonmutating set { editorSession.navigatorSelectionIDs = newValue }
    }
    private var selectionRestoreRevision: Int {
        get { editorSession.selectionRestoreRevision }
        nonmutating set { editorSession.selectionRestoreRevision = newValue }
    }
    private var editorFocusRequestRevision: Int {
        get { editorSession.editorFocusRequestRevision }
        nonmutating set { editorSession.editorFocusRequestRevision = newValue }
    }
    private var searchFocusRequestRevision: Int {
        get { editorSession.searchFocusRequestRevision }
        nonmutating set { editorSession.searchFocusRequestRevision = newValue }
    }
    private var selectionScrollBehavior: OutlineTextSelectionScrollBehavior {
        get { editorSession.selectionScrollBehavior }
        nonmutating set { editorSession.selectionScrollBehavior = newValue }
    }

    init(document: Binding<OutlineMarkdownDocument>, session: OutlineEditorSession? = nil, navigatorVisibility: Binding<Bool>? = nil, navigatorWidth: Binding<Double>? = nil, usesNativeNavigation: Bool = true, fileUndoActions: OutlineEditorUndoActions? = nil, viewCache: OutlineEditorViewCache? = nil, onEditorInteraction: @escaping () -> Void = {}) {
        _document = document
        externalNavigatorVisibility = navigatorVisibility
        externalNavigatorWidth = navigatorWidth
        self.usesNativeNavigation = usesNativeNavigation
        externalUndoActions = fileUndoActions
        self.onEditorInteraction = onEditorInteraction
        self.viewCache = viewCache
        _editorSession = StateObject(wrappedValue: session ?? OutlineEditorSession(
            document: document.wrappedValue.textDocument
        ))
    }

    private var outlineModel: OutlineDocumentModel {
        OutlineDocumentModel(textDocument: document.textDocument)
    }

    private var normalizedEditorScope: OutlineEditorScope {
        outlineModel.normalizedEditorScope(editorScope)
    }

    private var effectiveCollapsedIDs: Set<OutlineBlockID> {
        searchSession.revealState.effectiveCollapsedIDs(collapsedIDs)
    }

    private var resolvedEditorScope: OutlineResolvedEditorScope {
        outlineModel.resolvedEditorScope(normalizedEditorScope, collapsedIDs: effectiveCollapsedIDs)
    }

    private var visibleRows: [OutlineVisibleRow] {
        resolvedEditorScope.rows
    }

    private var projection: OutlineTextViewProjection {
        OutlineTextViewProjection(visibleRows: visibleRows)
    }

    private var editorProjectionContext: OutlineEditorProjectionContext {
        let entry = viewCache?.entry(for: editorSession)
        let collapsed = effectiveCollapsedIDs
        if let cached = entry?.projection, cached.document == document.textDocument,
           cached.scope == editorScope, cached.collapsedIDs == collapsed { return cached.context }
        let resolvedScope = resolvedEditorScope
        let visibleRows = resolvedScope.rows
        let context = OutlineEditorProjectionContext(
            resolvedScope: resolvedScope,
            visibleRows: visibleRows,
            projection: OutlineTextViewProjection(visibleRows: visibleRows)
        )
        entry?.projection = OutlineEditorProjectionCache(document: document.textDocument,
            scope: editorScope, collapsedIDs: collapsed, context: context)
        return context
    }

    private var editorSnapshot: OutlineEditorSnapshot {
        OutlineEditorSnapshot(
            textDocument: document.textDocument,
            collapsedIDs: collapsedIDs,
            searchRevealState: searchSession.revealState,
            editorScope: normalizedEditorScope,
            selection: editorSelection
        )
    }

    private var editorSelection: OutlineTextEditorSelection {
        editorSession.selection
    }

    @ViewBuilder
    private var headingNavigator: some View {
        let navigator = HeadingNavigatorView(
            showsNavigationTitle: usesNativeNavigation,
                document: document.textDocument,
                collapsedHeadingIDs: effectiveCollapsedIDs,
                onSetHeadingCollapsed: performNavigatorFold,
                onInteraction: onEditorInteraction,
                selection: navigatorScopeBinding,
                selectedHeadingIDs: $editorSession.navigatorSelectionIDs,
                canMoveHeadings: canMoveHeadings,
                onMoveHeadings: performMoveHeadings
            )
        if let viewCache, !usesNativeNavigation {
            OutlineCachedHeadingNavigator(content: navigator,
                input: OutlineHeadingNavigatorInput(document: document.textDocument,
                    scope: normalizedEditorScope, selectedIDs: navigatorSelectionIDs,
                    collapsedIDs: effectiveCollapsedIDs),
                entry: viewCache.entry(for: editorSession))
        } else {
            navigator
        }
    }

    private var editorDetail: some View {
        VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    OutlineSearchFieldView(
                        query: searchSession.query, status: searchSession.status,
                        isPresented: isSearchPresented,
                        focusRequestRevision: searchFocusRequestRevision,
                        onQueryChange: updateSearchQuery, onSubmit: performSearch,
                        onEndSearch: finishSearch
                    )
                    .frame(minWidth: 260, idealWidth: 340, maxWidth: 340)
                    .frame(height: 36)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.bar)
                .frame(height: isSearchPresented ? 44 : 0)
                .clipped()
                .accessibilityHidden(!isSearchPresented)
                editorView
            }
    }

    @ViewBuilder
    private var editorLayout: some View {
        if usesNativeNavigation {
            NavigationSplitView(columnVisibility: Binding(
                get: { (externalNavigatorVisibility?.wrappedValue ?? editorSession.isNavigatorVisible) ? .all : .detailOnly },
                set: { value in
                    editorSession.isNavigatorVisible = value != .detailOnly
                    externalNavigatorVisibility?.wrappedValue = value != .detailOnly
                }
            )) { headingNavigator } detail: { editorDetail }
        } else {
            HSplitView {
                if externalNavigatorVisibility?.wrappedValue ?? editorSession.isNavigatorVisible {
                    headingNavigator.frame(minWidth: 140, idealWidth: externalNavigatorWidth?.wrappedValue ?? editorSession.navigatorWidth, maxWidth: 360)
                        .background(OutlineSplitPositionKeeper(position: externalNavigatorWidth ?? $editorSession.navigatorWidth, minimumWidth: 140, maximumWidth: 360).frame(width: 0, height: 0))
                }
                editorDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    var body: some View {
        editorLayout
        .focusedSceneValue(\.outlineSearchActions, OutlineSearchActions(focus: focusSearch))
        .focusedSceneValue(
            \.outlineEditorUndoActions,
            OutlineEditorUndoActions(
                undo: { _ = performUndo() },
                redo: { _ = performRedo() },
                canUndo: { OutlineSearchUndoRouting.activeEditor.map { $0.undoManager?.canUndo ?? false } ?? externalUndoActions?.canUndo() ?? (undoManager?.canUndo ?? false) },
                canRedo: { OutlineSearchUndoRouting.activeEditor.map { $0.undoManager?.canRedo ?? false } ?? externalUndoActions?.canRedo() ?? (undoManager?.canRedo ?? false) }
            )
        )
        .focusedSceneValue(
            \.outlineEditorFoldActions,
            OutlineEditorFoldActions(
                toggle: { _ = performToggleFold(selection: editorSelection) },
                canToggle: { OutlineSearchUndoRouting.activeEditor == nil && canToggleFold(selection: editorSelection) }
            )
        )
        .focusedSceneValue(
            \.outlineEditorRowKindActions,
            OutlineEditorRowKindActions(
                toggleHeading: { _ = performToggleHeading() },
                canToggleHeading: { OutlineSearchUndoRouting.activeEditor == nil && canToggleHeading() }
            )
        )
        .focusedSceneValue(
            \.outlineEditorIndentActions,
            OutlineEditorIndentActions(
                indent: { _ = performStructuralCommand(.indent) },
                outdent: { _ = performStructuralCommand(.outdent) },
                canIndent: { OutlineSearchUndoRouting.activeEditor == nil && canPerformStructuralCommand(.indent) },
                canOutdent: { OutlineSearchUndoRouting.activeEditor == nil && canPerformStructuralCommand(.outdent) }
            )
        )
    }

    private func updateSearchQuery(_ query: String) {
        let previousRows = visibleRows
        let wasRevealing = !searchSession.revealState.expandedHeadingIDs.isEmpty
        searchSession.updateQuery(query)
        if query.isEmpty, wasRevealing {
            undoCoordinator.breakTextCoalescing()
            restoreVisibleSelection(previousRows: previousRows)
        }
    }

    private func performSearch() {
        guard let match = searchSession.execute(
            in: outlineModel, scope: normalizedEditorScope,
            collapsedIDs: collapsedIDs, selection: editorSelection
        ) else { return }
        undoCoordinator.breakTextCoalescing()
        restoreSelection(match.selection, scrollBehavior: .revealSelection)
    }

    private func finishSearch() {
        searchSession.finishPreservingDisplay()
        isSearchPresented = false
        undoCoordinator.breakTextCoalescing()
        editorFocusRequestRevision += 1
    }

    private func focusSearch() {
        onEditorInteraction()
        undoCoordinator.breakTextCoalescing()
        isSearchPresented = true
        searchFocusRequestRevision += 1
    }

    private func restoreVisibleSelection(previousRows: [OutlineVisibleRow]) {
        let model = outlineModel
        let scope = resolvedEditorScope
        let ancestors = editorSelection.searchStart.flatMap { model.index(for: $0.blockID) }.map {
            model.ancestorHeadingIDs(of: $0, in: scope.contentRange)
        } ?? []
        let restored = OutlineFoldSelectionResolver.selection(
            afterFolding: editorSelection, previousVisibleRows: previousRows,
            nextVisibleRows: scope.rows, targetHeadingIDs: ancestors
        )
        if restored != editorSelection { restoreSelection(restored) }
    }

    private func reconcileSearchAfterEditing(changedBlockID: OutlineBlockID? = nil) {
        guard searchSession.lastMatch != nil || searchSession.revealState != .empty ||
                searchSession.status != .idle else { return }
        if let changedBlockID, changedBlockID == searchSession.revealState.targetBlockID {
            // A native single-row text edit cannot change ancestry. Keep this
            // common typing path free of document-wide reveal calculations.
            searchSession.invalidateContinuation()
            return
        }
        searchSession.reconcileAfterEditing(
            in: outlineModel, scope: normalizedEditorScope,
            collapsedIDs: collapsedIDs, selection: editorSelection
        )
    }

    private var editorView: some View {
        let context = editorProjectionContext
        return OutlineTextEditorView(
            text: context.projection.string,
            visibleRows: context.visibleRows,
            projection: context.projection,
            editorFont: fontSettings.font,
            selection: editorSelection,
            selectionRestoreRevision: selectionRestoreRevision,
            selectionScrollBehavior: selectionScrollBehavior,
            focusRequestRevision: editorFocusRequestRevision,
            onFocusSearch: focusSearch,
            onRevealSelection: revealConcealedSelection,
            onTextChange: { input, selectedRange, beforeSelection in
                onEditorInteraction()
                performProjectionTextMutation(
                    input,
                    selectedRange: selectedRange,
                    beforeSelection: beforeSelection
                )
            },
            onSelectionChange: { selection in
                onEditorInteraction()
                if selection != editorSelection,
                   searchSession.lastMatch != nil || searchSession.status != .idle {
                    searchSession.invalidateContinuation()
                }
                editorSession.selection = selection
            },
            onCommand: performStructuralCommand,
            onToggleHeading: performToggleHeading,
            onToggleFold: performToggleFold,
            onClipboardCommand: performClipboardCommand,
            onUndo: performUndo,
            onRedo: performRedo,
            presentationEntry: viewCache?.entry(for: editorSession)
        )
    }

    private var editorScopeBinding: Binding<OutlineEditorScope> {
        Binding(
            get: { normalizedEditorScope },
            set: { setEditorScope($0) }
        )
    }

    private var navigatorScopeBinding: Binding<OutlineEditorScope> {
        Binding(
            get: { normalizedEditorScope },
            set: { setEditorScope($0, syncNavigatorSelection: false) }
        )
    }

    private func setEditorScope(
        _ scope: OutlineEditorScope,
        syncNavigatorSelection: Bool = true
    ) {
        let normalizedScope = outlineModel.normalizedEditorScope(scope)
        if normalizedScope != normalizedEditorScope {
            searchSession.changeScope(normalizedScope)
            undoCoordinator.breakTextCoalescing()
        }
        editorScope = normalizedScope
        if syncNavigatorSelection {
            if let rootHeadingID = normalizedScope.rootHeadingID {
                navigatorSelectionIDs = [rootHeadingID]
            } else {
                navigatorSelectionIDs = []
            }
        }
        if let rootHeadingID = normalizedScope.rootHeadingID {
            collapsedIDs.remove(rootHeadingID)
        }
        reconcileSelectionToEditorScope()
        restoreVisibleSelection(previousRows: visibleRows)
    }

    private func reconcileSelectionToEditorScope() {
        let resolvedScope = resolvedEditorScope
        guard !selection(editorSelection, isContainedIn: resolvedScope, document: document.textDocument) else {
            return
        }

        restoreSelection(fallbackSelection(in: resolvedScope))
    }

    private func performStructuralCommand(
        _ command: OutlineEditorStructuralCommand,
        selection: OutlineTextEditorSelection
    ) -> Bool {
        if command.usesRowSelectionTarget, !selection.segments.isEmpty {
            return performSelectedRowsStructuralCommand(command, selection: selection)
        }

        guard let cursor = structuralCommandTargetCursor(selection: selection) else {
            return false
        }

        let before = makeEditorSnapshot(selection: selection)
        let beforeScope = resolvedEditorScope
        guard let result = OutlineDocumentCommand.apply(
            command,
            to: document.textDocument,
            visibleRows: visibleRows,
            cursor: cursor,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }
        let resultSelection = OutlineTextEditorSelection(cursor: result.selection, segments: [])
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: result.document,
            selection: resultSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = result.document
            restoreSelection(resultSelection, scrollBehavior: command.usesRowSelectionTarget
                ? .preservePosition(of: selection) : .revealSelection)
        }
        registerUndo(from: before, actionName: String(localized: "Edit Outline"))
        return true
    }

    private func performStructuralCommand(_ command: OutlineEditorStructuralCommand) -> Bool {
        performStructuralCommand(command, selection: editorSelection)
    }

    private func performSelectedRowsStructuralCommand(
        _ command: OutlineEditorStructuralCommand,
        selection: OutlineTextEditorSelection
    ) -> Bool {
        let rowIDs = orderedUniqueRowIDs(for: selection.segments)
        guard !rowIDs.isEmpty else {
            return false
        }

        let before = makeEditorSnapshot(selection: selection)
        let beforeScope = resolvedEditorScope
        guard let updatedDocument = OutlineDocumentCommand.apply(
            command,
            to: document.textDocument,
            rowIDs: rowIDs
        ) else {
            return false
        }
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: updatedDocument,
            selection: selection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = updatedDocument
            restoreSelection(selection, scrollBehavior: .preservePosition(of: selection))
        }
        registerUndo(from: before, actionName: String(localized: "Edit Outline"))
        return true
    }

    private func canPerformStructuralCommand(_ command: OutlineEditorStructuralCommand) -> Bool {
        if command.usesRowSelectionTarget, !editorSelection.segments.isEmpty {
            let rowIDs = orderedUniqueRowIDs(for: editorSelection.segments)
            guard let updatedDocument = OutlineDocumentCommand.apply(
                command,
                to: document.textDocument,
                rowIDs: rowIDs
            ) else {
                return false
            }

            return updatedDocument != document.textDocument &&
                scopedMutationIsValid(
                    beforeScope: resolvedEditorScope,
                    after: updatedDocument,
                    selection: editorSelection
                )
        }

        guard let cursor = structuralCommandTargetCursor(selection: editorSelection),
              let result = OutlineDocumentCommand.apply(
                  command,
                  to: document.textDocument,
                  visibleRows: visibleRows,
                  cursor: cursor,
                  collapsedIDs: effectiveCollapsedIDs
              )
        else {
            return false
        }

        return result.document != document.textDocument &&
            scopedMutationIsValid(
                beforeScope: resolvedEditorScope,
                after: result.document,
                selection: OutlineTextEditorSelection(cursor: result.selection, segments: [])
            )
    }

    private func structuralCommandTargetCursor(
        selection: OutlineTextEditorSelection
    ) -> OutlineTextCursor? {
        if let cursor = selection.cursor {
            return cursor
        }

        guard let firstSegment = selection.segments.first else {
            return nil
        }
        return OutlineTextCursor(blockID: firstSegment.blockID, offset: 0)
    }

    private func performToggleHeading(selectedRange: NSRange? = nil) -> Bool {
        guard let rowIDs = toggleHeadingTargetRowIDs(selectedRange: selectedRange) else {
            return false
        }

        let beforeSelection = selectedRange.map {
            selection(for: $0, in: document.textDocument)
        } ?? editorSelection
        let before = makeEditorSnapshot(selection: beforeSelection)
        let beforeScope = resolvedEditorScope
        guard let updatedDocument = OutlineDocumentCommand.toggleHeading(
            in: document.textDocument,
            rowIDs: rowIDs,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: updatedDocument,
            selection: beforeSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = updatedDocument
            restoreSelection(beforeSelection)
        }
        registerUndo(from: before, actionName: String(localized: "Toggle Heading"))
        return true
    }

    private func canToggleHeading(selectedRange: NSRange? = nil) -> Bool {
        guard let rowIDs = toggleHeadingTargetRowIDs(selectedRange: selectedRange) else {
            return false
        }

        guard let updatedDocument = OutlineDocumentCommand.toggleHeading(
            in: document.textDocument,
            rowIDs: rowIDs,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }

        return scopedMutationIsValid(
            beforeScope: resolvedEditorScope,
            after: updatedDocument,
            selection: editorSelection
        )
    }

    private func toggleHeadingTargetRowIDs(selectedRange: NSRange? = nil) -> [OutlineBlockID]? {
        if let selectedRange {
            if selectedRange.length > 0 {
                let segments = projection.textSelectionSegments(forUTF16Range: selectedRange, preserving: editorSelection)
                let rowIDs = orderedUniqueRowIDs(for: segments)
                if !rowIDs.isEmpty {
                    return rowIDs
                }
            }

            guard let location = projection.resolvedLocation(atUTF16Location: selectedRange.location) else {
                return nil
            }
            return [location.blockID]
        }

        if !editorSelection.segments.isEmpty {
            let rowIDs = orderedUniqueRowIDs(for: editorSelection.segments)
            return rowIDs.isEmpty ? nil : rowIDs
        }

        if let cursor = editorSelection.cursor {
            return [cursor.blockID]
        }

        return nil
    }

    private func orderedUniqueRowIDs(for segments: [OutlineTextSelectionSegment]) -> [OutlineBlockID] {
        let selectedIDs = Set(segments.map(\.blockID))
        return visibleRows.map(\.id).filter { selectedIDs.contains($0) }
    }

    private func performToggleFold(selection: OutlineTextEditorSelection) -> Bool {
        let selectedRowIDs = foldSelectedRowIDs(for: selection)
        guard let plan = OutlineDocumentCommand.foldPlan(
            in: document.textDocument,
            visibleRows: visibleRows,
            selectedRowIDs: selectedRowIDs,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }
        return performSetFold(plan, selection: selection, preservesSelection: false)
    }

    private func performNavigatorFold(_ id: OutlineBlockID, collapsed: Bool) {
        _ = performSetFold(
            OutlineFoldPlan(headingIDs: [id], collapsed: collapsed),
            selection: editorSelection,
            preservesSelection: true
        )
    }

    private func revealConcealedSelection(
        _ selection: OutlineTextEditorSelection
    ) -> OutlineEditorProjectionContext {
        let ids = selection.cursor.map { [$0.blockID] } ?? selection.segments.map(\.blockID)
        let model = outlineModel
        let range = resolvedEditorScope.contentRange
        let ancestors = Set(ids.flatMap { id in
            model.index(for: id).map { model.ancestorHeadingIDs(of: $0, in: range) } ?? []
        }).intersection(effectiveCollapsedIDs)
        if !ancestors.isEmpty {
            _ = performSetFold(
                OutlineFoldPlan(headingIDs: Array(ancestors), collapsed: false),
                selection: selection, preservesSelection: true
            )
        }
        return editorProjectionContext
    }

    private func performSetFold(
        _ plan: OutlineFoldPlan,
        selection: OutlineTextEditorSelection,
        preservesSelection: Bool
    ) -> Bool {
        guard let result = OutlineDocumentCommand.setFold(
            in: document.textDocument,
            collapsedIDs: collapsedIDs,
            headingIDs: plan.headingIDs,
            collapsed: plan.collapsed
        ) else {
            return false
        }

        let before = makeEditorSnapshot(selection: selection)
        let nextModel = OutlineDocumentModel(textDocument: result.document)
        let nextScope = nextModel.normalizedEditorScope(editorScope)
        let nextReveal = searchSession.revealState.removingConflicts(
            with: plan.headingIDs, in: nextModel
        )
        let nextVisibleRows = nextModel.visibleRows(
            scope: nextScope,
            collapsedIDs: nextReveal.effectiveCollapsedIDs(result.collapsedIDs)
        )
        let resultSelection = preservesSelection ? selection : OutlineFoldSelectionResolver.selection(
            afterFolding: selection,
            previousVisibleRows: visibleRows,
            nextVisibleRows: nextVisibleRows,
            targetHeadingIDs: plan.headingIDs
        )
        performWithoutImplicitUndoRegistration {
            document.textDocument = result.document
            collapsedIDs = result.collapsedIDs
            searchSession.revealState = nextReveal
            restoreSelection(resultSelection, scrollBehavior: preservesSelection
                ? .preserveViewport : .preservePosition(of: selection))
        }
        guard before != editorSnapshot else {
            return false
        }
        registerUndo(from: before, actionName: String(localized: "Toggle Fold"))
        return true
    }

    private func canToggleFold(selection: OutlineTextEditorSelection) -> Bool {
        OutlineDocumentCommand.foldPlan(
            in: document.textDocument,
            visibleRows: visibleRows,
            selectedRowIDs: foldSelectedRowIDs(for: selection),
            collapsedIDs: effectiveCollapsedIDs
        ) != nil
    }

    private func foldSelectedRowIDs(
        for selection: OutlineTextEditorSelection
    ) -> [OutlineBlockID] {
        if !selection.segments.isEmpty {
            return orderedUniqueRowIDs(for: selection.segments)
        }
        if let cursor = selection.cursor {
            return [cursor.blockID]
        }
        return []
    }

    private func performMoveHeadings(
        _ sourceHeadingIDs: [OutlineBlockID],
        to destination: OutlineHeadingMoveDestination
    ) -> Bool {
        let before = editorSnapshot
        guard let result = OutlineDocumentCommand.moveHeadingSections(
            in: document.textDocument,
            sourceHeadingIDs: sourceHeadingIDs,
            destination: destination
        ) else {
            return false
        }

        var nextDocument = result.document
        var nextCollapsedIDs = collapsedIDs
        nextCollapsedIDs.subtract(result.revealIDs)
        nextDocument.setHeadingCollapsed(false, ids: result.revealIDs)
        let resultSelection = selectionPreservingCurrentEditorContext(
            after: nextDocument,
            collapsedIDs: nextCollapsedIDs
        )
        performWithoutImplicitUndoRegistration {
            document.textDocument = nextDocument
            collapsedIDs = nextCollapsedIDs
            restoreSelection(resultSelection)
        }
        let actionName = result.movedHeadingIDs.count > 1
            ? String(localized: "Move Headings")
            : String(localized: "Move Heading")
        registerUndo(from: before, actionName: actionName)
        return true
    }

    private func canMoveHeadings(
        _ sourceHeadingIDs: [OutlineBlockID],
        to destination: OutlineHeadingMoveDestination
    ) -> Bool {
        OutlineDocumentCommand.moveHeadingSections(
            in: document.textDocument,
            sourceHeadingIDs: sourceHeadingIDs,
            destination: destination
        ) != nil
    }

    private func performClipboardCommand(
        _ command: OutlineTextClipboardCommand,
        selectedRange: NSRange,
        pasteboard: NSPasteboard
    ) -> Bool {
        if command == .paste {
            return pasteText(selectedRange: selectedRange, from: pasteboard)
        }

        let segments = projection.textSelectionSegments(forUTF16Range: selectedRange, preserving: editorSelection)
        guard !segments.isEmpty else {
            return false
        }

        editorSession.selection = OutlineTextEditorSelection(
            cursor: nil, segments: segments,
            preservesTextFragments: editorSelection.preservesTextFragments
        )
        switch command {
        case .copy:
            return copySelection(segments, to: pasteboard)
        case .cut:
            guard copySelection(segments, to: pasteboard) else {
                return false
            }
            return deleteSelection(segments, actionName: String(localized: "Cut Text"))
        case .delete:
            return deleteSelection(segments, actionName: String(localized: "Delete Text"))
        case .paste:
            return false
        }
    }

    private func performUndo() -> Bool {
        if let editor = OutlineSearchUndoRouting.activeEditor {
            editor.undoManager?.undo()
            return true
        }
        if let externalUndoActions { externalUndoActions.undo(); return true }
        contentUndoLogger.info("content.performUndo requested canUndo=\(undoManager?.canUndo ?? false, privacy: .public)")
        guard let undoManager, undoManager.canUndo else {
            return false
        }

        undoManager.undo()
        return true
    }

    private func performRedo() -> Bool {
        if let editor = OutlineSearchUndoRouting.activeEditor {
            editor.undoManager?.redo()
            return true
        }
        if let externalUndoActions { externalUndoActions.redo(); return true }
        contentUndoLogger.info("content.performRedo requested canRedo=\(undoManager?.canRedo ?? false, privacy: .public)")
        guard let undoManager, undoManager.canRedo else {
            return false
        }

        undoManager.redo()
        return true
    }

    private func performProjectionTextMutation(
        _ input: ProjectionTextMutationInput,
        selectedRange: NSRange,
        beforeSelection: OutlineTextEditorSelection?
    ) {
        let before = makeEditorSnapshot(selection: beforeSelection ?? editorSelection)
        let context = editorProjectionContext
        let beforeScope = context.resolvedScope
        let mutation = ProjectionTextMutation.apply(
            input,
            updating: document.textDocument,
            visibleRows: context.visibleRows,
            projection: context.projection
        )
        guard mutation.changedBlockID != nil ||
                mutation.document != document.textDocument else {
            return
        }

        let updatedSelection = selection(
            for: selectedRange,
            incrementalChangedBlockID: mutation.changedBlockID,
            currentContext: context,
            in: mutation.document
        )
        if !mutation.isIncrementalTextEdit {
            guard scopedMutationIsValid(
                beforeScope: beforeScope,
                after: mutation.document,
                selection: updatedSelection
            ) else {
                return
            }
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = mutation.document
            editorSession.selection = updatedSelection
        }
        registerTextUndo(
            from: before,
            changedBlockID: mutation.changedBlockID,
            actionName: String(localized: "Edit Text")
        )
    }

    private func makeEditorSnapshot(selection: OutlineTextEditorSelection) -> OutlineEditorSnapshot {
        OutlineEditorSnapshot(
            textDocument: document.textDocument,
            collapsedIDs: collapsedIDs,
            searchRevealState: searchSession.revealState,
            editorScope: normalizedEditorScope,
            selection: selection
        )
    }

    private func pasteText(
        selectedRange: NSRange,
        from pasteboard: NSPasteboard
    ) -> Bool {
        let plainString = pasteboard.string(forType: .string)
        let structuredString = pasteboard.string(forType: .robocOutlineStructuredText)
        guard plainString != nil || structuredString != nil else {
            return false
        }

        if selectedRange.length > 0 {
            let segments = projection.textSelectionSegments(forUTF16Range: selectedRange, preserving: editorSelection)
            guard !segments.isEmpty else {
                return false
            }

            if segments.allSatisfy(\.isWholeRow),
               pasteStructuredText(structuredString, replacing: segments) {
                return true
            }

            return plainString.map { pastePlainText($0, selectedRange: selectedRange) } ?? false
        }

        guard let target = projection.resolvedLocation(atUTF16Location: selectedRange.location) else {
            return false
        }

        if let segments = emptyBodyRowReplacementSegments(for: target.blockID) {
            if pasteStructuredText(structuredString, replacing: segments) {
                return true
            }

            return plainString.map { pastePlainText($0, selectedRange: selectedRange) } ?? false
        }

        if pasteStructuredText(structuredString, after: target.blockID) {
            return true
        }

        return plainString.map { pastePlainText($0, selectedRange: selectedRange) } ?? false
    }

    private func pasteStructuredText(
        _ structuredString: String?,
        replacing segments: [OutlineTextSelectionSegment]
    ) -> Bool {
        if let structuredString,
           pasteStructuredMarkdown(structuredString, replacing: segments) {
            return true
        }

        return false
    }

    private func pasteStructuredText(
        _ structuredString: String?,
        after targetID: OutlineBlockID
    ) -> Bool {
        if let structuredString,
           pasteStructuredMarkdown(structuredString, after: targetID) {
            return true
        }

        return false
    }

    private func pastePlainText(_ string: String, selectedRange: NSRange) -> Bool {
        let before = editorSnapshot
        let beforeScope = resolvedEditorScope
        guard let result = OutlineTextPlainPasteCommand.pastePlainText(
            string,
            into: document.textDocument,
            visibleRows: visibleRows,
            collapsedIDs: effectiveCollapsedIDs,
            projection: projection,
            selectedRange: selectedRange
        ) else {
            return false
        }
        let nextDocument = expandingHeadings(
            in: result.document,
            ids: result.revealIDs
        )
        let resultSelection = OutlineTextEditorSelection(cursor: result.selection, segments: [])
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: nextDocument,
            selection: resultSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = nextDocument
            collapsedIDs.subtract(result.revealIDs)
            restoreSelection(resultSelection)
        }
        registerUndo(from: before, actionName: String(localized: "Paste Text"))
        return true
    }

    private func pasteStructuredMarkdown(
        _ string: String,
        replacing segments: [OutlineTextSelectionSegment]
    ) -> Bool {
        editorSession.selection = OutlineTextEditorSelection(cursor: nil, segments: segments)
        let before = editorSnapshot
        let beforeScope = resolvedEditorScope
        guard let result = OutlineTextPasteCommand.pasteStructuredMarkdown(
            string,
            into: document.textDocument,
            replacing: segments,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }
        let nextDocument = expandingHeadings(
            in: result.document,
            ids: result.revealIDs
        )
        let resultSelection = OutlineTextEditorSelection(cursor: result.selection, segments: [])
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: nextDocument,
            selection: resultSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = nextDocument
            collapsedIDs.subtract(result.revealIDs)
            restoreSelection(resultSelection)
        }
        registerUndo(from: before, actionName: String(localized: "Paste Rows"))
        return true
    }

    private func pasteStructuredMarkdown(
        _ string: String,
        after targetID: OutlineBlockID
    ) -> Bool {
        let before = editorSnapshot
        let beforeScope = resolvedEditorScope
        guard let result = OutlineTextPasteCommand.pasteStructuredMarkdown(
            string,
            into: document.textDocument,
            after: targetID
        ) else {
            return false
        }
        let nextDocument = expandingHeadings(
            in: result.document,
            ids: result.revealIDs
        )
        let resultSelection = OutlineTextEditorSelection(cursor: result.selection, segments: [])
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: nextDocument,
            selection: resultSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = nextDocument
            collapsedIDs.subtract(result.revealIDs)
            restoreSelection(resultSelection)
        }
        registerUndo(from: before, actionName: String(localized: "Paste Rows"))
        return true
    }

    private func emptyBodyRowReplacementSegments(
        for blockID: OutlineBlockID
    ) -> [OutlineTextSelectionSegment]? {
        guard let row = visibleRows.first(where: { $0.id == blockID }),
              row.block.kind == .body,
              row.block.text.isEmpty
        else {
            return nil
        }

        return [.wholeRow(blockID)]
    }

    private func copySelection(
        _ segments: [OutlineTextSelectionSegment],
        to pasteboard: NSPasteboard
    ) -> Bool {
        guard let text = OutlineTextSelectionCommand.copyText(
            from: document.textDocument,
            segments: segments,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }

        let structuredText = OutlineTextSelectionCommand.copyStructuredText(
            from: document.textDocument,
            segments: segments,
            collapsedIDs: effectiveCollapsedIDs
        )

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if segments.contains(where: \.isWholeRow), let structuredText {
            pasteboard.setString(structuredText, forType: .robocOutlineStructuredText)
        }
        return true
    }

    private func deleteSelection(
        _ segments: [OutlineTextSelectionSegment],
        actionName: String
    ) -> Bool {
        let before = editorSnapshot
        let beforeScope = resolvedEditorScope
        guard let result = OutlineTextSelectionCommand.deleteSelection(
            in: document.textDocument,
            segments: segments,
            collapsedIDs: effectiveCollapsedIDs
        ) else {
            return false
        }
        let resultSelection = OutlineTextEditorSelection(cursor: result.selection, segments: [])
        guard scopedMutationIsValid(
            beforeScope: beforeScope,
            after: result.document,
            selection: resultSelection
        ) else {
            return false
        }

        performWithoutImplicitUndoRegistration {
            document.textDocument = result.document
            collapsedIDs.subtract(result.deletedIDs)
            restoreSelection(resultSelection)
        }
        registerUndo(from: before, actionName: actionName)
        return true
    }

    private func registerUndo(from before: OutlineEditorSnapshot, actionName: String) {
        reconcileSearchAfterEditing()
        let after = editorSnapshot
        guard before != after else {
            return
        }

        undoCoordinator.registerChange(
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            actionName: actionName,
            apply: applySnapshot
        )
    }

    private func registerTextUndo(
        from before: OutlineEditorSnapshot,
        changedBlockID: OutlineBlockID?,
        actionName: String
    ) {
        reconcileSearchAfterEditing(changedBlockID: changedBlockID)
        let after = editorSnapshot
        guard changedBlockID != nil || before != after else {
            return
        }

        undoCoordinator.registerTextChange(
            undoManager: undoManager,
            undoSnapshot: before,
            redoSnapshot: after,
            changedBlockID: changedBlockID,
            actionName: actionName,
            apply: applySnapshot
        )
    }

    private func applySnapshot(_ snapshot: OutlineEditorSnapshot) {
        contentUndoLogger.info("content.applySnapshot target=\(snapshot.telemetrySummary, privacy: .public)")
        let snapshotModel = OutlineDocumentModel(textDocument: snapshot.textDocument)
        let restoredScope = snapshotModel.normalizedEditorScope(snapshot.editorScope)
        let restoredResolvedScope = snapshotModel.resolvedEditorScope(
            restoredScope,
            collapsedIDs: snapshot.searchRevealState.effectiveCollapsedIDs(snapshot.collapsedIDs)
        )
        let restoredSelection = selection(
            snapshot.selection,
            isContainedIn: restoredResolvedScope,
            document: snapshot.textDocument
        ) ? snapshot.selection : fallbackSelection(in: restoredResolvedScope)

        performWithoutImplicitUndoRegistration {
            document.textDocument = snapshot.textDocument
            collapsedIDs = snapshot.collapsedIDs
            searchSession.changeScope(restoredScope)
            searchSession.revealState = snapshot.searchRevealState
            editorScope = restoredScope
            if let rootHeadingID = restoredScope.rootHeadingID {
                navigatorSelectionIDs = [rootHeadingID]
            } else {
                navigatorSelectionIDs = []
            }
            restoreSelection(restoredSelection)
        }
    }

    private func performWithoutImplicitUndoRegistration(_ body: () -> Void) {
        guard let undoManager, undoManager.isUndoRegistrationEnabled else {
            body()
            return
        }

        undoManager.disableUndoRegistration()
        defer {
            undoManager.enableUndoRegistration()
        }
        body()
    }

    private func expandingHeadings(
        in document: OutlineTextDocument,
        ids headingIDs: Set<OutlineBlockID>
    ) -> OutlineTextDocument {
        var nextDocument = document
        nextDocument.setHeadingCollapsed(false, ids: headingIDs)
        return nextDocument
    }

    private func restoreSelection(cursor: OutlineTextCursor?) {
        restoreSelection(OutlineTextEditorSelection(cursor: cursor, segments: []))
    }

    private func restoreSelection(
        _ selection: OutlineTextEditorSelection,
        scrollBehavior: OutlineTextSelectionScrollBehavior = .revealSelection
    ) {
        editorSession.selection = selection
        selectionScrollBehavior = scrollBehavior
        selectionRestoreRevision += 1
    }

    private func selection(
        for selectedRange: NSRange,
        incrementalChangedBlockID: OutlineBlockID? = nil,
        currentContext: OutlineEditorProjectionContext? = nil,
        in textDocument: OutlineTextDocument
    ) -> OutlineTextEditorSelection {
        let currentContext = currentContext ?? editorProjectionContext
        if selectedRange.length == 0,
           let incrementalChangedBlockID,
           let oldLineIndex = currentContext.projection.lineIndex(
            for: incrementalChangedBlockID
           ),
           currentContext.visibleRows.indices.contains(oldLineIndex.rowIndex) {
            let documentIndex = currentContext.visibleRows[oldLineIndex.rowIndex].index
            if textDocument.blocks.indices.contains(documentIndex),
               textDocument.blocks[documentIndex].id == incrementalChangedBlockID {
                let localUTF16Location = max(
                    0,
                    selectedRange.location - oldLineIndex.textUTF16Range.lowerBound
                )
                return OutlineTextEditorSelection(
                    cursor: OutlineTextCursor(
                        blockID: incrementalChangedBlockID,
                        offset: textDocument.blocks[documentIndex].text.characterOffset(
                            fromUTF16Location: localUTF16Location
                        )
                    ),
                    segments: []
                )
            }
        }

        let nextModel = OutlineDocumentModel(textDocument: textDocument)
        let nextScope = nextModel.normalizedEditorScope(editorScope)
        let nextRows = nextModel.visibleRows(scope: nextScope, collapsedIDs: effectiveCollapsedIDs)
        let nextProjection = OutlineTextViewProjection(visibleRows: nextRows)

        if selectedRange.length > 0 {
            let segments = nextProjection.textSelectionSegments(forUTF16Range: selectedRange)
            if !segments.isEmpty {
                return OutlineTextEditorSelection(cursor: nil, segments: segments)
            }
        }

        guard let location = nextProjection.resolvedLocation(atUTF16Location: selectedRange.location) else {
            return .empty
        }

        return OutlineTextEditorSelection(
            cursor: OutlineTextCursor(blockID: location.blockID, offset: location.offset),
            segments: []
        )
    }

    private func scopedMutationIsValid(
        beforeScope: OutlineResolvedEditorScope,
        after textDocument: OutlineTextDocument,
        selection: OutlineTextEditorSelection
    ) -> Bool {
        guard beforeScope.isHeadingScope else {
            return true
        }

        let afterScope = OutlineDocumentModel(textDocument: textDocument)
            .resolvedEditorScope(beforeScope.scope, collapsedIDs: effectiveCollapsedIDs)
        guard afterScope.rootHeadingID == beforeScope.rootHeadingID,
              afterScope.rootHeadingLevel == beforeScope.rootHeadingLevel
        else {
            return false
        }

        return self.selection(selection, isContainedIn: afterScope, document: textDocument)
    }

    private func selection(
        _ selection: OutlineTextEditorSelection,
        isContainedIn scope: OutlineResolvedEditorScope,
        document: OutlineTextDocument
    ) -> Bool {
        if let cursor = selection.cursor {
            return scope.containsBlock(cursor.blockID, in: document)
        }

        guard !selection.segments.isEmpty else {
            return true
        }

        return selection.segments.allSatisfy { segment in
            scope.containsBlock(segment.blockID, in: document)
        }
    }

    private func selectionPreservingCurrentEditorContext(
        after textDocument: OutlineTextDocument,
        collapsedIDs: Set<OutlineBlockID>
    ) -> OutlineTextEditorSelection {
        let nextModel = OutlineDocumentModel(textDocument: textDocument)
        let nextScope = nextModel.normalizedEditorScope(editorScope)
        let nextResolvedScope = nextModel.resolvedEditorScope(
            nextScope,
            collapsedIDs: searchSession.revealState.effectiveCollapsedIDs(collapsedIDs)
        )
        if selection(editorSelection, isContainedIn: nextResolvedScope, document: textDocument) {
            return editorSelection
        }
        return fallbackSelection(in: nextResolvedScope)
    }

    private func fallbackSelection(in scope: OutlineResolvedEditorScope) -> OutlineTextEditorSelection {
        guard let row = scope.rows.first else {
            return .empty
        }

        return OutlineTextEditorSelection(
            cursor: OutlineTextCursor(blockID: row.id, offset: 0),
            segments: []
        )
    }
}

private extension OutlineTextSelectionSegment {
    var isWholeRow: Bool {
        if case .wholeRow = self {
            return true
        }
        return false
    }
}

private extension OutlineEditorStructuralCommand {
    var usesRowSelectionTarget: Bool {
        switch self {
        case .indent, .outdent:
            return true
        case .splitBlock, .mergeBackward, .mergeForward:
            return false
        }
    }
}
