import SwiftUI

/// The Agent section: a tab per agent of the registry, the selected agent's settings below
/// (docs/ios-settings.md § Agent). `check` is no tab: its settings are Parse's.
struct AgentSection: View {
    @Environment(AppModel.self) private var app
    let store: SettingsStore
    @SceneStorage("settings.agent.tab") private var tab = "parse"

    private var model: AgentSettingsModel { store.agents }

    /// The tab shown: the one picked while the registry has it, else its first.
    private var selected: String? {
        model.tabs.contains { $0.name == tab } ? tab : model.tabs.first?.name
    }

    var body: some View {
        Form {
            if model.tabs.count > 1 {
                Section {
                    Picker("settings.agent.tabs", selection: Binding(get: { selected ?? tab }, set: { tab = $0 })) {
                        ForEach(model.tabs) { agent in
                            Text(settingsAgentTitle(agent.name)).tag(agent.name)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    if let agent = selected.flatMap({ model.agent($0) }) {
                        Text(verbatim: "\(agent.input) → \(agent.output)")
                            .font(.caption.monospaced())
                    }
                }
            }
            if model.agents.isEmpty {
                Section {
                    if model.loadFailed {
                        SettingsErrorText(message: model.error)
                        Button("action.retry") { Task { await model.load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            } else {
                if model.error != nil {
                    Section {
                        SettingsErrorText(message: model.error)
                    }
                }
                switch selected {
                case "parse"?: SettingsParseSections(model: model, limits: app.me?.limits)
                case "chat"?: SettingsChatSections(store: store, limits: app.me?.limits)
                default: EmptyView()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.agent")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let (agents, memories, extensions) = (model, store.memories, store.extensions)
            async let agentsRead: Void = agents.load()
            async let memoriesRead: Void = memories.load()
            async let extensionsRead: Void = extensions.load()
            _ = await (agentsRead, memoriesRead, extensionsRead)
        }
        .refreshable {
            await model.load()
            await store.memories.load()
            await store.extensions.load()
        }
    }
}

func settingsAgentTitle(_ name: String) -> LocalizedStringKey {
    switch name {
    case "parse": "settings.agent.parse"
    case "chat": "settings.agent.chat"
    case "check": "settings.agent.check"
    default: LocalizedStringKey(name)
    }
}

/// An effort level, labelled as the composer labels it.
func settingsEffortTitle(_ level: String) -> Text {
    AgentSettingsModel.effortLevels.contains(level) ? Text(LocalizedStringKey("agent.effort." + level)) : Text(verbatim: level)
}

/// A language tag by the web's names; a tag outside them as it is stored.
func settingsLanguageTitle(_ tag: String) -> Text {
    AgentSettingsModel.languages.contains(tag) ? Text(LocalizedStringKey("settings.lang." + tag)) : Text(verbatim: tag)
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
    }
}

/// A switch saved at once, put back when the save is refused.
struct SettingsAgentToggle: View {
    let model: AgentSettingsModel
    let agentName: String
    let field: String
    let keyPath: WritableKeyPath<AgentSettings, Bool>
    let title: LocalizedStringKey

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { model.agent(agentName)?.settings[keyPath: keyPath] ?? false },
            set: { on in Task { await model.setBool(agentName, field, on, keyPath) } }
        ))
        .disabled(model.agent(agentName) == nil)
    }
}

/// The prompt's row: *Default* or *Edited*, which opens the prompt editor.
struct SettingsPromptRow: View {
    let model: AgentSettingsModel
    let agentName: String
    let maxChars: Int?

    var body: some View {
        NavigationLink {
            SettingsPromptEditor(model: model, agentName: agentName, maxChars: maxChars)
        } label: {
            LabeledContent("settings.agent.prompt") {
                Text(model.agent(agentName)?.settings.prompt == nil ? LocalizedStringKey("settings.agent.prompt.default") : LocalizedStringKey("settings.agent.prompt.edited"))
            }
        }
    }
}

// MARK: Parse

struct SettingsParseSections: View {
    let model: AgentSettingsModel
    let limits: Me.Limits?

    var body: some View {
        let parse = model.agent("parse")
        Section {
            LabeledContent("settings.agent.model") {
                if let name = parse?.settings.model {
                    Text(verbatim: name).font(.body.monospaced()).textSelection(.enabled)
                } else {
                    Text("settings.agent.model.none")
                }
            }
            SettingsPromptRow(model: model, agentName: "parse", maxChars: limits?.promptMaxChars)
        } footer: {
            if let format = parse?.bbox?.format {
                Text(verbatim: format).font(.caption.monospaced())
            }
        }
        Section {
            LabeledContent("settings.agent.fallback.model") {
                if let fallback = parse?.settings.fallbackModel {
                    Text(verbatim: fallback).font(.body.monospaced())
                } else {
                    Text("settings.agent.fallback.none")
                }
            }
            SettingsAgentToggle(model: model, agentName: "parse", field: "auto_fallback", keyPath: \.autoFallback, title: "settings.agent.fallback.auto")
                .disabled(parse?.settings.fallbackModel == nil)
        } header: {
            Text("settings.agent.fallback")
        } footer: {
            Text("settings.agent.fallback.note")
        }
        if let check = model.agent("check") {
            Section {
                SettingsAgentToggle(model: model, agentName: "check", field: "auto_check", keyPath: \.autoCheck, title: "settings.agent.check.auto")
                LabeledContent("settings.agent.model") {
                    Text(verbatim: check.settings.model ?? "—").font(.body.monospaced())
                }
                SettingsEffortPicker(model: model, agentName: "check")
                NavigationLink("settings.agent.check.instructions") {
                    SettingsInstructionsEditor(model: model, agentName: "check", maxChars: limits?.instructionsMaxChars)
                }
                SettingsAdvancedPrompt(model: model, agentName: "check", note: "settings.agent.check.advanced_note", maxChars: limits?.promptMaxChars)
            } header: {
                Text("settings.agent.check")
            } footer: {
                Text("settings.agent.check.note")
            }
        }
    }
}

/// *Advanced: replace the whole system prompt*: closed unless the prompt is not the default.
struct SettingsAdvancedPrompt: View {
    let model: AgentSettingsModel
    let agentName: String
    let note: LocalizedStringKey
    let maxChars: Int?
    @State private var isOpen: Bool?

    var body: some View {
        DisclosureGroup("settings.agent.advanced", isExpanded: Binding(
            get: { isOpen ?? (model.agent(agentName)?.settings.prompt != nil) },
            set: { isOpen = $0 }
        )) {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
            SettingsPromptRow(model: model, agentName: agentName, maxChars: maxChars)
        }
    }
}

// MARK: Chat

struct SettingsChatSections: View {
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
            .disabled(model.modelChoices.isEmpty)
            SettingsEffortPicker(model: model, agentName: "chat")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                SettingsErrorText(message: model.modelsError)
                Text("settings.agent.cache_note")
            }
        }
        Section {
            SettingsAgentToggle(model: model, agentName: "chat", field: "idle_compact", keyPath: \.idleCompact, title: "settings.agent.idle_compact")
        } footer: {
            Text("settings.agent.idle_compact.note")
        }
        Section {
            NavigationLink {
                SettingsInstructionsEditor(model: model, agentName: "chat", maxChars: limits?.instructionsMaxChars)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.agent.instructions")
                    Text(verbatim: chat?.settings.instructions ?? String(localized: "settings.agent.instructions.none"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            NavigationLink("settings.agent.receives") {
                SettingsContextView(model: model)
            }
            SettingsAdvancedPrompt(model: model, agentName: "chat", note: "settings.agent.advanced_note", maxChars: limits?.promptMaxChars)
        } footer: {
            Text("settings.agent.instructions.description")
        }
        SettingsMemorySections(memories: store.memories, agents: model, maxChars: limits?.memoryMaxChars)
        Section {
            NavigationLink {
                SettingsMemoryFileEditor(model: model)
            } label: {
                Text("settings.memory_file")
            }
        } footer: {
            Text("settings.memory_file.description")
        }
        if let tools = chat?.tools, !tools.isEmpty {
            Section("settings.agent.tools") {
                SettingsChips(names: tools)
            }
        }
        SettingsExtensionsSections(model: store.extensions, agents: model, promptMaxChars: limits?.promptMaxChars)
    }
}
