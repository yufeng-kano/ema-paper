import SwiftUI

/// The find bar over a PDF: the field, the counter, Previous, Next and Done
/// (docs/ios-originals.md § The PDF view, *Find*).
struct FindBar: View {
    @Bindable var find: PDFFind
    let focusRequest: Int
    let compact: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("originals.find.field", text: $find.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                // Return steps on, ⇧Return back; the keyboard's own Search key steps on.
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) {
                        find.previous()
                    } else {
                        find.next()
                    }
                    return .handled
                }
                .onSubmit { find.next() }
                .frame(minWidth: compact ? 60 : 160)
            counter
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Button("originals.find.previous", systemImage: "chevron.up") { find.previous() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!find.state.canStep)
            Button("originals.find.next", systemImage: "chevron.down") { find.next() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!find.state.canStep)
            Button("action.done") { find.close() }
                // Escape closes the bar, wherever focus is in the pane, and not the document.
                .keyboardShortcut(.cancelAction)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: compact ? .infinity : 440)
        .onAppear { focused = true }
        .onChange(of: focusRequest) { focused = true }
    }

    @ViewBuilder private var counter: some View {
        switch find.state.counter {
        case .idle: EmptyView()
        case .searching: Text("originals.find.searching")
        case .position(let index, let total): Text("originals.find.position \(index) \(total)")
        case .noResults: Text("originals.find.none")
        case .noText: Text("originals.find.no_text")
        }
    }
}

/// The page indicator, *3 / 14*, which turns into the page field when pressed
/// (docs/ios-originals.md § The PDF view, *The page indicator*).
struct PageIndicator: View {
    let current: Int
    let total: Int
    @Binding var isEditing: Bool
    /// The 1-based page to go to.
    let go: (Int) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if isEditing {
                HStack(spacing: 6) {
                    Text("originals.page.field.label")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(text: $text, prompt: Text(verbatim: String(current))) {
                        Text("originals.page.field \(total)")
                    }
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .frame(width: CGFloat(String(total).count) * 11 + 18)
                    .focused($focused)
                    .onSubmit(commit)
                    .onKeyPress(.escape) {
                        cancel()
                        return .handled
                    }
                    .onAppear { focused = true }
                    Text(verbatim: "/ \(total)")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            } else {
                Button {
                    text = ""
                    isEditing = true
                } label: {
                    Text(verbatim: "\(current) / \(total)").monospacedDigit()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("originals.page.indicator \(current) \(total)"))
                .accessibilityHint(Text("originals.page.hint"))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(Capsule().fill(Color(uiColor: .systemBackground)))
        .overlay(Capsule().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5))
        // Leaving the field commits, as Return does.
        .onChange(of: focused) {
            if !focused, isEditing {
                commit()
            }
        }
        .toolbar {
            if isEditing {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("action.done", action: commit)
                }
            }
        }
    }

    private func commit() {
        guard isEditing else { return }
        isEditing = false
        if let target = PageEntry.target(text, current: current, total: total) {
            go(target)
        }
    }

    private func cancel() {
        isEditing = false
    }
}

/// The way back to the document after a jump, with ⌘[ (docs/ios-originals.md § The jump
/// from the document).
struct BackPill: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: "arrow.uturn.backward")
                .lineLimit(1)
        }
        .buttonStyle(.glass)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityHint(Text("originals.back.hint"))
    }
}
