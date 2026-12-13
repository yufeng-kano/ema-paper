import AppKit
import SwiftUI

/// A screen's search field in a toolbar item of its own, and the search palette's field:
/// AppKit's search field.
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
    /// Nil leaves the field its natural width.
    var width: CGFloat? = 220
    /// The up arrow (-1) and the down arrow (1), when set; else they move the caret.
    var onMove: ((Int) -> Void)?
    /// Escape, when set; else it clears the field.
    var onCancel: (() -> Void)?

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        // The clear button changes the text without a text change notification: the action
        // reads it then.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.sendsSearchStringImmediately = true
        if let width {
            let constraint = field.widthAnchor.constraint(equalToConstant: width)
            constraint.isActive = true
            context.coordinator.widthConstraint = constraint
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderString = prompt
        if let width {
            context.coordinator.widthConstraint?.constant = width
        }
        if context.coordinator.focusRequests != focusRequests {
            context.coordinator.focusRequests = focusRequests
            field.takeCaret()
        }
    }

    /// The width follows the view: the Files field narrows beside the Agent opened on a
    /// window already up, and widens when it closes. The constraint holds the field at it in
    /// AppKit's layout, and SwiftUI measures the toolbar item again from this size.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: Field, context: Context) -> CGSize? {
        guard let width else { return nil }
        return CGSize(width: width, height: field.intrinsicContentSize.height)
    }

    final class Field: NSSearchField {
        /// The caret goes in once the field is in a window.
        private(set) var wantsCaret = false
        private var hasBeenInWindow = false

        /// Puts the caret in the field on the next turn. A field just made is not in its window
        /// yet, and may not be on the next turn either: the caret goes in when it lands there.
        /// A field out of its window for a while, as a hidden toolbar's, drops the request:
        /// kept, it would take the caret from the reader's typing whenever it came back.
        func takeCaret() {
            if let window {
                Task { window.makeFirstResponder(self) }
            } else if !hasBeenInWindow {
                wantsCaret = true
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            hasBeenInWindow = true
            if wantsCaret {
                wantsCaret = false
                Task { window.makeFirstResponder(self) }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ToolbarSearchField
        var focusRequests: Int
        /// The field's width while one is set.
        var widthConstraint: NSLayoutConstraint?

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
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
            case #selector(NSResponder.moveUp(_:)) where parent.onMove != nil:
                parent.onMove?(-1)
            case #selector(NSResponder.moveDown(_:)) where parent.onMove != nil:
                parent.onMove?(1)
            case #selector(NSResponder.cancelOperation(_:)) where parent.onCancel != nil:
                parent.onCancel?()
            default:
                return false
            }
            return true
        }
    }
}
