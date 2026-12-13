import SwiftUI

/// The menu bar (docs/mac.md § Windows and menus): the system's menus with the app's items,
/// sent to the focused window. An item that does not apply now is disabled.
struct MacCommands: Commands {
    /// Nil while the app only hosts its unit tests.
    let app: AppModel?
    @FocusedValue(\.windowState) private var state
    @FocusedValue(\.filesCommands) private var files
    @FocusedValue(\.trashCommands) private var trash
    @FocusedValue(\.documentCommands) private var document
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // The system's New Window, which replacing this group removes: the main window
            // again, after it was closed beside a document's own window.
            Button("menu.new_window") { openWindow(id: "main") }
            Button("files.new_document") { files?.newDocument() }
                .keyboardShortcut("n")
                .disabled(files == nil)
            Button("files.new_folder") { files?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(files == nil)
            Button("menu.upload") { files?.upload() }
                .keyboardShortcut("o")
                .disabled(files == nil)
            Button("menu.new_chat") {
                state?.showsAgent = true
                state?.newChatRequest += 1
            }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(state == nil)
            Button("menu.open_new_window") { files?.openInNewWindow?() }
                .disabled(files?.openInNewWindow == nil)
            let recent = app?.recentInLibrary ?? []
            Menu("menu.open_recent") {
                ForEach(recent) { document in
                    Button(document.name) {
                        Self.openRecent(document.id, in: state) { openWindow(id: "document", value: $0) }
                    }
                }
            }
            .disabled(recent.isEmpty)
        }
        CommandGroup(replacing: .importExport) {
            Button("menu.export_original") { document?.exportOriginal?() }
                .disabled(document?.exportOriginal == nil)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("files.move_here") { files?.moveHere?() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(files?.moveHere == nil)
            Button("files.duplicate") { files?.duplicate?() }
                .keyboardShortcut("d")
                .disabled(files?.duplicate == nil)
            Button("action.rename") { files?.rename?() }
                .disabled(files?.rename == nil)
            // On the Trash, ⌘⌫ puts back and ⌥⌘⌫ deletes for good, as in Finder's Trash.
            if let trash {
                Button("trash.put_back") { if !textTakesKey() { trash.putBack?() } }
                    .keyboardShortcut(.delete)
                    .disabled(trash.putBack == nil)
                Button("trash.delete_now") { if !textTakesKey() { trash.deleteImmediately?() } }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(trash.deleteImmediately == nil)
            } else {
                Button("action.trash") { if !textTakesKey() { files?.trash?() } }
                    .keyboardShortcut(.delete)
                    .disabled(files?.trash == nil)
            }
        }
        // A document's find: the toolbar's field over the text, or PDFKit's over the original.
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("menu.find") { document?.find?() }
                .keyboardShortcut("f")
                .disabled(document?.find == nil)
            Button("menu.find_next") { document?.findNext?() }
                .keyboardShortcut("g")
                .disabled(document?.findNext == nil)
            Button("menu.find_previous") { document?.findPrevious?() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(document?.findPrevious == nil)
        }
        // A document's panes, its outline and the notes beside it.
        CommandGroup(before: .sidebar) {
            Button("document.pane.document") { document?.show(.document) }
                .keyboardShortcut("1")
                .disabled(document?.panes.contains(.document) != true)
            Button("document.pane.notes") { document?.show(.notes) }
                .keyboardShortcut("2")
                .disabled(document?.panes.contains(.notes) != true)
            Button("document.pane.original") { document?.show(.original) }
                .keyboardShortcut("3")
                .disabled(document?.panes.contains(.original) != true)
            Divider()
            Button("menu.show_outline") { document?.showOutline?() }
                .keyboardShortcut("o", modifiers: [.control, .command])
                .disabled(document?.showOutline == nil)
            Toggle("editor.notes.beside", isOn: Binding(get: { document?.notesBeside == true }, set: { _ in document?.toggleNotesBeside() }))
                .keyboardShortcut("n", modifiers: [.control, .command])
                .disabled(document?.notesBeside == nil)
            Divider()
        }
        CommandGroup(after: .sidebar) {
            // A document's own window publishes no window state: its Agent column is the
            // document's to toggle.
            Button("menu.show_agent") {
                if let state {
                    state.showsAgent.toggle()
                } else {
                    document?.toggleAgent()
                }
            }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(state == nil && document == nil)
            Divider()
            // The original's zoom (docs/ios-originals.md § The PDF view, *Zoom*).
            Button("originals.zoom.in") { document?.zoom?(.zoomIn) }
                .keyboardShortcut("+")
                .disabled(document?.zoom == nil)
            Button("originals.zoom.out") { document?.zoom?(.zoomOut) }
                .keyboardShortcut("-")
                .disabled(document?.zoom == nil)
            Button("originals.zoom.actual_size") { document?.zoom?(.actualSize) }
                .keyboardShortcut("0")
                .disabled(document?.zoom == nil)
            Divider()
            Button("menu.refresh") {
                if let files {
                    files.refresh()
                } else {
                    trash?.refresh()
                }
            }
                .keyboardShortcut("r")
                .disabled(files == nil && trash == nil)
        }
        CommandMenu("menu.go") {
            Button("menu.back") { state?.back() }
                .keyboardShortcut("[")
                .disabled(state?.canGoBack != true)
            Button("menu.forward") { state?.forward() }
                .keyboardShortcut("]")
                .disabled(state?.canGoForward != true)
            Button("menu.enclosing_folder") { if !textTakesKey() { state?.goUp() } }
                .keyboardShortcut(.upArrow)
                .disabled(state == nil)
            Button("menu.open") { if !textTakesKey() { files?.open?() } }
                .keyboardShortcut(.downArrow)
                .disabled(files?.open == nil)
            Divider()
            Button("trash.title") { state?.go(.trash) }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(state == nil)
            Button("menu.search_library") { state?.showsSearch = true }
                .keyboardShortcut("k")
                .disabled(state == nil)
        }
    }
}

extension MacCommands {
    /// File › Open Recent (docs/mac.md § Windows and menus, *The menu bar*): the document in the
    /// main window in front, else, with a document's own window in front or none, in a window
    /// of its own.
    static func openRecent(_ documentID: Int, in state: WindowState?, openDocument: (Int) -> Void) {
        if let state {
            state.go(.document(documentID))
        } else {
            openDocument(documentID)
        }
    }
}

extension AppModel {
    /// The documents last opened that the library still holds, the last opened first: File ›
    /// Open Recent and the search palette's empty state (docs/mac.md § Windows and menus,
    /// *The main window*).
    var recentInLibrary: [Library.Document] {
        recentDocuments.compactMap { library?.document($0) }
    }
}

/// Text keeps its keys (docs/ios.md § Keyboard and commands): a menu's key equivalent is
/// matched before a text view's own keys, so ⌘⌫, ⌘↑ and ⌘↓ typed in a field, the Agent's
/// composer or the document go back to that text view, which deletes to the line's start or
/// moves to the text's start or end. True when the text took the key; an item picked from
/// the menu is never taken.
@MainActor
private func textTakesKey() -> Bool {
    guard let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command),
          let text = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
    text.keyDown(with: event)
    return true
}

/// What the menu bar's File, Edit and View items do while a document shows (docs/mac.md
/// § Windows and menus): published by the document's screen in the main window and in a
/// document's own window. An action that does not apply now is nil.
struct DocumentCommands {
    /// The panes the document has, and the one shown.
    var panes: [DocumentPane] = []
    var current: DocumentPane?
    var show: (DocumentPane) -> Void = { _ in }
    /// Show Outline: on *Document*, with two headings or more.
    var showOutline: (() -> Void)?
    /// Whether the notes stand beside the document; nil where the document has no notes.
    var notesBeside: Bool?
    var toggleNotesBeside: () -> Void = {}
    /// Zoom In, Zoom Out and Actual Size, on a PDF or an image in *Original*.
    var zoom: ((OriginalController.ZoomCommand) -> Void)?
    var find: (() -> Void)?
    var findNext: (() -> Void)?
    var findPrevious: (() -> Void)?
    var exportOriginal: (() -> Void)?
    var toggleAgent: () -> Void = {}
}

extension FocusedValues {
    @Entry var documentCommands: DocumentCommands?
}
