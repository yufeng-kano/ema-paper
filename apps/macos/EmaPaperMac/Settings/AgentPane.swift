import SwiftUI

/// *Agent* (docs/ios-settings.md § Agent; web.md § The Agent section): a segmented control
/// of the registry's agents, *Parse* and *Chat*, and the selected agent's settings below.
/// `check` is no tab: its settings are Parse's *Format check*. There are no upstreams to
/// choose and no keys to paste.
struct SettingsAgentPane: View {
    @Environment(AppModel.self) private var app
    let store: SettingsStore
    @State private var tab: String

    /// `tab` is the agent shown first: a test's way to open on *Chat*.
    init(store: SettingsStore, tab: String = "parse") {
        self.store = store
        _tab = State(initialValue: tab)
    }

    private var model: AgentSettingsModel { store.agents }

    /// The tab shown: the one picked while the registry has it, else its first.
    private var selected: String? {
        model.tabs.contains { $0.name == tab } ? tab : model.tabs.first?.name
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.tabs.count > 1 {
                HStack {
                    Picker("settings.agent.tabs", selection: Binding(get: { selected ?? tab }, set: { tab = $0 })) {
                        ForEach(model.tabs) { agent in
                            settingsAgentTitle(agent.name).tag(agent.name)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if let agent = selected.flatMap({ model.agent($0) }) {
                        Text(verbatim: "\(agent.input) → \(agent.output)")
                            .font(.system(size: 11).monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 30)
                .padding(.top, 16)
            }
            Form {
                if model.agents.isEmpty {
                    Section {
                        if model.loadFailed {
                            SettingsErrorText(message: model.error)
                            Button("action.retry") { Task { await model.load() } }
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    switch selected {
                    case "parse"?: SettingsParseSections(model: model, limits: app.me?.limits)
                    case "chat"?: SettingsChatSections(store: store, limits: app.me?.limits)
                    default: EmptyView()
                    }
                }
            }
            .formStyle(.grouped)
        }
        // A refused save says why where it is seen, whatever the scroll.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = model.error, !model.agents.isEmpty {
                HStack {
                    SettingsErrorText(message: error)
                    Spacer()
                    Button("action.dismiss") { model.error = nil }
                        .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .settingsPane(idealHeight: 640)
        .task {
            let (agents, memories, extensions) = (model, store.memories, store.extensions)
            async let agentsRead: Void = agents.load()
            async let memoriesRead: Void = memories.load()
            async let extensionsRead: Void = extensions.load()
            _ = await (agentsRead, memoriesRead, extensionsRead)
        }
    }
}

/// An agent's name as the tabs and the prompt editor say it.
func settingsAgentTitle(_ name: String) -> Text {
    switch name {
    case "parse": Text("settings.agent.parse")
    case "chat": Text("settings.agent.chat")
    case "check": Text("settings.agent.check")
    default: Text(verbatim: name)
    }
}

/// An effort level, labelled as the composer labels it; a level outside the five as stored.
func settingsEffortTitle(_ level: String) -> Text {
    switch level {
    case "low": Text("agent.effort.low")
    case "medium": Text("agent.effort.medium")
    case "high": Text("agent.effort.high")
    case "xhigh": Text("agent.effort.xhigh")
    case "max": Text("agent.effort.max")
    default: Text(verbatim: level)
    }
}

/// An effort picker over the five levels, a stored level outside them kept as a row.
struct SettingsEffortPicker: View {
    let model: AgentSettingsModel
    let agentName: String

    var body: some View {
        let current = model.agent(agentName)?.settings.effort ?? "medium"
        let levels = AgentSettingsModel.effortLevels.contains(current) ? AgentSettingsModel.effortLevels : [current] + AgentSettingsModel.effortLevels
        Picker("settings.agent.effort", selection: Binding(
            get: { current },
            set: { level in Task { await model.setEffort(agentName, level) } }
        )) {
            ForEach(levels, id: \.self) { level in
                settingsEffortTitle(level).tag(level)
            }
        }
        .pickerStyle(.menu)
    }
}

/// A switch saved at once, put back when the save is refused, with its line under it.
struct SettingsAgentToggle: View {
    let model: AgentSettingsModel
    let agentName: String
    let field: String
    let keyPath: WritableKeyPath<AgentSettings, Bool>
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // Disabled, the system dims the switch alone: its words are dimmed here, as a disabled
        // checkbox's are. The `.disabled` below reaches the Toggle, not this view's environment.
        let enabled = isEnabled && model.agent(agentName) != nil
        Toggle(isOn: Binding(
            get: { model.agent(agentName)?.settings[keyPath: keyPath] ?? false },
            set: { on in Task { await model.setBool(agentName, field, on, keyPath) } }
        )) {
            Text(title)
                .foregroundStyle(enabled ? .primary : .secondary)
            if let detail {
                Text(detail)
                    .foregroundStyle(enabled ? .secondary : .tertiary)
            }
        }
        .toggleStyle(.switch)
        .disabled(model.agent(agentName) == nil)
    }
}

/// The prompt's row: *Default* or *Edited* on a button that opens the prompt editor.
struct SettingsPromptRow: View {
    let model: AgentSettingsModel
    let agentName: String
    let maxChars: Int?
    @State private var isEditing = false

    var body: some View {
        LabeledContent("settings.agent.prompt") {
            Button {
                isEditing = true
            } label: {
                Label(model.agent(agentName)?.settings.prompt == nil ? LocalizedStringKey("settings.agent.prompt.default") : LocalizedStringKey("settings.agent.prompt.edited"), systemImage: "pencil")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(model.agent(agentName) == nil)
        }
        .sheet(isPresented: $isEditing) {
            SettingsPromptSheet(model: model, agentName: agentName, maxChars: maxChars)
        }
    }
}

/// *Advanced: replace the whole system prompt*: closed unless the prompt is not the
/// default; inside, what a replaced prompt gives up, and the prompt's row. Once open it
/// closes only when the reader closes it: *Restore Default* shows the default at once, and
/// closing then would take away the prompt sheet still waiting on its save.
struct SettingsAdvancedPrompt: View {
    let model: AgentSettingsModel
    let agentName: String
    let note: LocalizedStringKey
    let maxChars: Int?
    @State private var isOpen: Bool?

    private var isEdited: Bool { model.agent(agentName)?.settings.prompt != nil }

    var body: some View {
        DisclosureGroup("settings.agent.advanced", isExpanded: Binding(
            get: { isOpen ?? isEdited },
            set: { isOpen = $0 }
        )) {
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SettingsPromptRow(model: model, agentName: agentName, maxChars: maxChars)
        }
        .onChange(of: isEdited, initial: true) {
            if isEdited, isOpen == nil { isOpen = true }
        }
    }
}

// MARK: Parse

/// *Parse*: the deployment's model and the prompt, *Failed pages*, and *Format check*.
private struct SettingsParseSections: View {
    let model: AgentSettingsModel
    let limits: Me.Limits?

    var body: some View {
        let parse = model.agent("parse")
        Section {
            LabeledContent("settings.agent.model") {
                if let name = parse?.settings.model {
                    Text(verbatim: name)
                        .font(.system(size: 12).monospaced())
                        .textSelection(.enabled)
                } else {
                    Text("settings.agent.model.none")
                }
            }
            // The coordinate convention the pipeline asks the model for, on a row of its own.
            if let format = parse?.bbox?.format {
                LabeledContent("settings.agent.bbox_format") {
                    Text(verbatim: format)
                        .font(.system(size: 12).monospaced())
                        .textSelection(.enabled)
                }
            }
            SettingsPromptRow(model: model, agentName: "parse", maxChars: limits?.promptMaxChars)
        }
        Section {
            LabeledContent("settings.agent.fallback.model") {
                if let fallback = parse?.settings.fallbackModel {
                    Text(verbatim: fallback)
                        .font(.system(size: 12).monospaced())
                } else {
                    Text("settings.agent.fallback.none")
                }
            }
            SettingsAgentToggle(model: model, agentName: "parse", field: "auto_fallback", keyPath: \.autoFallback, title: "settings.agent.fallback.auto")
                .disabled(parse?.settings.fallbackModel == nil)
        } header: {
            Text("settings.agent.fallback")
                .settingsHeader()
        } footer: {
            // It speaks of the fallback: with none there is nothing for it to name.
            if parse?.settings.fallbackModel != nil {
                Text("settings.agent.fallback.note")
                    .settingsFooter()
            }
        }
        if let check = model.agent("check") {
            Section {
                SettingsAgentToggle(model: model, agentName: "check", field: "auto_check", keyPath: \.autoCheck, title: "settings.agent.check.auto", detail: "settings.agent.check.note")
                LabeledContent("settings.agent.model") {
                    Text(verbatim: check.settings.model ?? "—")
                        .font(.system(size: 12).monospaced())
                }
                SettingsEffortPicker(model: model, agentName: "check")
                SettingsInstructionsRows(model: model, agentName: "check", maxChars: limits?.instructionsMaxChars)
                SettingsAdvancedPrompt(model: model, agentName: "check", note: "settings.agent.check.advanced_note", maxChars: limits?.promptMaxChars)
            } header: {
                Text("settings.agent.check")
                    .settingsHeader()
            }
        }
    }
}

// MARK: Chat

/// *Chat*: the model and the effort, idle compaction, the instructions, memory, the memory
/// file, the tools, the skills and the subagents.
private struct SettingsChatSections: View {
    let store: SettingsStore
    let limits: Me.Limits?

    private var model: AgentSettingsModel { store.agents }

    var body: some View {
        let chat = model.agent("chat")
        Section {
            Picker("settings.agent.model", selection: Binding(
                get: { model.currentModel ?? "" },
                set: { id in Task { await model.setModel(id) } }
            )) {
                if model.currentModel == nil {
                    Text("agent.model.default").tag("")
                }
                ForEach(model.modelChoices) { choice in
                    Text(verbatim: choice.name ?? choice.id).tag(choice.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(model.modelChoices.isEmpty)
            SettingsEffortPicker(model: model, agentName: "chat")
            SettingsAgentToggle(model: model, agentName: "chat", field: "idle_compact", keyPath: \.idleCompact, title: "settings.agent.idle_compact", detail: "settings.agent.idle_compact.note")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SettingsErrorText(message: model.modelsError)
                Text("settings.agent.cache_note")
                    .settingsFooter()
            }
        }
        Section {
            SettingsInstructionsRows(model: model, agentName: "chat", maxChars: limits?.instructionsMaxChars)
            SettingsAdvancedPrompt(model: model, agentName: "chat", note: "settings.agent.advanced_note", maxChars: limits?.promptMaxChars)
        } header: {
            Text("settings.agent.instructions")
                .settingsHeader()
        }
        SettingsMemorySections(memories: store.memories, agents: model, maxChars: limits?.memoryMaxChars)
        SettingsMemoryFileSection(model: model)
        if let tools = chat?.tools, !tools.isEmpty {
            SettingsToolsSection(tools: tools)
        }
        SettingsExtensionsSections(model: store.extensions, agents: model, promptMaxChars: limits?.promptMaxChars)
    }
}

/// *Tools*: the tools a turn of the reader's declares, in their order, read only: a row
/// each, named as the subagent editor names them.
struct SettingsToolsSection: View {
    let tools: [String]

    var body: some View {
        Section {
            ForEach(tools, id: \.self) { tool in
                SettingsToolLabel(tool: tool)
            }
        } header: {
            Text("settings.agent.tools")
                .settingsHeader()
        }
    }
}
