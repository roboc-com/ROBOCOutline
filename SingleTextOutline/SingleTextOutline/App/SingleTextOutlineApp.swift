import AppKit
import OSLog
import SwiftUI

private let outlineCommandLogger = Logger(
    subsystem: "com.roboc.apple.RobocOutline",
    category: "Undo"
)

@main
struct SingleTextOutlineApp: App {
    @NSApplicationDelegateAdaptor(OutlineWorkspaceApplicationDelegate.self) private var applicationDelegate
    @StateObject private var fontSettings = OutlineEditorFontSettings()

    var body: some Scene {
        WindowGroup(for: UUID.self) { $windowID in
            OutlineWorkspaceWindowRoot(windowID: windowID)
                .environmentObject(fontSettings)
                .frame(minWidth: 560, minHeight: 420)
        }
        .commands {
            OutlineWorkspaceCommands()
            OutlineEditorCommands()
            OutlineEditorFontCommands(settings: fontSettings)
        }
    }
}

@MainActor
final class OutlineEditorFontSettings: NSObject, ObservableObject {
    static let fontNameDefaultsKey = "EditorFontName"
    static let fontSizeDefaultsKey = "EditorFontSize"

    @Published private(set) var fontName: String
    @Published private(set) var fontSize: CGFloat

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        fontName = defaults.string(forKey: Self.fontNameDefaultsKey)
            ?? OutlineEditorFont.preferredFontName
        let storedSize = defaults.double(forKey: Self.fontSizeDefaultsKey)
        fontSize = storedSize > 0 ? storedSize : NSFont.systemFontSize
        super.init()
    }

    var font: NSFont {
        OutlineEditorFont.font(named: fontName, size: fontSize)
    }

    func showFontPanel() {
        let fontManager = NSFontManager.shared
        fontManager.target = self
        fontManager.action = #selector(changeFont(_:))
        fontManager.setSelectedFont(font, isMultiple: false)
        fontManager.orderFrontFontPanel(nil)
    }

    func apply(_ font: NSFont) {
        fontName = font.fontName
        fontSize = font.pointSize
        defaults.set(fontName, forKey: Self.fontNameDefaultsKey)
        defaults.set(Double(fontSize), forKey: Self.fontSizeDefaultsKey)
    }

    @objc private func changeFont(_ sender: NSFontManager) {
        let convertedFont = sender.convert(font)
        apply(convertedFont)
        sender.setSelectedFont(convertedFont, isMultiple: false)
    }
}

struct OutlineEditorUndoActions {
    var undo: () -> Void
    var redo: () -> Void
    var canUndo: () -> Bool
    var canRedo: () -> Bool
}

struct OutlineEditorFoldActions {
    var toggle: () -> Void
    var canToggle: () -> Bool
}

struct OutlineEditorRowKindActions {
    var toggleHeading: () -> Void
    var canToggleHeading: () -> Bool
}

struct OutlineEditorIndentActions {
    var indent: () -> Void
    var outdent: () -> Void
    var canIndent: () -> Bool
    var canOutdent: () -> Bool
}

struct OutlineSearchActions {
    var focus: () -> Void
}

struct OutlineSearchActionsKey: FocusedValueKey {
    typealias Value = OutlineSearchActions
}

struct OutlineEditorUndoActionsKey: FocusedValueKey {
    typealias Value = OutlineEditorUndoActions
}

struct OutlineEditorFoldActionsKey: FocusedValueKey {
    typealias Value = OutlineEditorFoldActions
}

struct OutlineEditorRowKindActionsKey: FocusedValueKey {
    typealias Value = OutlineEditorRowKindActions
}

struct OutlineEditorIndentActionsKey: FocusedValueKey {
    typealias Value = OutlineEditorIndentActions
}

extension FocusedValues {
    var outlineSearchActions: OutlineSearchActions? {
        get { self[OutlineSearchActionsKey.self] }
        set { self[OutlineSearchActionsKey.self] = newValue }
    }

    var outlineEditorUndoActions: OutlineEditorUndoActions? {
        get { self[OutlineEditorUndoActionsKey.self] }
        set { self[OutlineEditorUndoActionsKey.self] = newValue }
    }

    var outlineEditorFoldActions: OutlineEditorFoldActions? {
        get { self[OutlineEditorFoldActionsKey.self] }
        set { self[OutlineEditorFoldActionsKey.self] = newValue }
    }

    var outlineEditorRowKindActions: OutlineEditorRowKindActions? {
        get { self[OutlineEditorRowKindActionsKey.self] }
        set { self[OutlineEditorRowKindActionsKey.self] = newValue }
    }

    var outlineEditorIndentActions: OutlineEditorIndentActions? {
        get { self[OutlineEditorIndentActionsKey.self] }
        set { self[OutlineEditorIndentActionsKey.self] = newValue }
    }
}

private struct OutlineEditorCommands: Commands {
    @FocusedValue(\.outlineEditorUndoActions) private var undoActions
    @FocusedValue(\.outlineEditorFoldActions) private var foldActions
    @FocusedValue(\.outlineEditorRowKindActions) private var rowKindActions
    @FocusedValue(\.outlineEditorIndentActions) private var indentActions
    @FocusedValue(\.outlineSearchActions) private var searchActions

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                let canUndo = undoActions?.canUndo() ?? false
                outlineCommandLogger.info("menu.undo invoked canUndo=\(canUndo, privacy: .public)")
                undoActions?.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!(undoActions?.canUndo() ?? false))

            Button("Redo") {
                let canRedo = undoActions?.canRedo() ?? false
                outlineCommandLogger.info("menu.redo invoked canRedo=\(canRedo, privacy: .public)")
                undoActions?.redo()
            }
            .keyboardShortcut("Z", modifiers: [.command, .shift])
            .disabled(!(undoActions?.canRedo() ?? false))
        }

        CommandMenu("Search") {
            Button("Search") {
                searchActions?.focus()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(searchActions == nil || (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true)
        }

        CommandMenu("Outline") {
            Button("Toggle Heading") {
                rowKindActions?.toggleHeading()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!(rowKindActions?.canToggleHeading() ?? false))

            Button("Indent") {
                indentActions?.indent()
            }
            .keyboardShortcut(.tab, modifiers: [])
            .disabled(!(indentActions?.canIndent() ?? false))

            Button("Outdent") {
                indentActions?.outdent()
            }
            .keyboardShortcut(.tab, modifiers: .shift)
            .disabled(!(indentActions?.canOutdent() ?? false))

            Button("Toggle Fold") {
                foldActions?.toggle()
            }
            .keyboardShortcut(.return, modifiers: .control)
            .disabled(!(foldActions?.canToggle() ?? false))
        }
    }
}

private struct OutlineEditorFontCommands: Commands {
    @ObservedObject var settings: OutlineEditorFontSettings

    var body: some Commands {
        CommandGroup(replacing: .textFormatting) {
            Menu("Font") {
                Button("Show Fonts") {
                    settings.showFontPanel()
                }
                .keyboardShortcut("t", modifiers: .command)
            }
        }
    }
}
