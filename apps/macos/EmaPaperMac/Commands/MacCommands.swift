import SwiftUI

/// The menu bar (docs/mac.md § Windows and menus): the system's menus with the app's items,
/// sent to the focused window. An item that does not apply now is disabled.
struct MacCommands: Commands {
    @FocusedValue(\.windowState) private var state
    @FocusedValue(\.filesCommands) private var files
    @FocusedValue(\.documentCommands) private var document

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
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
            Button("action.trash") { files?.trash?() }
                .keyboardShortcut(.delete)
                .disabled(files?.trash == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("menu.show_agent") { state?.showsAgent.toggle() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(state == nil)
            Divider()
            Button("menu.refresh") { files?.refresh() }
                .keyboardShortcut("r")
                .disabled(files == nil)
        }
        CommandMenu("menu.go") {
            Button("menu.back") { state?.back() }
                .keyboardShortcut("[")
                .disabled(state?.canGoBack != true)
            Button("menu.forward") { state?.forward() }
                .keyboardShortcut("]")
                .disabled(state?.canGoForward != true)
            Button("menu.enclosing_folder") { state?.goUp() }
                .keyboardShortcut(.upArrow)
                .disabled(state == nil)
            Button("menu.open") { files?.open?() }
                .keyboardShortcut(.downArrow)
                .disabled(files?.open == nil)
            Divider()
            Button("trash.title") { state?.go(.trash) }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(state == nil)
        }
    }
}

/// What the menu bar's View items do while a document shows (built with the document).
struct DocumentCommands {
    var find: (() -> Void)?
}

extension FocusedValues {
    @Entry var documentCommands: DocumentCommands?
}
