import AppKit
import SwiftUI

/// What every row of the thread needs besides its item: the model, the scope and the
/// thread's own callbacks (docs/ios-agent.md § The thread).
@MainActor
struct AgentThreadContext {
    let model: AgentModel
    /// The reader opened something: the thread stops following.
    let onExpand: () -> Void
    let locale: String
    /// Runs what goes to a model once the reader agreed to the AI notice.
    let afterConsent: (@escaping () -> Void) -> Void
    /// *Add to Notes*, on a document whose notes exist; nil elsewhere (docs/mac.md § Windows
    /// and menus, *The Agent*).
    let addToNotes: ((String) -> Void)?

    var scope: AgentScope { model.scope }
    var labels: StepLabels { StepLabels(library: scope.isLibrary) }
    var isLive: Bool { model.liveTurnID != nil }

    func isOpen(_ key: String) -> Bool { model.expanded.contains(key) }

    func toggle(_ key: String) {
        if model.expanded.contains(key) {
            model.expanded.remove(key)
        } else {
            model.expanded.insert(key)
            onExpand()
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The thread: the record and the stream as rows, following a live turn while it is at its
/// end (docs/ios-agent.md § Following a live turn), or the empty state on the draft. The
/// rows stand on the column's white with no boxes around the text (docs/mac.md § Design,
/// *Reading and conversation columns*).
struct AgentThreadView: View {
    let model: AgentModel
    /// Bumped by a send and by opening a conversation: go to the end and follow again.
    let followRequest: Int
    let locale: String
    let afterConsent: (@escaping () -> Void) -> Void
    let addToNotes: ((String) -> Void)?
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        let thread = model.thread
        let context = AgentThreadContext(model: model, onExpand: { following = false }, locale: locale, afterConsent: afterConsent, addToNotes: addToNotes)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(thread.items.enumerated()), id: \.element.id) { index, item in
                    // A turn starts at the reader's message: the room is before it, and its
                    // answer follows close under it, past the row its hover controls keep.
                    let previous = index > 0 ? thread.items[index - 1] : nil
                    let gap: CGFloat = if previous == nil {
                        0
                    } else if case .user = item.kind {
                        32
                    } else if case .user = previous?.kind {
                        0
                    } else {
                        16
                    }
                    AgentThreadRow(item: item, context: context)
                        // What the agent no longer sees, above the latest compaction.
                        .opacity(index < thread.dimBefore ? 0.5 : 1)
                        .padding(.top, gap)
                }
                if !thread.items.isEmpty {
                    // Read, not a mark: the secondary colour, as the steps' details.
                    Text("agent.disclaimer")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // A wheel or a drag stops the following at once; it resumes at the end.
        .onScrollPhaseChange { _, phase, context in
            if phase == .interacting || phase == .tracking {
                following = false
            } else if phase == .idle {
                let geometry = context.geometry
                following = geometry.visibleRect.maxY >= geometry.contentSize.height - 32
            }
        }
        // What arrives keeps the last line in view while following.
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
            if following {
                position.scrollTo(edge: .bottom)
            }
        }
        .onChange(of: followRequest) {
            following = true
            position.scrollTo(edge: .bottom)
        }
        .overlay {
            if thread.items.isEmpty && !model.isLoading {
                if model.loadFailed {
                    ContentUnavailableView {
                        Label("error.title", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("action.retry") { Task { await model.load() } }
                    }
                } else {
                    // An empty state's title at 17 pt semibold (docs/mac.md § Design, *Type*).
                    VStack(spacing: 6) {
                        Text("agent.empty")
                            .font(.system(size: 17, weight: .semibold))
                        Text(model.scope.isLibrary ? "agent.empty.library" : "agent.empty.document")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(2)
                    }
                    .padding(24)
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// One row of the thread.
struct AgentThreadRow: View {
    let item: ThreadItem
    let context: AgentThreadContext

    var body: some View {
        switch item.kind {
        case .user(let message):
            AgentUserMessage(message: message, context: context)
        case .text(let markdown):
            // The text is selectable, and a right-click on it opens the system's text menu: this
            // one opens only off the text. The foot's buttons are the answer's actions.
            AgentAnswerView(markdown: markdown, library: context.scope.isLibrary)
                .contextMenu {
                    if let addToNotes = context.addToNotes {
                        Button("agent.add_to_notes") { addToNotes(markdown) }
                    }
                    Button("agent.copy") { context.copy(markdown) }
                }
        case .memory(let line):
            AgentMemoryLine(line: line, context: context)
        case .foot(let foot):
            AgentAnswerFoot(foot: foot, context: context)
        case .steps(let steps, let live):
            AgentStepGroup(key: item.id, steps: steps, live: live, context: context)
        case .subagent(let card):
            AgentSubagentCard(card: card, context: context)
        case .error(let error):
            // Clear but quiet: the glyph alone in red, the words in the text's colour.
            Label {
                Text(verbatim: agentString(ChatThread.turnErrorKey(error, library: context.scope.isLibrary)))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .font(.system(size: 12))
            // The worker's own words, for a bug report.
            .help(error)
            .accessibilityHint(Text(verbatim: error))
        case .cancelled:
            Label("agent.stopped", systemImage: "stop.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("agent.working").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .compacting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("agent.compacting").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .compact(let compact):
            AgentCompactDivider(id: item.id, compact: compact, context: context)
        }
    }
}

// MARK: The reader's message

/// The reader's message: what went with it above, the text in a neutral `Bubble` at the right,
/// its chips under it, and on hover Copy, Edit and the versions pager; while it is edited, the
/// editor in the bubble's place, with the command and the chips still shown (docs/mac.md
/// § Windows and menus, *The Agent*; docs/ios-agent.md § Editing a sent message).
private struct AgentUserMessage: View {
    let message: UserMessage
    let context: AgentThreadContext
    @State private var hovering = false
    @State private var copied = false

    private var model: AgentModel { context.model }
    private var isEditing: Bool { model.editingMessageID == message.messageID }
    private var copyText: String { message.command.map { "/\($0) \(message.text)" } ?? message.text }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            ForEach(message.attachments, id: \.key) { file in
                if file.image {
                    AgentAttachedImage(model: model, messageID: message.messageID, index: file.index, name: file.name)
                } else {
                    Label { Text(verbatim: file.name) } icon: { Image(systemName: "doc") }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if let quote = message.quote {
                Label { Text(verbatim: quote).lineLimit(1) } icon: { Image(systemName: "arrowshape.turn.up.left") }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if !message.picked.isEmpty {
                Text(verbatim: pickedLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if isEditing {
                // The room the hover controls keep under a sent message, which an edit has none
                // of: what follows stays apart from Cancel and Save.
                AgentMessageEditor(message: message, context: context)
                    .padding(.bottom, 16)
            } else {
                bubble
                AgentSentChips(message: message)
                // Shown on hover, right under the bubble: its row is the room between the
                // message and its answer. The row stays while a turn runs, with nothing in it,
                // so the answer starts as far under the message as it will once the turn ends.
                controls
                    .opacity(hovering && !context.isLive ? 1 : 0)
                    .disabled(context.isLive)
                    .accessibilityHidden(context.isLive)
                    .padding(.top, -5)
            }
        }
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { hovering = $0 }
    }

    /// *3 selected: a.pdf, b.pdf, c.pdf*, the first three names and an ellipsis past them.
    private var pickedLine: String {
        let names = message.picked.prefix(3).map { Steps.basename($0) }.joined(separator: String(localized: "agent.list.separator"))
        return String(localized: "agent.context.sent_selection \(message.picked.count) \(message.picked.count > 3 ? names + "…" : names)")
    }

    @ViewBuilder private var bubble: some View {
        if !message.text.isEmpty || message.command != nil {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let command = message.command {
                    Text(verbatim: "/\(command)")
                        .font(.system(size: 13).monospaced())
                        .fontWeight(.medium)
                }
                // The system's line height, as the composer's field and the editor have it (a
                // text field takes no line spacing): Edit moves no line.
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(.system(size: 13))
                }
            }
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Color.bubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contextMenu {
                Button("agent.message.copy") { context.copy(copyText) }
                if !context.isLive {
                    Button("agent.message.edit") { model.beginEdit(message) }
                }
            }
        }
    }

    /// Copy and Edit at the right as small bare icons, the pager at the left when there are
    /// versions.
    private var controls: some View {
        HStack(spacing: 2) {
            if let versions = model.versions(ofTurn: message.turnID), versions.count > 1,
               let index = versions.firstIndex(of: message.turnID) {
                HStack(spacing: 4) {
                    Button("agent.version.previous", systemImage: "chevron.left") {
                        Task { await model.showVersion(versions[index - 1]) }
                    }
                    .disabled(index == 0)
                    Text("agent.version \(index + 1) \(versions.count)")
                        .monospacedDigit()
                    Button("agent.version.next", systemImage: "chevron.right") {
                        Task { await model.showVersion(versions[index + 1]) }
                    }
                    .disabled(index == versions.count - 1)
                }
            }
            Spacer(minLength: 0)
            Button("agent.message.copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                context.copy(copyText)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .help(Text("agent.message.copy"))
            Button("agent.message.edit", systemImage: "pencil") { model.beginEdit(message) }
                .help(Text("agent.message.edit"))
        }
        .buttonStyle(AgentIconButtonStyle(size: 18, symbolSize: 11))
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

/// What went with a sent message, as the composer's chips showed it, without their remove
/// controls: under the bubble, and under the editor while the message is edited, as it is
/// sent again as stored.
private struct AgentSentChips: View {
    let message: UserMessage

    var body: some View {
        if message.selection != nil || !message.sections.isEmpty {
            AgentFlow(spacing: 5) {
                if let selection = message.selection {
                    AgentChip(symbol: "text.quote", text: selection)
                }
                ForEach(message.sections, id: \.self) { heading in
                    AgentChip(symbol: "number", text: String(localized: "agent.context.section \(heading)"))
                }
            }
        }
    }
}

/// The bubble as an editor in place: its command, which is not edited, and the text, on the
/// bubble's surface and set as the bubble sets them; the chips the message carried; then
/// Cancel and Save. Return saves, ⇧Return breaks the line, Esc cancels; a Return that
/// confirms an input method's composition only confirms it, as in the composer.
private struct AgentMessageEditor: View {
    let message: UserMessage
    let context: AgentThreadContext
    @FocusState private var focused: Bool
    /// The text with an input method's composition in it, while one is open: the binding holds
    /// the composition only once it is confirmed, and the field is sized from this.
    @State private var composed: String?

    private var model: AgentModel { context.model }

    var body: some View {
        // The message's own spacing, so the chips stay where they stood under the bubble.
        VStack(alignment: .trailing, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let command = message.command {
                    Text(verbatim: "/\(command)")
                        .font(.system(size: 13).monospaced())
                        .fontWeight(.medium)
                }
                // As wide as its text, as the bubble's text is: the text drawn clear sizes the
                // field, so the editor starts where the bubble started and widens as the text
                // grows, a composition with it, up to the column. Empty, the placeholder sizes it.
                AgentFieldFit {
                    Group {
                        if let text = composed ?? (model.editText.isEmpty ? nil : model.editText) {
                            Text(verbatim: text)
                        } else {
                            Text("agent.edit.placeholder")
                        }
                    }
                    .font(.system(size: 13))
                    .lineLimit(10)
                    .hidden()
                    TextField("agent.edit.placeholder", text: Bindable(model).editText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .lineLimit(1...10)
                        .focused($focused)
                        .onKeyPress(.return, phases: .down) { press in
                            // The field editor of the window the key went to holds the composition.
                            let composing = (NSApp.currentEvent?.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
                            if composing || press.modifiers.contains(.shift) {
                                return .ignored
                            }
                            save()
                            return .handled
                        }
                        .onExitCommand { model.cancelEdit() }
                }
                // The field editor posts each change of a composition, before it marks the
                // composition's range, so the range is read after. The editor is this field's
                // when its text, the composition taken out, is the text the binding holds: any
                // other field's change, in this window or another, leaves the width as it is.
                .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { note in
                    guard focused, let editor = note.object as? NSTextView, editor.isFieldEditor else { return }
                    Task { @MainActor in
                        let marked = editor.markedRange()
                        guard editor.hasMarkedText(), marked.location != NSNotFound, NSMaxRange(marked) <= (editor.string as NSString).length else {
                            // A composition confirmed or taken back: the binding holds the text.
                            if editor.string == model.editText {
                                composed = nil
                            }
                            return
                        }
                        let committed = (editor.string as NSString).replacingCharacters(in: marked, with: "")
                        if committed == model.editText {
                            composed = editor.string
                        }
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Color.bubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            AgentSentChips(message: message)
            if let error = model.editError {
                Text(verbatim: error).font(.system(size: 11)).foregroundStyle(.red)
            }
            HStack {
                Button("action.cancel") { model.cancelEdit() }
                Button("action.save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSaveEdit(message))
            }
            .controlSize(.small)
        }
        .onAppear { focused = true }
    }

    /// The saved text runs a new turn: it waits for the AI notice as a send does.
    private func save() {
        guard model.canSaveEdit(message) else { return }
        context.afterConsent {
            Task { await model.saveEdit(message, locale: context.locale) }
        }
    }
}

/// The message editor's field as wide as its text: the first subview, the text drawn clear,
/// takes the width it wraps at, as the bubble's text does; the field, the second, gets that
/// width and room for the caret past it, never past the width offered, so it wraps where the
/// bubble wraps, and the pair is as tall as the field.
private struct AgentFieldFit: Layout {
    /// The caret's room past the text's end, inside the bubble's inset.
    private let caret: CGFloat = 4

    private func fieldWidth(_ text: CGSize, _ proposal: ProposedViewSize) -> CGFloat {
        min(text.width + caret, proposal.width ?? .infinity)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth(text, proposal), height: nil))
        return CGSize(width: text.width, height: field.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(text))
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: fieldWidth(text, proposal), height: bounds.height))
    }

    /// The text's baseline, which the command before it stands on.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard let text = subviews.first else { return nil }
        return bounds.minY + text.dimensions(in: ProposedViewSize(width: proposal.width, height: nil))[guide]
    }
}

/// An image attached to a stored message, asked for by its block's index.
private struct AgentAttachedImage: View {
    let model: AgentModel
    let messageID: Int
    let index: Int
    let name: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(Text(verbatim: name))
            } else {
                Label { Text(verbatim: name) } icon: { Image(systemName: "photo") }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            image = await model.attachedImage(messageID: messageID, index: index).flatMap(NSImage.init(data:))
        }
    }
}

/// A chip of what a message carries, on the `Chip` fill: a glyph and one line of text, with
/// a remove control in the composer. Without its text, the glyph alone, the text in its help.
struct AgentChip: View {
    let symbol: String
    let text: String
    var tint: Color = .secondary
    var showsText = true
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                // Alone, the glyph reads as its text would.
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityHidden(showsText)
            if showsText {
                Text(verbatim: text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let onRemove {
                Button("agent.context.remove", systemImage: "xmark", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(Color.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(text)
    }
}

/// Lays its subviews out in rows, each as wide as fits: the chips.
struct AgentFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: Under an answer

/// Under a finished answer, small and in the secondary colour: Copy, *Add to Notes* where the
/// document has notes, and Share as bare icons, the turn's credits, then what it used.
private struct AgentAnswerFoot: View {
    let foot: ThreadItem.Foot
    let context: AgentThreadContext
    @State private var copied = false
    @State private var showsInstructions = false
    @State private var showsMemories = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Button("agent.copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    context.copy(foot.text)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .help(Text("agent.copy"))
                if let addToNotes = context.addToNotes {
                    Button("agent.add_to_notes", systemImage: "note.text.badge.plus") { addToNotes(foot.text) }
                        .help(Text("agent.add_to_notes"))
                }
                ShareLink(item: foot.text) {
                    Label("agent.share", systemImage: "square.and.arrow.up")
                }
                .help(Text("agent.share"))
                if let credits = foot.credits {
                    Text("agent.credits \(credits.formatted(.number.precision(.fractionLength(0...2))))")
                        .monospacedDigit()
                        .padding(.leading, 6)
                }
            }
            // The icons' squares stand out past the text's edge, so their glyphs line up with it.
            .padding(.leading, -5)
            .buttonStyle(AgentIconButtonStyle(size: 22, symbolSize: 11))
            if let used = foot.used {
                // The links keep their words whole; a narrow column wraps the line between them.
                AgentFlow(spacing: 4) {
                    Text("agent.used.label")
                    if used.instructions {
                        Button("agent.used.instructions") { showsInstructions = true }
                            .popover(isPresented: $showsInstructions) {
                                AgentInstructionsCard(instructions: context.model.chatSettings?.instructions)
                            }
                    }
                    if used.instructions && !used.memoryIDs.isEmpty {
                        Text(verbatim: "·")
                    }
                    if !used.memoryIDs.isEmpty {
                        Button(used.memoryIDs.count == 1 ? String(localized: "agent.used.memories.one") : String(localized: "agent.used.memories \(used.memoryIDs.count)")) {
                            showsMemories = true
                        }
                        .popover(isPresented: $showsMemories) {
                            AgentMemoriesCard(ids: used.memoryIDs, memories: context.model.memories)
                        }
                    }
                }
                .buttonStyle(AgentLinkButtonStyle())
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

private struct AgentInstructionsCard: View {
    let instructions: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("agent.used.instructions.title").font(.system(size: 13, weight: .semibold))
            if let instructions, !instructions.isEmpty {
                ScrollView {
                    Text(verbatim: instructions)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
            } else {
                Text("agent.used.instructions.none").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(14)
        .frame(width: 300)
    }
}

/// The memories a turn loaded, by id; one deleted since says so.
private struct AgentMemoriesCard: View {
    let ids: [Int]
    let memories: [ChatMemory]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("agent.used.memories.title").font(.system(size: 13, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ids, id: \.self) { id in
                        if let memory = memories?.first(where: { $0.id == id }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: agentString("agent.memory.kind.\(memory.kind)")).font(.system(size: 11)).foregroundStyle(.secondary)
                                Text(verbatim: memory.text)
                            }
                        } else if memories != nil {
                            Text("agent.memory.deleted_since").foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .font(.system(size: 12))
        .padding(14)
        .frame(width: 300)
    }
}

/// A `memory` call: a quiet line under the answer with View and the action its memory's
/// state offers (docs/ios-agent.md § The thread, *Memory lines*).
private struct AgentMemoryLine: View {
    let line: MemoryLine
    let context: AgentThreadContext
    @State private var viewing = false

    private var state: ChatThread.MemoryLineState {
        ChatThread.memoryLineState(line, memories: context.model.memories, undoneHere: context.model.memoryUndone.contains(line.toolUseID))
    }

    private var kind: String { agentString("agent.memory.kind.\(line.memory.kind)") }
    private var noun: String { agentString("agent.memory.noun.\(line.memory.kind)") }

    private var sentence: String {
        switch state {
        case .unsaved: String(localized: "agent.memory.unsaved \(noun)")
        case .reverted: String(localized: "agent.memory.reverted \(noun)")
        case .restored: String(localized: "agent.memory.restored \(noun)")
        case .removed: String(localized: "agent.memory.gone \(kind) \(line.memory.text)")
        default: agentString("agent.memory.\(line.action.rawValue) %@ %@", kind, line.memory.text)
        }
    }

    private var action: LocalizedStringKey? {
        switch state {
        case .saved, .forgotten: "agent.memory.undo"
        case .updated: line.previous == nil ? nil : "agent.memory.undo"
        case .unsaved, .removed: "agent.memory.save_again"
        case .reverted: "agent.memory.apply_again"
        case .restored: "agent.memory.remove_again"
        case .loading, .elsewhere, .changed: nil
        }
    }

    private var row: ChatMemory? {
        switch state {
        case .saved(let row), .elsewhere(let row), .updated(let row), .reverted(let row), .restored(let row): row
        case .changed(let row): row
        default: nil
        }
    }

    /// The sentence in the secondary colour; View and the action are links in the accent,
    /// as the diff card's Revert is.
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                Image(systemName: "brain")
                Text(verbatim: sentence).lineLimit(2)
            }
            .foregroundStyle(.secondary)
            if let row {
                Button("agent.memory.view") { viewing = true }
                    .fixedSize()
                    .popover(isPresented: $viewing) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: agentString("agent.memory.kind.\(row.kind)")).font(.system(size: 11)).foregroundStyle(.secondary)
                            Text(verbatim: row.text).textSelection(.enabled)
                            if row.pinned {
                                Label("agent.memory.pinned", systemImage: "pin").font(.system(size: 11))
                            }
                        }
                        .font(.system(size: 12))
                        .padding(14)
                        .frame(width: 280, alignment: .leading)
                    }
            }
            if let action {
                Button(action) { Task { await context.model.act(on: line) } }
                    .disabled(context.model.memoryPending.contains(line.toolUseID))
                    .fixedSize()
            }
        }
        .font(.system(size: 11))
        .buttonStyle(AgentLinkButtonStyle())
    }
}

/// A compaction done: a hairline, *Conversation compacted* and the focus, View summary and
/// what it cost.
private struct AgentCompactDivider: View {
    let id: String
    let compact: ThreadItem.Compact
    let context: AgentThreadContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                line
                Text("agent.compacted").font(.system(size: 11, weight: .medium))
                if let focus = compact.focus {
                    Text(verbatim: focus).font(.system(size: 11)).lineLimit(1)
                }
                line
            }
            HStack(spacing: 14) {
                Button(context.isOpen(id) ? LocalizedStringKey("agent.summary.hide") : LocalizedStringKey("agent.summary.view")) { context.toggle(id) }
                    .buttonStyle(AgentLinkButtonStyle())
                if let credits = compact.credits {
                    Text("agent.credits \(credits.formatted(.number.precision(.fractionLength(0...2))))").monospacedDigit()
                }
            }
            .font(.system(size: 11))
            if context.isOpen(id) {
                AgentAnswerView(markdown: compact.summary, library: context.scope.isLibrary)
                    .foregroundStyle(.primary)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var line: some View {
        Rectangle().fill(.separator).frame(height: 1)
    }
}
