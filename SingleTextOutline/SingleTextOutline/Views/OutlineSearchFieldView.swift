import AppKit
import SwiftUI

struct OutlineSearchFieldView: NSViewRepresentable {
    var query: String
    var status: OutlineSearchSession.Status
    var isPresented: Bool
    var focusRequestRevision = 0
    var showsDoneButton = true
    var placeholder = String(localized: "Search Text")
    var onQueryChange: (String) -> Void
    var onSubmit: () -> Void
    var onEndSearch: () -> Void

    func makeNSView(context: Context) -> OutlineSearchControl {
        OutlineSearchControl()
    }

    func updateNSView(_ view: OutlineSearchControl, context: Context) {
        view.doneButton.isHidden = !showsDoneButton
        view.field.placeholderString = placeholder
        view.field.setAccessibilityLabel(placeholder)
        view.onQueryChange = onQueryChange
        view.onSubmit = onSubmit
        view.onEndSearch = onEndSearch
        view.isHidden = !isPresented
        view.update(query: query, status: status)
        if isPresented { view.focusSearch(ifRequested: focusRequestRevision) }
    }
}

/// Native field submission lets the input method consume its confirmation Return first.
final class OutlineSearchControl: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    let button = NSButton(title: String(localized: "Search"), target: nil, action: nil)
    let doneButton = NSButton(title: String(localized: "Done"), target: nil, action: nil)
    let message = NSTextField(labelWithString: "")
    var onQueryChange: (String) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    var onEndSearch: () -> Void = {}
    private var appliedFocusRequestRevision = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        field.cell = OutlineSearchFieldCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        // Single-line mode silently rewrites pasted newlines. Constrain the
        // layout instead, retaining the original query for validation.
        field.usesSingleLineMode = false
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.sendsActionOnEndEditing = false
        field.placeholderString = String(localized: "Search Text")
        field.setAccessibilityLabel(String(localized: "Search Text"))
        field.identifier = NSUserInterfaceItemIdentifier("OutlineSearchField")
        field.delegate = self
        field.target = self
        field.action = #selector(submitFromField)
        button.target = self
        button.action = #selector(submitFromButton)
        button.bezelStyle = .rounded
        button.identifier = NSUserInterfaceItemIdentifier("OutlineSearchButton")
        doneButton.target = self
        doneButton.action = #selector(finishSearch)
        doneButton.bezelStyle = .rounded
        doneButton.identifier = NSUserInterfaceItemIdentifier("OutlineSearchDoneButton")
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [field, button, doneButton])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        let stack = NSStackView(views: [row, message])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        doneButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            field.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focusSearch(ifRequested revision: Int) {
        guard appliedFocusRequestRevision != revision,
              let window,
              window.makeFirstResponder(field),
              let editor = field.currentEditor(), window.firstResponder === editor else { return }
        appliedFocusRequestRevision = revision
    }

    func update(query: String, status: OutlineSearchSession.Status) {
        // Never replace active marked text or disturb the field editor's Undo history.
        if field.currentEditor() == nil, !OutlineTextSearch.isLiteralEqual(field.stringValue, query) {
            field.stringValue = query
        }
        button.isEnabled = !query.isEmpty
        switch status {
        case .idle: message.stringValue = ""
        case .notFound: message.stringValue = String(localized: "Not Found")
        case .multilineQuery: message.stringValue = String(localized: "Use a Single-Line Search")
        }
        message.isHidden = message.stringValue.isEmpty
        message.toolTip = message.stringValue
    }

    func controlTextDidChange(_ notification: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        onQueryChange(field.currentEditor()?.string ?? field.stringValue)
    }

    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
    ) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
              !textView.hasMarkedText() else { return false }
        // Clearing through onQueryChange would fold the displayed search result.
        // End the field's edit session without invoking that separate operation.
        finishSearch()
        return true
    }

    @objc private func finishSearch() {
        (field.cell as? OutlineSearchFieldCell)?.clearEditingState()
        field.stringValue = ""
        // End the field editor before hiding its view. Otherwise hiding it
        // during SwiftUI layout can override the body's focus request.
        if let editor = field.currentEditor(), window?.firstResponder === editor {
            window?.makeFirstResponder(nil)
        }
        onEndSearch()
    }

    @objc private func submitFromField() {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        submit()
    }

    @objc private func submitFromButton() {
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            editor.inputContext?.discardMarkedText()
            editor.unmarkText()
        }
        submit()
    }

    private func submit() {
        let query = field.currentEditor()?.string ?? field.stringValue
        guard !query.isEmpty else { return }
        onQueryChange(query)
        onSubmit()
        window?.makeFirstResponder(field)
    }
}

private final class OutlineSearchFieldCell: NSTextFieldCell {
    private let searchEditor = OutlineSearchFieldEditor()

    func clearEditingState() {
        if searchEditor.hasMarkedText() {
            searchEditor.inputContext?.discardMarkedText()
            searchEditor.unmarkText()
        }
        searchEditor.string = ""
        searchEditor.undoManager?.removeAllActions()
    }

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        searchEditor.isFieldEditor = true
        searchEditor.allowsUndo = true
        searchEditor.isRichText = false
        searchEditor.isAutomaticQuoteSubstitutionEnabled = false
        searchEditor.isAutomaticDashSubstitutionEnabled = false
        searchEditor.isAutomaticTextReplacementEnabled = false
        return searchEditor
    }
}

final class OutlineSearchFieldEditor: NSTextView {
    private let searchUndoManager = UndoManager()
    override var undoManager: UndoManager? { searchUndoManager }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        let text = (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
        guard OutlineTextSearch.containsNewline(text) || text.contains("\t") else {
            super.insertText(value, replacementRange: replacementRange)
            return
        }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        setSelectedRange(NSRange(location: range.location + text.utf16.count, length: 0))
        didChangeText()
    }

    // NSTextView's field-editor paste normally turns newlines into spaces.
    // Retain the supplied text so the search can explain why it cannot run.
    override func paste(_ sender: Any?) {
        guard let value = NSPasteboard.general.string(forType: .string) else {
            super.paste(sender)
            return
        }
        insertText(value, replacementRange: selectedRange())
    }
}

@MainActor
enum OutlineSearchUndoRouting {
    static var activeEditor: OutlineSearchFieldEditor? {
        NSApp.keyWindow?.firstResponder as? OutlineSearchFieldEditor
    }
}
