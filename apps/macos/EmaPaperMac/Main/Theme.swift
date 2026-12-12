import SwiftUI

/// The colour sets of docs/mac.md § Design, *Colour*: the web's neutral grays, each with
/// dark and increased-contrast variants in the asset catalog.
extension Color {
    /// A row under the pointer.
    static let rowHover = Color("RowHover")
    /// A selected row in a list of SwiftUI rows (the system's lists keep their own), and a
    /// pressed one.
    static let rowSelected = Color("RowSelected")
    /// The reader's own message in the Agent.
    static let bubble = Color("Bubble")
    /// A chip: an attachment, the composer's scope, a tag, a parse's state.
    static let chip = Color("Chip")
}

/// A row's hover: the rounded `rowHover` behind it while the pointer is over it
/// (docs/mac.md § Design, *Rows*).
struct RowHover: ViewModifier {
    var isSelected = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.rowSelected : hovering ? Color.rowHover : .clear)
            )
            .onHover { hovering = $0 }
    }
}

extension View {
    func rowHover(selected: Bool = false) -> some View {
        modifier(RowHover(isSelected: selected))
    }
}
