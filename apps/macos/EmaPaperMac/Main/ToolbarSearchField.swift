import AppKit
import SwiftUI

/// A screen's search field in a toolbar item of its own: AppKit's search field.
///
/// Not `.searchable`: SwiftUI gives every search field of a window the one toolbar identifier
/// `com.apple.SwiftUI.search`, and stops the app when the next screen's field goes in before
/// the last one is out (`NSToolbar` already holds the identifier). Opening a document from the
/// files list did, and so did turning a PDF's Original to its Document pane. An item of the
/// screen's own has an identifier of its own.
struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    /// Raised to put the caret in the field.
    var focusRequests = 0
    /// Return in the field.
    var onSubmit: () -> Void = {}

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        // The clear button changes the text without a text change notification: the action
        // reads it then.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.sendsSearchStringImmediately = true
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderString = prompt
        if context.coordinator.focusRequests != focusRequests {
            context.coordinator.focusRequests = focusRequests
            field.window?.makeFirstResponder(field)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ToolbarSearchField
        var focusRequests: Int

        init(_ parent: ToolbarSearchField) {
            self.parent = parent
            focusRequests = parent.focusRequests
        }

        @objc func changed(_ field: NSSearchField) {
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField {
                changed(field)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }
}
