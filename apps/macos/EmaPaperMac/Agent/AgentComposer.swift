import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The composer (docs/mac.md § Windows and menus, *The Agent*; docs/ios-agent.md § The
/// composer; docs/web.md § The agent panel): the notice of a send that would be refused and
/// the error line, the command menu over the field, then one rounded field pinned at the
/// column's foot. The field holds the selection, section and attachment chips, the command
/// chip and the draft on top, and in its foot Attach and Commands at the left, the scope
/// chip, the model and effort as a small text menu, the context ring and Send or Stop at the
/// right.
///
/// Return sends, ⌘Return too, ⇧Return starts a new line and ⌘. stops; a Return that
/// confirms an input method's composition only confirms it, and Send waits for it.
struct AgentComposer: View {
    @Bindable var model: AgentModel
    let library: LibraryModel
    /// The panel's request for focus: a new conversation, an ask that waits.
    let focusRequest: Int
    let onSend: () -> Void
    /// The ring card's *Compact now*.
    let onCompact: () -> Void
    @Environment(AppModel.self) private var app
    @State private var focused = false
    /// An input method's composition is open in the field.
    @State private var composing = false
    /// The composer's own request for focus: the Commands control.
    @State private var ownFocusRequest = 0
    @State private var fieldHeight = AgentComposerField.height(lines: AgentComposerField.minLines)
    /// The Commands control opened the menu over a draft that is not a command.
    @State private var menuForced = false
    /// Esc closed it for the command being typed; the next one opens it again.
    @State private var menuDismissed = false
    /// The row Return or Tab picks.
    @State private var active = 0
    @State private var importing = false

    private var menuOpen: Bool {
        focused && model.liveTurnID == nil && model.command == nil && !menuDismissed
            && (menuForced || ComposerRules.commandQuery(model.draft) != nil)
    }

    private var matches: [CommandOption] {
        ComposerRules.matchCommands(model.commandOptions, ComposerRules.commandQuery(model.draft) ?? "")
    }

    /// The command's argument hint while a command is picked, else what the field takes.
    private var placeholder: String {
        if let command = model.command {
            return command.hint.isEmpty ? String(localized: "agent.arguments.placeholder") : command.hint
        }
        return String(localized: "agent.placeholder.commands")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            notices
            if menuOpen {
                AgentCommandMenu(options: matches, active: active, loading: !model.skillsLoaded) { option in
                    pick(option)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                // The chips, the command chip and the text start where the foot's first glyph
                // does. The chips row shows only while there is a selection, a section, an
                // attachment or one on its way.
                if model.selection != nil || !model.sections.isEmpty || !model.attachments.isEmpty || model.attaching > 0 {
                    chips
                        .padding(.horizontal, 6)
                }
                HStack(alignment: .top, spacing: 6) {
                    if let command = model.command {
                        AgentCommandChip(command: command) { model.command = nil }
                            .padding(.top, -2)
                    }
                    field
                }
                .padding(.horizontal, 6)
                foot
            }
            .padding(.horizontal, 6)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            // An edge and no shadow: nothing at rest casts one (web.md § Design system).
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator))
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: (app.me?.limits.attachmentExtensions ?? []).compactMap { UTType(filenameExtension: String($0.dropFirst())) },
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            model.attachFiles(PickedFile.copies(of: urls), me: app.me)
        }
        .onChange(of: menuOpen) { _, open in
            if open {
                active = 0
                Task { await model.loadSkills() }
            }
        }
        .onChange(of: model.draft) { _, draft in
            if ComposerRules.commandQuery(draft) == nil {
                menuDismissed = false
                if !draft.isEmpty {
                    menuForced = false
                }
            }
            active = 0
        }
    }

    // MARK: Above the field

    /// What would refuse a send, said before it is made, with the facts alone and no
    /// purchase; a line the composer says once; the error of the last action.
    @ViewBuilder private var notices: some View {
        if model.creditsBlocked {
            Label("agent.blocked.credits", systemImage: "exclamationmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        } else if model.storageFull {
            Group {
                if let storage = model.storage {
                    Label("agent.blocked.storage \(storage.bytes.formatted(.byteCount(style: .file))) \(storage.quotaBytes.formatted(.byteCount(style: .file)))", systemImage: "externaldrive.badge.exclamationmark")
                } else {
                    Label("agent.blocked.storage.bare", systemImage: "externaldrive.badge.exclamationmark")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
        if let notice = model.notice {
            AgentErrorLine(text: notice) { model.notice = nil }
        }
        if let error = model.error {
            AgentErrorLine(text: error) { model.error = nil }
        }
    }

    // MARK: The chips

    /// The selection, the sections and the attachments, above the text.
    private var chips: some View {
        AgentFlow(spacing: 5) {
            if let selection = model.selection {
                if model.selectionTooLong {
                    AgentChip(symbol: "text.quote", text: String(localized: "agent.context.selection_too_long \(model.me?.limits.selectionMaxChars ?? 0)"), tint: .red) {
                        model.removeSelection()
                    }
                } else {
                    AgentChip(symbol: "text.quote", text: selection) { model.removeSelection() }
                        .accessibilityLabel(Text("agent.selection"))
                }
            }
            ForEach(model.sections) { section in
                AgentChip(symbol: "number", text: String(localized: "agent.context.section \(section.title)")) {
                    model.removeSection(section.id)
                }
            }
            ForEach(model.attachments) { attachment in
                AgentChip(symbol: attachment.kind == "image" ? "photo" : "doc", text: attachment.name) {
                    Task { await model.remove(attachment) }
                }
                // The server is claiming them while a send posts.
                .disabled(model.isSending)
            }
            if model.attaching > 0 {
                ProgressView().controlSize(.small).frame(height: 22)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("agent.context.label"))
    }

    /// The place the message goes with, in the foot: the document, or the open folder with
    /// *All Files* at the top; none until the library is read. It is the one thing that names
    /// where the message goes, which the window may not show (the Trash keeps the last
    /// folder's conversations, and attachments hold the old folder): its name whole, else cut
    /// short down to 64 pt, and its glyph alone only below that (`showsName` false), where a
    /// name cut to a character or two says nothing.
    @ViewBuilder private func scopeChip(showsName: Bool) -> some View {
        let place: (symbol: String, name: String)? = switch model.scope {
        case .document: ("doc.text", String(localized: "agent.context.document"))
        case .library(let folderID):
            if let name = folderID == nil ? String(localized: "agent.files.all") : library.folder(folderID)?.name { ("folder", name) } else { nil }
        }
        if let place {
            if showsName {
                AgentCutShort(floor: 64) {
                    AgentChip(symbol: place.symbol, text: place.name)
                }
            } else {
                AgentChip(symbol: place.symbol, text: place.name, showsText: false)
            }
        }
    }

    // MARK: The field

    private var field: some View {
        AgentComposerField(
            text: $model.draft,
            height: $fieldHeight,
            focused: $focused,
            composing: $composing,
            focusRequest: focusRequest + ownFocusRequest,
            editable: model.liveTurnID == nil,
            onKey: key,
            onPaste: { model.attachFiles($0, me: app.me) }
        )
        .frame(height: fieldHeight)
        .overlay(alignment: .topLeading) {
            if model.draft.isEmpty {
                Text(verbatim: placeholder)
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The keys the field hands over: Return sends or picks, the arrows, Tab and Esc work
    /// the command menu, and Backspace in an empty field removes the command chip.
    private func key(_ key: AgentComposerKey) -> Bool {
        switch key {
        case .send:
            if menuOpen {
                // Only a listed command is picked; a term with none waits, never sent as text.
                if matches.indices.contains(active) {
                    pick(matches[active])
                }
                return true
            }
            onSend()
            return true
        case .up, .down:
            guard menuOpen, !matches.isEmpty else { return false }
            active = (active + (key == .down ? 1 : -1) + matches.count) % matches.count
            return true
        case .tab:
            guard menuOpen, matches.indices.contains(active) else { return false }
            pick(matches[active])
            return true
        case .escape:
            guard menuOpen else { return false }
            menuDismissed = true
            menuForced = false
            return true
        case .deleteOnEmpty:
            guard model.command != nil else { return false }
            model.command = nil
            return true
        }
    }

    private func pick(_ option: CommandOption) {
        menuForced = false
        model.pick(command: option)
        ownFocusRequest += 1
    }

    // MARK: The foot

    /// Attach and Commands at the left, then the scope chip; the model menu, the ring and
    /// Send or Stop at the right. Short of room, as at the default width once the ring shows
    /// its percentage, the model's name is cut short first, down to 56 pt, then the chip's
    /// name, down to 64 pt; then the chip keeps its glyph alone; last, as at the minimum width,
    /// the menu drops the model's name and keeps the effort. So the field never grows past the
    /// column; the icons, the effort, the ring and Send keep their size.
    private var foot: some View {
        HStack(spacing: 0) {
            // The style on these two alone: the ring's card, a popover, would take it too.
            Button("agent.attach", systemImage: "plus") { importing = true }
                .buttonStyle(AgentIconButtonStyle(symbolSize: 14))
                .help(Text("agent.attach"))
                .disabled(app.me == nil)
            // The slash itself, which is what the field takes to open the same menu.
            Button {
                openCommands()
            } label: {
                Label {
                    Text("agent.commands")
                } icon: {
                    Text(verbatim: "/")
                }
            }
            .buttonStyle(AgentIconButtonStyle(symbolSize: 15))
            .help(Text("agent.commands"))
            .accessibilityLabel(Text("agent.commands"))
            .disabled(model.liveTurnID != nil)
            // The steps the chip and the model menu give way in, the first that fits. Each is
            // weighed at its narrowest: a name that can be cut asks for its floor alone.
            ViewThatFits(in: .horizontal) {
                footMiddle(chipName: true, modelName: true)
                footMiddle(chipName: false, modelName: true)
                footMiddle(chipName: false, modelName: false)
            }
            // Only once the conversation holds some context: an empty ring beside a gray
            // Send read as a control turned off, or as work under way.
            if let fill = AgentContextRing.fill(model.conversation), fill > 0 {
                AgentContextRing(model: model, onCompact: onCompact)
            }
            if model.liveTurnID != nil {
                Button {
                    Task { await model.stop() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(nsColor: .textBackgroundColor))
                        .frame(width: 24, height: 24)
                        .background(Color.primary, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 2)
                .help(Text("agent.stop"))
                .accessibilityLabel(Text("agent.stop"))
                .keyboardShortcut(".", modifiers: .command)
            } else {
                // The accent while it can send; a quiet gray on the chip's fill while it cannot,
                // the arrow still legible once the disabled button dims it.
                let ready = model.canSend && !composing
                Button(action: onSend) {
                    Group {
                        if model.isSending {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.up").font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .foregroundStyle(ready ? Color.white : Color(nsColor: .secondaryLabelColor))
                    .frame(width: 24, height: 24)
                    .background(ready ? Color.accentColor : Color.chip, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 2)
                .help(Text("agent.send"))
                .accessibilityLabel(Text("agent.send"))
                .disabled(!model.canSend || composing)
            }
        }
    }

    /// One step of the foot's middle: the scope chip, the room after it, and the model menu.
    /// The chip is offered its room first, past what the model menu needs at least.
    private func footMiddle(chipName: Bool, modelName: Bool) -> some View {
        HStack(spacing: 0) {
            // Read as the context the message goes with, as the chips above the text are.
            scopeChip(showsName: chipName)
                .padding(.leading, 4)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("agent.context.label"))
                .layoutPriority(1)
            Spacer(minLength: 6)
                .layoutPriority(-1)
            if !model.models.isEmpty || model.turnEffort != nil {
                AgentModelPill(model: model, showsName: modelName)
            }
        }
    }

    private func openCommands() {
        guard model.liveTurnID == nil else { return }
        if model.command == nil {
            if model.draft.isEmpty {
                model.draft = "/"
            } else if ComposerRules.commandQuery(model.draft) == nil {
                menuForced = true
            }
            menuDismissed = false
        }
        ownFocusRequest += 1
    }
}

extension AgentModel {
    /// Picked, dropped or pasted files: each is checked against the caps of `GET /api/me`
    /// and uploads at once (docs/web.md § The agent panel, *Attachments*).
    func attachFiles(_ files: [PickedFile], me: Me?) {
        guard let limits = me?.limits else {
            files.forEach { try? FileManager.default.removeItem(at: $0.url) }
            return
        }
        for file in files {
            Task { await attach(file, limits: limits) }
        }
    }
}

/// An error over the composer, clear but quiet as the thread's are: the glyph in red, the
/// words in the text's colour, and a control that dismisses it.
private struct AgentErrorLine: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("action.dismiss", systemImage: "xmark", action: onDismiss)
                .buttonStyle(AgentIconButtonStyle(size: 18, symbolSize: 9))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 6)
    }
}

/// The picked command: its name in mono and its description, with a control that removes it.
private struct AgentCommandChip: View {
    let command: CommandOption
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "/\(command.name)").font(.system(size: 12, weight: .medium).monospaced())
            if !command.description.isEmpty {
                Text(verbatim: command.description).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: 140, alignment: .leading)
            }
            Button("agent.command.remove", systemImage: "xmark", action: onRemove)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(Color.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        // Its own width: the name whole, the description cut short, the field the rest.
        .fixedSize()
        .help(command.description)
    }
}

/// The `/` menu over the field, on a menu's surface: the skills, then the conversation's
/// own; the active row highlighted, a click picks.
private struct AgentCommandMenu: View {
    let options: [CommandOption]
    let active: Int
    let loading: Bool
    let onPick: (CommandOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loading && options.allSatisfy({ $0.group == .builtin }) {
                Text("agent.loading").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 8)
            }
            if options.isEmpty && !loading {
                Text("agent.command.no_match").font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("agent.commands.skills", group: .skill)
                        section("agent.commands.conversation", group: .builtin)
                    }
                    .padding(4)
                }
                .onChange(of: active) { _, row in
                    if options.indices.contains(row) {
                        proxy.scrollTo(options[row].id)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: options.count < 7)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, group: CommandOption.Group) -> some View {
        let rows = options.enumerated().filter { $0.element.group == group }
        if !rows.isEmpty {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
            ForEach(rows, id: \.element.id) { index, option in
                Button {
                    onPick(option)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "/\(option.name)").font(.system(size: 12).monospaced())
                        Text(verbatim: option.description).font(.system(size: 11)).foregroundStyle(index == active ? .primary : .secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        if !option.hint.isEmpty {
                            Text(verbatim: option.hint).font(.system(size: 10).monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(index == active ? Color.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(option.id)
            }
        }
    }
}

/// The model the next turn runs on and the effort it would ask for, as a small plain text
/// menu in the composer's foot (docs/mac.md § Windows and menus, *The Agent*): the offered
/// models, the current one checked and unavailable while a turn runs, then *Effort* with
/// the levels the model takes (docs/web.md § The agent panel, *The model pill*).
private struct AgentModelPill: View {
    let model: AgentModel
    /// False at the foot's last step: the effort alone stands for the menu, and the model's
    /// name is in the menu, the tooltip and the accessibility value.
    let showsName: Bool

    private var modelName: String {
        guard let id = model.modelID else { return String(localized: "agent.model.default") }
        return model.models.first { $0.id == id }?.name ?? id
    }

    var body: some View {
        let value = model.turnEffort.map { Text("agent.model.value \(modelName) \(effortName($0))") } ?? Text(verbatim: modelName)
        Menu {
            ForEach(model.models) { offered in
                Toggle(isOn: Binding(get: { offered.id == model.modelID }, set: { _ in
                    Task { await model.pick(model: offered.id) }
                })) {
                    Text(verbatim: offered.name ?? offered.id)
                    Text(verbatim: offered.id)
                }
                // A conversation cannot move while it answers.
                .disabled(model.liveTurnID != nil)
            }
            if let current = model.turnEffort {
                Divider()
                Menu("agent.effort") {
                    let choices = model.effortChoices
                    ForEach(choices.contains(current) ? choices : choices + [current], id: \.self) { level in
                        Toggle(isOn: Binding(get: { level == current }, set: { _ in
                            // The level ticked is the one turns already ask for: picking it saves
                            // nothing, so a model that takes fewer levels keeps the reader's.
                            if level != current {
                                Task { await model.pick(effort: level) }
                            }
                        })) {
                            Text(verbatim: effortName(level))
                        }
                    }
                }
            }
        } label: {
            // In a narrow column the model's name is cut short, down to 56 pt, where a few
            // letters of it still read; the effort stays whole. With no effort to show, the
            // name stays: the menu needs a word.
            HStack(spacing: 4) {
                if showsName || model.turnEffort == nil {
                    AgentCutShort(floor: 56) {
                        Text(verbatim: modelName)
                            .truncationMode(.tail)
                    }
                }
                // In the secondary colour too: words to read, where the tertiary is for marks,
                // chevrons, hints and a diff's hunk headers (docs/mac.md § Windows and menus,
                // *The Agent*). Where a level is a single character it is named
                // as an effort (`agent.model.effort`), so it is not read as a language;
                // English shows the level alone.
                if let effort = model.turnEffort {
                    Text("agent.model.effort \(effortName(effort))")
                        .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
            .rowHover()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(showsName ? Text("agent.model") : value)
        .accessibilityLabel(Text("agent.model"))
        .accessibilityValue(value)
    }

    /// A level's name from the catalog; one the app does not know shows as the server wrote it.
    private func effortName(_ level: String) -> String {
        switch level {
        case "low": String(localized: "agent.effort.low")
        case "medium": String(localized: "agent.effort.medium")
        case "high": String(localized: "agent.effort.high")
        case "xhigh": String(localized: "agent.effort.xhigh")
        case "max": String(localized: "agent.effort.max")
        default: level
        }
    }
}

/// A name in the composer's foot: whole where there is room, else cut short, but never
/// under `floor` (or under its whole width, when that is less). That least width is also
/// what it asks for as its ideal, so the foot's `ViewThatFits` weighs each step at its
/// narrowest, and the foot's stack reserves it for the name.
private struct AgentCutShort: Layout {
    let floor: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let whole = content.sizeThatFits(.unspecified).width
        let least = min(floor, whole)
        let width = min(whole, max(least, proposal.width ?? least))
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The context ring: a pie filled to `context_tokens / context_window` on a visible track,
/// so it never reads as a spinner; the accent to 70 %, orange to 90 %, red past it, and past
/// 70 % the percentage beside it, the hue's word (docs/mac.md § Design, *Colour*). A click
/// opens its card (docs/ios-agent.md § The model pill and the context ring).
private struct AgentContextRing: View {
    let model: AgentModel
    let onCompact: () -> Void
    @State private var showsCard = false

    /// The fill, 0…1; nil on the draft and while the size is unknown.
    static func fill(_ conversation: Conversation?) -> Double? {
        guard let conversation, let tokens = conversation.contextTokens, let window = conversation.contextWindow, window > 0 else { return nil }
        return min(1, Double(tokens) / Double(window))
    }

    static func label(_ conversation: Conversation?) -> String? {
        guard let conversation, let tokens = conversation.contextTokens, let window = conversation.contextWindow, let fill = fill(conversation) else { return nil }
        let short = IntegerFormatStyle<Int>.number.notation(.compactName)
        return String(localized: "agent.ring.fill \(tokens.formatted(short)) \(window.formatted(short)) \(Int((fill * 100).rounded()))")
    }

    var body: some View {
        let fill = Self.fill(model.conversation)
        let label = Self.label(model.conversation) ?? String(localized: "agent.ring.empty")
        Button {
            showsCard.toggle()
        } label: {
            HStack(spacing: 4) {
                if let fill, fill > 0.7 {
                    Text(fill, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ZStack {
                    Circle().strokeBorder(.secondary, lineWidth: 1)
                    if let fill {
                        // A wedge from twelve o'clock, inside the track.
                        Path { path in
                            let centre = CGPoint(x: 6.5, y: 6.5)
                            path.move(to: centre)
                            path.addArc(center: centre, radius: 4.5, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fill), clockwise: false)
                            path.closeSubpath()
                        }
                        .fill(fill > 0.9 ? Color.red : fill > 0.7 ? Color.orange : Color.accentColor)
                    }
                }
                .frame(width: 13, height: 13)
            }
            .padding(.horizontal, 5.5)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
            .rowHover(selected: showsCard)
        }
        .buttonStyle(.plain)
        // Its own width in the foot, the percentage whole: the frame's minimum alone would let
        // the foot squeeze it under Send.
        .fixedSize(horizontal: true, vertical: false)
        .help(label)
        .accessibilityLabel(Text("agent.ring"))
        .accessibilityValue(Text(verbatim: label))
        .popover(isPresented: $showsCard, arrowEdge: .top) {
            // The card closes first: the AI notice may be asked before it compacts.
            AgentContextCard(model: model) {
                showsCard = false
                onCompact()
            }
        }
    }
}

/// The ring's card: the tokens, the cache's state, the idle compaction switch and Compact now.
private struct AgentContextCard: View {
    let model: AgentModel
    let onCompact: () -> Void

    var body: some View {
        let conversation = model.conversation
        VStack(alignment: .leading, spacing: 10) {
            Text("agent.ring").font(.system(size: 13, weight: .semibold))
            Text(verbatim: AgentContextRing.label(conversation) ?? String(localized: "agent.ring.empty"))
                .font(.system(size: 12))
                .monospacedDigit()
            if let conversation {
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    if let line = cacheLine(conversation, now: timeline.date) {
                        Text(verbatim: line).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Toggle(isOn: Binding(
                get: { model.chatSettings?.idleCompact ?? true },
                set: { on in Task { await model.setIdleCompact(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("agent.ring.idle_compact").font(.system(size: 12))
                    Text("agent.ring.idle_compact.detail").font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(model.chatSettings == nil)
            Button("agent.ring.compact_now", action: onCompact)
            .controlSize(.small)
            .disabled(conversation?.compactable != true || model.liveTurnID != nil || model.isSending)
        }
        .padding(14)
        .frame(width: 280)
    }

    /// *Cache warm · 42 min left*, *Cache expired · …*, or *No cache on this model*.
    private func cacheLine(_ conversation: Conversation, now: Date) -> String? {
        if let warm = conversation.cacheWarmUntil {
            if warm > now {
                let minutes = max(1, Int((warm.timeIntervalSince(now) / 60).rounded(.up)))
                return String(localized: "agent.ring.cache_warm \(minutes)")
            }
            if let credits = conversation.recacheCredits {
                return String(localized: "agent.ring.cache_expired \(credits.formatted(.number.precision(.fractionLength(0...1))))")
            }
            return String(localized: "agent.ring.cache_expired.bare")
        }
        // Null on a conversation that has run: its model keeps no cache.
        return conversation.contextTokens != nil ? String(localized: "agent.ring.cache_none") : nil
    }
}

// MARK: The field itself

/// What the field hands the composer instead of editing with it.
enum AgentComposerKey {
    case send, up, down, tab, escape, deleteOnEmpty
}

/// The draft in an `NSTextView`, two lines tall and growing to eight: its keys go through
/// `doCommandBy`, which an input method's composition never reaches, so a Return that
/// confirms Chinese or Japanese only confirms it.
struct AgentComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    @Binding var composing: Bool
    let focusRequest: Int
    let editable: Bool
    let onKey: (AgentComposerKey) -> Bool
    /// Files or a picture pasted into the field: attached, not typed.
    let onPaste: ([PickedFile]) -> Void

    static let font = NSFont.systemFont(ofSize: 13)
    static let minLines = 2
    static let maxLines = 8

    static func height(lines: Int) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) * CGFloat(lines)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = AgentComposerTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.onFocus = { [weak coordinator = context.coordinator] focused in
            coordinator?.focusChanged(focused)
        }
        textView.onPaste = { [weak coordinator = context.coordinator] files in
            coordinator?.parent.onPaste(files)
        }
        textView.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onKey(.send) ?? false
        }
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text
        textView.setAccessibilityLabel(String(localized: "agent.placeholder"))
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            // The draft was taken or set while an input method composed: the composition goes
            // with what the field held, or confirming it would bring that text back.
            if textView.hasMarkedText() {
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }
            textView.string = text
            context.coordinator.noteComposing(textView)
        }
        textView.isEditable = editable
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            Task { @MainActor in
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            }
        }
        context.coordinator.measure(textView, width: scroll.contentSize.width)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AgentComposerField
        var focusRequest: Int

        init(_ parent: AgentComposerField) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }

        func focusChanged(_ focused: Bool) {
            Task { @MainActor [self] in
                if parent.focused != focused {
                    parent.focused = focused
                }
            }
        }

        /// The height the text needs at `width`, from two lines to eight.
        func measure(_ textView: NSTextView, width: CGFloat) {
            guard width > 0 else { return }
            var string = textView.string
            // A trailing line break opens a line of its own.
            if string.isEmpty || string.hasSuffix("\n") {
                string += " "
            }
            let used = (string as NSString).boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: AgentComposerField.font]
            ).height
            let height = min(max(ceil(used), AgentComposerField.height(lines: AgentComposerField.minLines)), AgentComposerField.height(lines: AgentComposerField.maxLines))
            guard abs(height - parent.height) > 0.5 else { return }
            Task { @MainActor [self] in
                parent.height = height
            }
        }

        /// Whether an input method's composition is open: Send waits for it. Read once the
        /// change is done, as an input method can mark and confirm in one key.
        func noteComposing(_ textView: NSTextView) {
            Task { @MainActor [self] in
                let marked = textView.hasMarkedText()
                if parent.composing != marked {
                    parent.composing = marked
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            noteComposing(textView)
            measure(textView, width: textView.enclosingScrollView?.contentSize.width ?? textView.bounds.width)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    textView.insertText("\n", replacementRange: textView.selectedRange())
                    return true
                }
                return parent.onKey(.send)
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                textView.insertText("\n", replacementRange: textView.selectedRange())
                return true
            case #selector(NSResponder.moveUp(_:)):
                return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)):
                if parent.onKey(.tab) {
                    return true
                }
                textView.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Esc closes the menu, and never opens the text view's completions.
                _ = parent.onKey(.escape)
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                return textView.string.isEmpty && parent.onKey(.deleteOnEmpty)
            default:
                return false
            }
        }
    }
}

/// The field's text view: says when it gains and loses focus, takes ⌘↩, and attaches what a
/// paste carries besides text.
private final class AgentComposerTextView: NSTextView {
    var onFocus: ((Bool) -> Void)?
    var onPaste: (([PickedFile]) -> Void)?
    var onCommandReturn: (() -> Bool)?

    /// ⌘↩ sends as Return does, by the composer's rules. It is the field's key, not the
    /// window's, so it does nothing while the focus is elsewhere; during a composition it is
    /// the input method's.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           !hasMarkedText(), onCommandReturn?() == true {
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onFocus?(true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocus?(false)
        }
        return resigned
    }

    /// Files copied in Finder, or a picture with no text, are attached; text is pasted.
    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onPaste?(PickedFile.copies(of: urls))
            return
        }
        if board.string(forType: .string) == nil, let image = NSImage(pasteboard: board),
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-image.png")
            if (try? png.write(to: file)) != nil {
                onPaste?([PickedFile(url: file, name: "image.png", mediaType: "image/png")])
            }
            return
        }
        super.paste(sender)
    }
}
