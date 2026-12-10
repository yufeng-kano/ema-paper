import SwiftUI

/// What every row of the thread needs besides its item: the model, the scope and the
/// view's own callbacks (docs/ios-agent.md § The thread).
@MainActor
struct ThreadContext {
    let model: AgentModel
    let scope: AgentScope
    /// A link in an answer: the web, or the library.
    let onLink: (URL) -> Void
    /// A section link's anchor, for the screen behind to scroll to.
    let onSection: (String) -> Void
    /// The reader opened something: the thread stops following.
    let onExpand: () -> Void
    let locale: String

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
}

/// One row of the thread.
struct ThreadRow: View {
    let item: ThreadItem
    let context: ThreadContext

    var body: some View {
        switch item.kind {
        case .user(let message):
            UserMessageView(message: message, context: context)
        case .text(let markdown):
            AnswerView(id: item.id, markdown: markdown, context: context)
        case .memory(let line):
            MemoryLineView(line: line, context: context)
        case .foot(let foot):
            AnswerFoot(foot: foot, context: context)
        case .steps(let steps, let live):
            StepGroupView(key: item.id, steps: steps, live: live, context: context)
        case .subagent(let card):
            SubagentCard(card: card, context: context)
        case .error(let error):
            Label(agentString(ChatThread.turnErrorKey(error, library: context.scope.isLibrary)), systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
                // The worker's own words, for a bug report.
                .accessibilityHint(Text(verbatim: error))
                .help(error)
        case .cancelled:
            Label("agent.stopped", systemImage: "stop.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("agent.working").font(.footnote).foregroundStyle(.secondary)
            }
        case .compacting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("agent.compacting").font(.footnote).foregroundStyle(.secondary)
            }
        case .compact(let compact):
            CompactDivider(id: item.id, compact: compact, context: context)
        }
    }
}

// MARK: The reader's message

/// The reader's message: what went with it above, the bubble, its chips under it, and the
/// row of Copy, Edit and the versions pager (docs/ios-agent.md § Editing a sent message).
private struct UserMessageView: View {
    let message: UserMessage
    let context: ThreadContext
    @State private var hovering = false
    @State private var copied = false
    @FocusState private var editing: Bool

    private var model: AgentModel { context.model }
    private var isEditing: Bool { model.editingMessageID == message.messageID }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(message.attachments, id: \.key) { file in
                if file.image {
                    AttachedImage(model: model, messageID: message.messageID, index: file.index, name: file.name)
                } else {
                    Label(file.name, systemImage: "doc").font(.footnote)
                }
            }
            if let quote = message.quote {
                Label { Text(verbatim: quote).lineLimit(1) } icon: { Image(systemName: "arrowshape.turn.up.left") }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !message.picked.isEmpty {
                Text(pickedLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if isEditing {
                editor
            } else {
                bubble
            }
            if !isEditing, message.selection != nil || !message.sections.isEmpty {
                FlowChips {
                    if let selection = message.selection {
                        ContextChip(symbol: "text.quote", text: selection)
                    }
                    ForEach(message.sections, id: \.self) { heading in
                        ContextChip(symbol: "number", text: String(localized: "agent.context.section \(heading)"))
                    }
                }
            }
            if !isEditing && !context.isLive {
                controls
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
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let command = message.command {
                    Text(verbatim: "/\(command)")
                        .font(.body.monospaced())
                        .foregroundStyle(.tint)
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.fill.secondary, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    /// The bubble as an editor in place: the text, then Cancel and Save.
    private var editor: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("agent.edit.placeholder", text: Bindable(model).editText, axis: .vertical)
                .focused($editing)
                .lineLimit(1...10)
                .padding(10)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 14))
                #if targetEnvironment(macCatalyst)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    Task { await model.saveEdit(message, locale: context.locale) }
                    return .handled
                }
                .onKeyPress(.escape) {
                    model.cancelEdit()
                    return .handled
                }
                #endif
            if let error = model.editError {
                Text(verbatim: error).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button("action.cancel") { model.cancelEdit() }
                    .buttonStyle(.bordered)
                Button("action.save") {
                    Task { await model.saveEdit(message, locale: context.locale) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSaveEdit(message))
            }
            .controlSize(.small)
        }
        .onAppear { editing = true }
    }

    /// Copy and Edit at the right, the pager at the left when there are versions: on hover
    /// on the Mac, always on a touch screen.
    private var controls: some View {
        HStack(spacing: 14) {
            if let versions = model.versions(ofTurn: message.turnID), versions.count > 1,
               let index = versions.firstIndex(of: message.turnID) {
                HStack(spacing: 6) {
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
                UIPasteboard.general.string = message.command.map { "/\($0) \(message.text)" } ?? message.text
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            Button("agent.message.edit", systemImage: "pencil") { model.beginEdit(message) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.footnote)
        .foregroundStyle(.secondary)
        #if targetEnvironment(macCatalyst)
        .opacity(hovering ? 1 : 0)
        #endif
    }
}

/// An image attached to a stored message, asked for by its block's index.
private struct AttachedImage: View {
    let model: AgentModel
    let messageID: Int
    let index: Int
    let name: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(Text(verbatim: name))
            } else {
                Label(name, systemImage: "photo").font(.footnote)
            }
        }
        .task {
            image = await model.attachedImage(messageID: messageID, index: index).flatMap(UIImage.init(data:))
        }
    }
}

/// A chip of what a message carries: a glyph and one line of text.
struct ContextChip: View {
    let symbol: String
    let text: String
    var tint: Color = .secondary
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(verbatim: text).lineLimit(1).truncationMode(.tail)
            if let onRemove {
                Button("agent.context.remove", systemImage: "xmark.circle.fill", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .font(.footnote)
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.fill.tertiary, in: Capsule())
        .help(text)
    }
}

/// Chips that wrap onto as many lines as they need.
struct FlowChips<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        FlowLayout(spacing: 6) { content }
    }
}

/// Lays its subviews out in rows, each row as wide as fits.
struct FlowLayout: Layout {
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

// MARK: Answers

/// An answer's markdown, drawn by the reader page as tall as its text (docs/ios-agent.md §
/// The thread, *Answers*).
private struct AnswerView: View {
    let id: String
    let markdown: String
    let context: ThreadContext
    @State private var height: CGFloat

    init(id: String, markdown: String, context: ThreadContext) {
        self.id = id
        self.markdown = markdown
        self.context = context
        _height = State(initialValue: id.contains("-live-") ? 24 : context.model.heights[id] ?? 24)
    }

    var body: some View {
        ReaderView(
            markdown: Self.prepared(markdown, scope: context.scope),
            mode: .message,
            onHeight: {
                height = max($0, 1)
                // A live row's id is reused by the next round: only a stored one is kept.
                if !id.contains("-live-") {
                    context.model.heights[id] = height
                }
            },
            onLink: open
        )
        .frame(height: height)
    }

    /// The markdown as the page draws it: figures through the app's scheme in a document's
    /// conversation; in a library one a section link reads as its text, with no document to
    /// scroll.
    static func prepared(_ markdown: String, scope: AgentScope) -> String {
        switch scope {
        case .document(let id):
            return ReaderURL.rewrite(markdown, documentID: id)
        case .library:
            return markdown.replacing(/\[([^\]\n]+)\]\((?:doc\.md)?#[^)\s]*\)/) { String($0.1) }
        }
    }

    private func open(_ url: URL) {
        // `#anchor` and `doc.md#anchor` resolve against the page: a section or block link.
        if url.scheme == ReaderURL.scheme, url.host() == "reader", let anchor = url.fragment(percentEncoded: false), !anchor.isEmpty,
           ["/index.html", "/doc.md"].contains(url.path(percentEncoded: false)) {
            if !context.scope.isLibrary {
                context.onSection(anchor)
            }
            return
        }
        context.onLink(url)
    }
}

/// Under a finished answer: Copy and Share, then what the turn used and what it cost.
private struct AnswerFoot: View {
    let foot: ThreadItem.Foot
    let context: ThreadContext
    @State private var copied = false
    @State private var showsInstructions = false
    @State private var showsMemories = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 20) {
                Button("agent.copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = foot.text
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                ShareLink(item: foot.text) {
                    Label("agent.share", systemImage: "square.and.arrow.up")
                }
                if let credits = foot.credits {
                    Text("agent.credits \(credits.formatted(.number.precision(.fractionLength(0...2))))")
                        .font(.footnote)
                        .foregroundStyle(.tint)
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            if let used = foot.used {
                HStack(spacing: 4) {
                    Text("agent.used.label")
                    if used.instructions {
                        Button("agent.used.instructions") { showsInstructions = true }
                            .popover(isPresented: $showsInstructions) {
                                InstructionsCard(instructions: context.model.chatSettings?.instructions)
                                    .presentationCompactAdaptation(.popover)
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
                            MemoriesCard(ids: used.memoryIDs, memories: context.model.memories)
                                .presentationCompactAdaptation(.popover)
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
        }
    }
}

private struct InstructionsCard: View {
    let instructions: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("agent.used.instructions.title").font(.headline)
            if let instructions, !instructions.isEmpty {
                ScrollView { Text(verbatim: instructions).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 260)
            } else {
                Text("agent.used.instructions.none").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .padding()
        .frame(width: 300)
    }
}

/// The memories a turn loaded, by id; one deleted since says so.
private struct MemoriesCard: View {
    let ids: [Int]
    let memories: [ChatMemory]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("agent.used.memories.title").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ids, id: \.self) { id in
                        if let memory = memories?.first(where: { $0.id == id }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: agentString("agent.memory.kind.\(memory.kind)")).font(.caption).foregroundStyle(.secondary)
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
        .font(.footnote)
        .padding()
        .frame(width: 300)
    }
}

/// A `memory` call: a quiet line under the answer with View and the action its memory's
/// state offers (docs/ios-agent.md § The thread, *Memory lines*).
private struct MemoryLineView: View {
    let line: MemoryLine
    let context: ThreadContext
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

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "brain")
            Text(verbatim: sentence).lineLimit(2)
            if let row {
                Button("agent.memory.view") { viewing = true }
                    .popover(isPresented: $viewing) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: agentString("agent.memory.kind.\(row.kind)")).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: row.text)
                            if row.pinned {
                                Label("agent.memory.pinned", systemImage: "pin").font(.caption)
                            }
                        }
                        .font(.footnote)
                        .padding()
                        .frame(width: 280, alignment: .leading)
                        .presentationCompactAdaptation(.popover)
                    }
            }
            if let action {
                Button(action) { Task { await context.model.act(on: line) } }
                    .disabled(context.model.memoryPending.contains(line.toolUseID))
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .buttonStyle(.borderless)
    }
}

/// A compaction done: a hairline, *Conversation compacted* and the focus, View summary and
/// what it cost.
private struct CompactDivider: View {
    let id: String
    let compact: ThreadItem.Compact
    let context: ThreadContext
    @State private var height: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                line
                Text("agent.compacted").font(.footnote.weight(.medium))
                if let focus = compact.focus {
                    Text(verbatim: focus).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                line
            }
            HStack(spacing: 16) {
                Button(context.isOpen(id) ? LocalizedStringKey("agent.summary.hide") : LocalizedStringKey("agent.summary.view")) { context.toggle(id) }
                if let credits = compact.credits {
                    Text("agent.credits \(credits.formatted(.number.precision(.fractionLength(0...2))))").foregroundStyle(.tint)
                }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
            if context.isOpen(id) {
                ReaderView(markdown: AnswerView.prepared(compact.summary, scope: context.scope), mode: .message, onHeight: { height = max($0, 1) }, onLink: context.onLink)
                    .frame(height: height)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var line: some View {
        Rectangle().fill(.separator).frame(height: 1)
    }
}

// MARK: Steps

/// The run of steps between two texts: one line counted by kind with a chevron, or the
/// step in flight while live; open, its steps.
private struct StepGroupView: View {
    let key: String
    let steps: [StepItem]
    let live: Bool
    let context: ThreadContext

    private var open: Bool { live || context.isOpen(key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                context.toggle(key)
            } label: {
                HStack(spacing: 6) {
                    if live {
                        ProgressView().controlSize(.mini)
                    }
                    Text(verbatim: context.labels.groupLabel(steps, live: live))
                        .lineLimit(1)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(open ? LocalizedStringKey("agent.expanded") : LocalizedStringKey("agent.collapsed")))
            if open {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(steps) { step in
                        StepItemView(step: step, context: context)
                    }
                }
                .padding(.leading, 6)
            }
        }
    }
}

/// One step of a group or a subagent card.
struct StepItemView: View {
    let step: StepItem
    let context: ThreadContext

    var body: some View {
        switch step {
        case .note(let key, let text):
            NoteRow(key: key, text: text, context: context)
        case .skill(_, let name):
            HStack(spacing: 6) {
                Image(systemName: StepLabels.symbol(.skill)).frame(width: 16)
                Text(verbatim: agentString("agent.step.skill"))
                Text(verbatim: name).font(.footnote.monospaced()).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").foregroundStyle(.tint)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        case .tool(let tool):
            ToolStepRow(tool: tool, context: context)
        }
    }
}

private struct NoteRow: View {
    let key: String
    let text: String
    let context: ThreadContext

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                context.toggle(key)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb").frame(width: 16)
                    Text("agent.thought")
                    Text(verbatim: text).lineLimit(1).foregroundStyle(.tertiary)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if context.isOpen(key) {
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

/// A tool call's line — glyph, verb, mono target, detail, `+N`, its mark — and, opened, its
/// detail: a shell step's command and output, a write's diff card.
private struct ToolStepRow: View {
    let tool: ToolStep
    let context: ThreadContext

    private var model: AgentModel { context.model }
    private var cardState: CardState? { tool.card.flatMap { model.cardStates[$0.toolUseID] } }
    private var hasDetail: Bool { tool.command != nil || tool.card != nil || !(tool.output ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    if hasDetail {
                        context.toggle(tool.key)
                    }
                } label: {
                    line
                }
                .buttonStyle(.plain)
                // A library step's Undo, once the turn has ended.
                if let record = tool.library, context.scope.isLibrary {
                    if model.undone.contains(tool.id) {
                        Text("agent.undone").font(.footnote).foregroundStyle(.secondary)
                    } else if model.undoErrors[tool.id] == nil {
                        Button("action.undo") { Task { await model.undo(toolID: tool.id, step: record) } }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                            .disabled(context.isLive || model.undoPending.contains(tool.id))
                    }
                }
            }
            if let error = model.undoErrors[tool.id] {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
            }
            if context.isOpen(tool.key) {
                detail
            }
        }
    }

    private var line: some View {
        let labels = context.labels
        let target = labels.target(tool.step)
        let after = labels.detail(tool.step)
        return HStack(spacing: 6) {
            Image(systemName: StepLabels.symbol(tool.step.kind)).frame(width: 16)
            Text(verbatim: labels.verb(tool.step)).layoutPriority(1)
            if !target.text.isEmpty {
                Text(verbatim: target.text)
                    .font(target.own ? .footnote : .footnote.monospaced())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !after.isEmpty {
                Text(verbatim: after).foregroundStyle(.tertiary).lineLimit(1)
            }
            if let added = tool.added, added > 0 {
                Text(verbatim: "+\(added)").font(.caption2.monospaced()).foregroundStyle(.tint)
            }
            Spacer(minLength: 4)
            if cardState?.reverted == true {
                Text("agent.reverted").font(.caption2)
            } else {
                switch tool.status {
                case .pending: ProgressView().controlSize(.mini)
                case .ok: Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel(Text("agent.step.ok"))
                case .error: Image(systemName: "xmark").foregroundStyle(.red).accessibilityLabel(Text("agent.step.failed"))
                case .none: EmptyView()
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var detail: some View {
        if let card = tool.card {
            DiffCard(card: card, context: context)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let command = tool.command {
                    HStack(alignment: .top) {
                        Text(verbatim: command)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("agent.step.copy_command", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = command
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                    }
                }
                let output = tool.output ?? ""
                ScrollView {
                    Text(verbatim: output.isEmpty ? String(localized: "agent.step.no_output") : output)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: output.count < 400)
            }
            .padding(10)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// A write's diff: removed lines on a red wash, added on the accent's, each wrapped to its
/// own height; then *Applied* and Revert, or *Reverted* and Apply again.
private struct DiffCard: View {
    let card: EditCard
    let context: ThreadContext

    private var model: AgentModel { context.model }
    private var state: CardState { model.cardStates[card.toolUseID] ?? CardState() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line.text.isEmpty ? " " : line.text)
                            .font(.caption.monospaced())
                            .foregroundStyle(line.kind == .hunk ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1)
                            .background(wash(line.kind))
                    }
                }
                .textSelection(.enabled)
            }
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: card.lines.count < 16)
            Divider()
            HStack(spacing: 8) {
                Text(verbatim: footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                // The revisions route is a document's: the library's card has none.
                if !context.scope.isLibrary, state.target(for: card) != nil {
                    Text(state.reverted ? LocalizedStringKey("agent.reverted") : LocalizedStringKey("agent.applied")).font(.caption).foregroundStyle(.secondary)
                    Button(state.reverted ? LocalizedStringKey("agent.apply_again") : LocalizedStringKey("agent.revert")) {
                        Task { await model.toggle(card) }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(context.isLive || state.pending)
                }
            }
            .padding(8)
            if let error = model.cardError {
                Text(verbatim: error).font(.caption).foregroundStyle(.red).padding([.horizontal, .bottom], 8)
            }
        }
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// The file the card changed, named as the step names it.
    private var footer: String {
        context.labels.ownFile(card.path) ?? Steps.basename(card.path)
    }

    private func wash(_ kind: Steps.DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color.accentColor.opacity(0.14)
        case .removed: Color.red.opacity(0.12)
        case .context, .hunk: .clear
        }
    }
}

/// A `subagent` call: its name, task, steps, time and state; opened, its own steps and its
/// report (docs/ios-agent.md § The thread, *Subagent cards*).
private struct SubagentCard: View {
    let card: SubagentView
    let context: ThreadContext

    private var key: String { "subagent-\(card.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                context.toggle(key)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if card.status == .running {
                            ProgressView().controlSize(.mini)
                        }
                        Text(verbatim: card.name).font(.footnote.monospaced().weight(.medium)).foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Image(systemName: context.isOpen(key) ? "chevron.down" : "chevron.right").font(.caption2)
                    }
                    if !card.task.isEmpty {
                        Text(verbatim: card.task).font(.footnote).lineLimit(2).foregroundStyle(.primary)
                    }
                    status
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if context.isOpen(key) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(card.steps) { step in
                        StepItemView(step: step, context: context)
                    }
                }
                if let report = card.report, !report.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("agent.subagent.report").font(.caption).foregroundStyle(.secondary)
                        Text((try? AttributedString(markdown: report, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(report))
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    private var stepCount: Int {
        card.toolCalls ?? card.steps.filter { if case .tool = $0 { true } else { false } }.count
    }

    @ViewBuilder private var status: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            HStack(spacing: 6) {
                Text(stepCount == 1 ? String(localized: "agent.subagent.steps.one") : String(localized: "agent.subagent.steps \(stepCount)"))
                if let elapsed = elapsed(at: timeline.date) {
                    Text(verbatim: "·")
                    Text(verbatim: StepLabels.duration(milliseconds: elapsed))
                }
                Text(verbatim: "·")
                Text(verbatim: state)
                    .lineLimit(1)
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private func elapsed(at now: Date) -> Int? {
        if let stored = card.elapsedMilliseconds {
            return stored
        }
        guard card.status == .running, let start = context.model.subagentStarts[card.id] else { return nil }
        return Int(now.timeIntervalSince(start) * 1000)
    }

    private var state: String {
        switch card.status {
        case .running: context.labels.inFlight(card.steps)
        case .ok: String(localized: "agent.subagent.reported")
        case .error: String(localized: "agent.subagent.failed")
        case .none: String(localized: "agent.subagent.interrupted")
        }
    }
}
