import SwiftUI

/// The composer (docs/ios-agent.md § The composer): the notice of a send that would be
/// refused, the command menu over the field, then one rounded glass field holding the
/// context chips, the command chip and the draft, and a foot with Attach, Commands, the
/// model pill, the context ring and Send or Stop. A view of its own, so typing redraws it
/// and not the thread.
struct Composer: View {
    @Bindable var model: AgentModel
    @Binding var source: FileSource?
    var composing: FocusState<Bool>.Binding
    let locale: String
    let onSent: () -> Void
    @Environment(AppModel.self) private var app
    @State private var showsAIConsent = false
    @State private var showsModels = false
    /// The Commands control opened the menu over a draft that is not a command.
    @State private var menuForced = false
    /// Esc closed it for the command being typed; the next one opens it again.
    @State private var menuDismissed = false
    /// The row Return or Tab picks.
    @State private var active = 0

    private var menuOpen: Bool {
        composing.wrappedValue && model.liveTurnID == nil && model.command == nil && !menuDismissed
            && (menuForced || ComposerRules.commandQuery(model.draft) != nil)
    }

    private var matches: [CommandOption] {
        ComposerRules.matchCommands(model.commandOptions, ComposerRules.commandQuery(model.draft) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice
            if menuOpen {
                CommandMenu(options: matches, active: active, loading: !model.skillsLoaded) { option in
                    pick(option)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                chips
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let command = model.command {
                        CommandChip(command: command) { model.command = nil }
                    }
                    field
                }
                foot
            }
            .padding(10)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .sheet(isPresented: $showsAIConsent) { AIConsentSheet() }
        .sheet(isPresented: $showsModels) { ModelSheet(model: model) }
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

    /// What would refuse a send, said before it is made. No purchase: the facts alone.
    @ViewBuilder private var notice: some View {
        if model.creditsBlocked {
            Label("agent.blocked.credits", systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        } else if model.storageFull {
            Group {
                if let storage = model.storage {
                    Label("agent.blocked.storage \(storage.bytes.formatted(.byteCount(style: .file))) \(storage.quotaBytes.formatted(.byteCount(style: .file)))", systemImage: "externaldrive.badge.exclamationmark")
                } else {
                    Label("agent.blocked.storage.bare", systemImage: "externaldrive.badge.exclamationmark")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
        }
        if let notice = model.notice {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: notice)
                Spacer()
                Button("action.dismiss", systemImage: "xmark") { model.notice = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
            .font(.footnote)
            .foregroundStyle(.red)
            .padding(.horizontal, 8)
        }
    }

    // MARK: The chips

    /// The place, then the selection, the sections and the attachments.
    @ViewBuilder private var chips: some View {
        FlowChips {
            switch model.scope {
            case .document:
                ContextChip(symbol: "doc.text", text: String(localized: "agent.context.document"), tint: .secondary.opacity(0.7))
            case .library(let folderID):
                if let name = folderName(folderID) {
                    ContextChip(symbol: "folder", text: name)
                }
            }
            if let selection = model.selection {
                if model.selectionTooLong {
                    ContextChip(symbol: "text.quote", text: String(localized: "agent.context.selection_too_long \(model.me?.limits.selectionMaxChars ?? 0)"), tint: .red) {
                        model.removeSelection()
                    }
                } else {
                    ContextChip(symbol: "text.quote", text: selection) { model.removeSelection() }
                        .accessibilityLabel(Text("agent.selection"))
                }
            }
            ForEach(model.sections) { section in
                ContextChip(symbol: "number", text: String(localized: "agent.context.section \(section.title)")) {
                    model.removeSection(section.id)
                }
            }
            ForEach(model.attachments) { attachment in
                ContextChip(symbol: attachment.kind == "image" ? "photo" : "doc", text: attachment.name) {
                    Task { await model.remove(attachment) }
                }
                .disabled(model.isSending)
            }
            if model.attaching > 0 {
                ProgressView()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("agent.context.label"))
    }

    /// The open folder's name, *All Files* at the top; nil until the library is read.
    private func folderName(_ folderID: Int?) -> String? {
        guard let folderID else { return String(localized: "agent.files.all") }
        return app.library?.library?.folders.first { $0.id == folderID }?.name
    }

    // MARK: The field

    /// The command's argument hint while a command is picked, else what the field takes.
    private var placeholder: String {
        if let command = model.command {
            return command.hint.isEmpty ? String(localized: "agent.arguments.placeholder") : command.hint
        }
        return String(localized: "agent.placeholder.commands")
    }

    private var field: some View {
        TextField(placeholder, text: $model.draft, axis: .vertical)
            .focused(composing)
            .lineLimit(1...6)
            .padding(.horizontal, 6)
            .padding(.top, 4)
            // Hardware keys: the Mac's, and an iPad's keyboard.
            .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
                guard menuOpen, !matches.isEmpty else { return .ignored }
                active = (active + (press.key == .downArrow ? 1 : -1) + matches.count) % matches.count
                return .handled
            }
            .onKeyPress(.tab, phases: .down) { _ in
                guard menuOpen, matches.indices.contains(active) else { return .ignored }
                pick(matches[active])
                return .handled
            }
            .onKeyPress(.escape) {
                guard menuOpen else { return .ignored }
                menuDismissed = true
                menuForced = false
                return .handled
            }
            // Backspace in an empty field removes the command chip.
            .onKeyPress(.delete, phases: .down) { _ in
                guard model.draft.isEmpty, model.command != nil else { return .ignored }
                model.command = nil
                return .handled
            }
            #if targetEnvironment(macCatalyst)
            // Return sends and ⇧Return starts a new line; with the menu open Return picks.
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    return .ignored
                }
                if menuOpen, matches.indices.contains(active) {
                    pick(matches[active])
                } else {
                    send()
                }
                return .handled
            }
            #endif
    }

    private func pick(_ option: CommandOption) {
        menuForced = false
        model.pick(command: option)
        composing.wrappedValue = true
    }

    // MARK: The foot

    private var foot: some View {
        HStack(spacing: 8) {
            Menu {
                FileSourceButtons(source: $source)
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.medium))
                    .frame(width: 36, height: 36)
                    .background(.fill.tertiary, in: Circle())
            }
            .accessibilityLabel(Text("agent.attach"))
            .disabled(app.me == nil)
            Button {
                openCommands()
            } label: {
                Image(systemName: "slash.circle")
                    .font(.body.weight(.medium))
                    .frame(width: 36, height: 36)
                    .background(.fill.tertiary, in: Circle())
            }
            .accessibilityLabel(Text("agent.commands"))
            .disabled(model.liveTurnID != nil)
            if !model.models.isEmpty || model.turnEffort != nil {
                ModelPill(model: model) {
                    composing.wrappedValue = false
                    showsModels = true
                }
            }
            ContextRing(model: model, locale: locale)
            Spacer(minLength: 0)
            if model.liveTurnID != nil {
                Button {
                    Task { await model.stop() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.body)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 36, height: 36)
                        .background(Color(uiColor: .label), in: Circle())
                }
                .accessibilityLabel(Text("agent.stop"))
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button(action: send) {
                    Group {
                        if model.isSending {
                            ProgressView().tint(Color(uiColor: .systemBackground))
                        } else {
                            Image(systemName: "arrow.up").font(.body.weight(.semibold))
                        }
                    }
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .label), in: Circle())
                }
                .accessibilityLabel(Text("agent.send"))
                .disabled(!model.canSend)
                .opacity(model.canSend ? 1 : 0.3)
            }
        }
        .buttonStyle(.plain)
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
        composing.wrappedValue = true
    }

    private func send() {
        guard model.canSend else { return }
        // Nothing goes to a model before the reader agreed to it.
        guard app.hasAIConsent else {
            showsAIConsent = true
            return
        }
        Task {
            if await model.send(locale: locale) {
                onSent()
            }
        }
    }
}

/// The picked command: its name in mono and its description, with a control that removes it.
private struct CommandChip: View {
    let command: CommandOption
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "/\(command.name)").font(.subheadline.monospaced()).foregroundStyle(.tint)
            if !command.description.isEmpty {
                Text(verbatim: command.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button("agent.command.remove", systemImage: "xmark.circle.fill", action: onRemove)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.fill.tertiary, in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(-1)
    }
}

/// The `/` menu over the field: the skills, then the conversation's own.
private struct CommandMenu: View {
    let options: [CommandOption]
    let active: Int
    let loading: Bool
    let onPick: (CommandOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loading && options.allSatisfy({ $0.group == .builtin }) {
                Text("agent.loading").font(.footnote).foregroundStyle(.secondary).padding(10)
            }
            if options.isEmpty && !loading {
                Text("agent.command.no_match").font(.footnote).foregroundStyle(.secondary).padding(10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    section("agent.commands.skills", group: .skill)
                    section("agent.commands.conversation", group: .builtin)
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: options.count < 6)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, group: CommandOption.Group) -> some View {
        let rows = options.enumerated().filter { $0.element.group == group }
        if !rows.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 2)
            ForEach(rows, id: \.element.id) { index, option in
                Button {
                    onPick(option)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "/\(option.name)").font(.subheadline.monospaced())
                        Text(verbatim: option.description).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        if !option.hint.isEmpty {
                            Text(verbatim: option.hint).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(index == active ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The model the next turn runs on and the effort it would ask for, opening the model sheet.
private struct ModelPill: View {
    let model: AgentModel
    let onOpen: () -> Void

    private var modelName: String {
        guard let id = model.modelID else { return String(localized: "agent.model.default") }
        return model.models.first { $0.id == id }?.name ?? id
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 4) {
                Text(verbatim: modelName)
                if let effort = model.turnEffort {
                    Text(verbatim: effortName(effort)).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(.fill.tertiary, in: Capsule())
        }
        .accessibilityLabel(Text("agent.model"))
        .accessibilityValue(model.turnEffort.map { Text("agent.model.value \(modelName) \(effortName($0))") } ?? Text(verbatim: modelName))
    }
}

/// The context ring: filled to `context_tokens / context_window`, opening its card
/// (docs/ios-agent.md § The model pill and the context ring).
private struct ContextRing: View {
    let model: AgentModel
    let locale: String
    @State private var showsCard = false

    private var conversation: Conversation? { model.conversation }

    /// The fill, 0…1; nil on the draft and while the size is unknown.
    static func fill(_ conversation: Conversation?) -> Double? {
        guard let conversation, let tokens = conversation.contextTokens, let window = conversation.contextWindow, window > 0 else { return nil }
        return min(1, Double(tokens) / Double(window))
    }

    static func color(_ fill: Double) -> Color {
        fill > 0.9 ? .red : fill > 0.7 ? .orange : .accentColor
    }

    static func label(_ conversation: Conversation?) -> String? {
        guard let conversation, let tokens = conversation.contextTokens, let window = conversation.contextWindow, let fill = fill(conversation) else { return nil }
        let short = IntegerFormatStyle<Int>.number.notation(.compactName)
        return String(localized: "agent.ring.fill \(tokens.formatted(short)) \(window.formatted(short)) \(Int((fill * 100).rounded()))")
    }

    var body: some View {
        let fill = Self.fill(conversation)
        Button {
            showsCard = true
        } label: {
            ZStack {
                Circle().stroke(.fill.secondary, lineWidth: 3)
                if let fill {
                    Circle()
                        .trim(from: 0, to: fill)
                        .stroke(Self.color(fill), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 18, height: 18)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("agent.ring"))
        .accessibilityValue(Text(verbatim: Self.label(conversation) ?? String(localized: "agent.ring.empty")))
        .help(Self.label(conversation) ?? String(localized: "agent.ring.empty"))
        .popover(isPresented: $showsCard) {
            ContextCard(model: model, locale: locale)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// The ring's card: the tokens, the cache's state, the idle compaction switch and Compact now.
private struct ContextCard: View {
    let model: AgentModel
    let locale: String

    var body: some View {
        let conversation = model.conversation
        VStack(alignment: .leading, spacing: 12) {
            Text("agent.ring").font(.headline)
            Text(verbatim: ContextRing.label(conversation) ?? String(localized: "agent.ring.empty"))
                .font(.subheadline)
                .monospacedDigit()
            if let conversation {
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    if let line = cacheLine(conversation, now: timeline.date) {
                        Text(verbatim: line).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Toggle(isOn: Binding(
                get: { model.chatSettings?.idleCompact ?? true },
                set: { on in Task { await model.setIdleCompact(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("agent.ring.idle_compact")
                    Text("agent.ring.idle_compact.detail").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(model.chatSettings == nil)
            Button("agent.ring.compact_now") {
                Task { await model.compactNow(locale: locale) }
            }
            .buttonStyle(.bordered)
            .disabled(conversation?.compactable != true || model.liveTurnID != nil || model.isSending)
        }
        .padding()
        .frame(width: 300)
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
