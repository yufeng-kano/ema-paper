import SwiftUI
import UIKit

/// The menu bar (docs/mac.md § The Mac shell): the standard menus, with the app's items
/// sent to the focused window's router. On an iPad they are the keyboard's shortcuts and
/// iPadOS's menu bar.
struct AppCommands: Commands {
    @FocusedValue(\.commandRouter) private var router

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item("files.new_document", .newDocument, "n")
            item("files.new_folder", .newFolder, "n", [.option, .command])
            item("menu.upload", .upload, "o")
            item("menu.new_chat", .newChat, "n", [.shift, .command])
        }
        // Cut, Copy, Paste and Select All go to the first responder as the system's do: a
        // text field, a text view, the reader. Only when nothing there takes them do Copy,
        // Paste and Select All reach the library's rows.
        CommandGroup(replacing: .pasteboard) {
            Button("menu.cut") { _ = Self.sendToResponder(#selector(UIResponderStandardEditActions.cut(_:))) }
                .keyboardShortcut("x")
            Button("menu.copy") { edit(#selector(UIResponderStandardEditActions.copy(_:)), else: .copy) }
                .keyboardShortcut("c")
            Button("menu.paste") { edit(#selector(UIResponderStandardEditActions.paste(_:)), else: .paste) }
                .keyboardShortcut("v")
            Button("menu.select_all") { edit(#selector(UIResponderStandardEditActions.selectAll(_:)), else: .selectAll) }
                .keyboardShortcut("a")
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            item("menu.find", .find, "f")
            // Rename is a focused list's bare Return, not a key equivalent here: a menu's
            // Return would take the key from every text field.
            item("action.rename", .rename)
            item("files.duplicate", .duplicate, "d")
            item("action.trash", .moveToTrash, .delete)
            item("files.move_here", .moveHere, "v", [.option, .command])
        }
        CommandGroup(before: .toolbar) {
            item("document.pane.document", .showDocument, "1")
            item("document.pane.notes", .showNotes, "2")
            item("document.pane.original", .showOriginal, "3")
            Divider()
            item("menu.show_outline", .showOutline, "o", [.control, .command])
            item("menu.show_agent", .showAgent, "a", [.option, .command])
            Divider()
            item("menu.refresh", .refresh, "r")
            Divider()
        }
        CommandMenu("menu.go") {
            item("menu.enclosing_folder", .enclosingFolder, .upArrow)
            item("menu.open", .open, .downArrow)
            Divider()
            item("menu.back", .back, "[")
            item("menu.forward", .forward, "]")
        }
        CommandGroup(replacing: .appSettings) {
            item("menu.settings", .settings, ",")
        }
    }

    private func item(_ title: LocalizedStringKey, _ command: AppCommand, _ key: KeyEquivalent? = nil, _ modifiers: EventModifiers = .command) -> some View {
        Button(title) { router?.perform(command) }
            .disabled(!(router?.canPerform(command) ?? false))
            .modifier(Shortcut(key: key, modifiers: modifiers))
    }

    /// An edit action for the first responder, else the router's command.
    private func edit(_ action: Selector, else command: AppCommand) {
        if !Self.sendToResponder(action) {
            router?.perform(command)
        }
    }

    /// Sends a standard edit action up the responder chain from the first responder; false
    /// when no responder there can perform it.
    @MainActor static func sendToResponder(_ action: Selector) -> Bool {
        UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil)
    }
}

/// A keyboard shortcut when there is one.
private struct Shortcut: ViewModifier {
    let key: KeyEquivalent?
    let modifiers: EventModifiers

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: modifiers)
        } else {
            content
        }
    }
}
