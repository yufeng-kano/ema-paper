import SwiftUI

/// Puts `token` at the cursor, or over the selected text, else at the end, and leaves the
/// cursor after it.
func settingsInsertToken(_ token: String, into text: inout String, selection: inout TextSelection?) {
    if let current = selection, case .selection(let range) = current.indices,
       range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex {
        let offset = text.distance(from: text.startIndex, to: range.lowerBound)
        text.replaceSubrange(range, with: token)
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: offset + token.count))
    } else {
        text += token
    }
}

/// A prompt editor's title: *Prompt · <agent>*.
private func promptTitle(_ agentName: String) -> LocalizedStringKey {
    switch agentName {
    case "parse": "settings.agent.prompt.title.parse"
    case "chat": "settings.agent.prompt.title.chat"
    case "check": "settings.agent.prompt.title.check"
    default: "settings.agent.prompt"
    }
}

/// The prompt editor: the saved prompt or the default, the tokens as buttons that insert at
/// the cursor, a count against `prompt_max_chars`, *Restore Default*, *Cancel* and *Save*.
/// Save writes `null` when the text is the default (docs/ios-settings.md § Agent).
struct SettingsPromptEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: AgentSettingsModel
    let agentName: String
    let maxChars: Int?
    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var hasLoaded = false
    @State private var isSaving = false

    private var entry: AgentEntry? { model.agent(agentName) }
    private var defaultPrompt: String { entry?.defaultPrompt ?? "" }
    private var saved: String { entry?.settings.prompt ?? defaultPrompt }
    private var isOver: Bool { maxChars.map { settingsLength(text) > $0 } ?? false }

    var body: some View {
        Form {
            if let tokens = entry?.promptTokens, !tokens.isEmpty {
                Section("settings.agent.prompt.tokens") {
                    SettingsFlowLayout(spacing: 6) {
                        ForEach(tokens, id: \.self) { token in
                            Button {
                                settingsInsertToken(token, into: &text, selection: &selection)
                            } label: {
                                Text(verbatim: token).font(.caption.monospaced())
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(Text("settings.agent.prompt.insert \(token)"))
                        }
                    }
                }
            }
            Section {
                TextEditor(text: $text, selection: $selection)
                    .font(.callout.monospaced())
                    .frame(minHeight: 320)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } footer: {
                HStack(alignment: .top) {
                    SettingsErrorText(message: model.error)
                    Spacer()
                    SettingsCharCount(count: settingsLength(text), max: maxChars)
                }
            }
            Section {
                HStack {
                    Button("settings.agent.prompt.restore") { text = defaultPrompt }
                        .disabled(text == defaultPrompt)
                    Spacer()
                    Button("action.cancel") { dismiss() }
                    Button("action.save") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || text == saved || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isOver)
                }
                .buttonStyle(.bordered)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(promptTitle(agentName))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !hasLoaded else { return }
            text = saved
            hasLoaded = true
        }
    }

    private func save() {
        isSaving = true
        Task {
            if await model.savePrompt(agentName, text) {
                dismiss()
            }
            isSaving = false
        }
    }
}

/// The instructions of the chat agent or of the format check: the text with a count and,
/// for the chat agent, the two languages. Save writes the languages and, only when the
/// text changed, the instructions (docs/ios-settings.md § Agent, *Instructions*).
struct SettingsInstructionsEditor: View {
    let model: AgentSettingsModel
    let agentName: String
    let maxChars: Int?
    @State private var text = ""
    @State private var answerLanguage: String?
    @State private var translateLanguage: String?
    @State private var hasLoaded = false
    @State private var isSaving = false

    private var saved: AgentSettings? { model.agent(agentName)?.settings }
    private var isChat: Bool { agentName == "chat" }
    private var textChanged: Bool { text != (saved?.instructions ?? "") }
    private var languagesChanged: Bool {
        isChat && (answerLanguage != saved?.answerLanguage || translateLanguage != saved?.translateLanguage)
    }
    private var isOver: Bool { maxChars.map { settingsLength(text) > $0 } ?? false }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 220)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(isChat ? LocalizedStringKey("settings.agent.instructions.placeholder") : LocalizedStringKey("settings.agent.check.placeholder"))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            } header: {
                Text(isChat ? LocalizedStringKey("settings.agent.instructions") : LocalizedStringKey("settings.agent.check.instructions"))
            } footer: {
                HStack(alignment: .top) {
                    if isChat {
                        Text("settings.agent.instructions.description")
                    }
                    Spacer()
                    SettingsCharCount(count: settingsLength(text), max: maxChars)
                }
            }
            if isChat {
                Section {
                    languagePicker("settings.agent.answer_language", selection: $answerLanguage)
                    languagePicker("settings.agent.translate_language", selection: $translateLanguage)
                }
            }
            Section {
                HStack {
                    Button("action.cancel") { reset() }
                        .disabled(!textChanged && !languagesChanged)
                    Spacer()
                    Button("action.save") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || (!textChanged && !languagesChanged) || (textChanged && isOver))
                }
                .buttonStyle(.bordered)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsErrorText(message: model.error)
                    Text("settings.agent.applies_next")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(isChat ? LocalizedStringKey("settings.agent.instructions") : LocalizedStringKey("settings.agent.check.instructions"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !hasLoaded, saved != nil else { return }
            reset()
            hasLoaded = true
        }
    }

    /// *Follow the interface language*, the web's languages, and a stored tag outside them.
    private func languagePicker(_ title: LocalizedStringKey, selection: Binding<String?>) -> some View {
        let stored = selection.wrappedValue.flatMap { AgentSettingsModel.languages.contains($0) ? nil : $0 }
        return Picker(title, selection: selection) {
            Text("settings.agent.follow_interface").tag(String?.none)
            ForEach(AgentSettingsModel.languages + (stored.map { [$0] } ?? []), id: \.self) { tag in
                settingsLanguageTitle(tag).tag(String?.some(tag))
            }
        }
    }

    /// Puts the saved values back.
    private func reset() {
        text = saved?.instructions ?? ""
        answerLanguage = saved?.answerLanguage
        translateLanguage = saved?.translateLanguage
    }

    private func save() {
        isSaving = true
        Task {
            if await model.saveInstructions(agentName, text: text, answerLanguage: answerLanguage, translateLanguage: translateLanguage) {
                reset()
            }
            isSaving = false
        }
    }
}

/// What the chat agent receives, in the order a turn sends it, each part opening onto its
/// text (`GET /api/agents/chat/context`).
struct SettingsContextView: View {
    let model: AgentSettingsModel

    var body: some View {
        List {
            if let context = model.context {
                ForEach(Array(context.parts.enumerated()), id: \.offset) { index, part in
                    row(number: index + 1, title: title(part), text: part.text, chars: part.chars)
                }
                row(number: context.parts.count + 1, title: Text("settings.context.turn"), text: context.turn.text, chars: context.turn.chars)
            } else if let error = model.contextError {
                SettingsErrorText(message: error)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("settings.agent.receives")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadContext(locale: Bundle.main.preferredLocalizations.first ?? "en") }
        .refreshable { await model.loadContext(locale: Bundle.main.preferredLocalizations.first ?? "en") }
    }

    private func row(number: Int, title: Text, text: String, chars: Int) -> some View {
        DisclosureGroup {
            Text(verbatim: text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        } label: {
            HStack {
                Text(verbatim: "\(number).").monospacedDigit().foregroundStyle(.secondary)
                title
                Spacer()
                Text("settings.context.chars \(chars)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ part: AgentContext.Part) -> Text {
        switch part.kind {
        case "prompt": Text(part.own == true ? LocalizedStringKey("settings.context.own_prompt") : LocalizedStringKey("settings.context.default_prompt"))
        case "instructions": Text("settings.context.instructions")
        case "catalogue": Text("settings.context.catalogue \(part.skills ?? 0)")
        case "agents_file": Text(verbatim: "AGENTS.md")
        case "memory_file": Text("settings.memory_file")
        case "memory": part.paused == true ? Text("settings.context.memory_paused") : Text("settings.context.memory \(part.count ?? 0)")
        default: Text(verbatim: part.kind)
        }
    }
}

/// The memory file, `memory.md`: a monospaced editor with a count against its own cap.
struct SettingsMemoryFileEditor: View {
    let model: AgentSettingsModel
    @State private var text = ""
    @State private var hasLoaded = false
    @State private var isSaving = false

    private var saved: String? { model.memoryFile?.text }
    private var isOver: Bool { model.memoryFile.map { settingsLength(text) > $0.maxChars } ?? false }

    var body: some View {
        Form {
            Section {
                if model.memoryFile == nil, model.memoryFileError == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    TextEditor(text: $text)
                        .font(.callout.monospaced())
                        .frame(minHeight: 320)
                        .autocorrectionDisabled()
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("settings.memory_file.placeholder")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .disabled(model.memoryFile == nil)
                }
            } footer: {
                HStack(alignment: .top) {
                    SettingsErrorText(message: model.memoryFileError)
                    Spacer()
                    SettingsCharCount(count: settingsLength(text), max: model.memoryFile?.maxChars)
                }
            }
            Section {
                HStack {
                    Button("action.cancel") { text = saved ?? "" }
                        .disabled(text == (saved ?? ""))
                    Spacer()
                    Button("action.save") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || saved == nil || text == saved || isOver)
                }
                .buttonStyle(.bordered)
            } footer: {
                Text("settings.memory_file.description")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.memory_file")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.loadMemoryFile()
            // A read never replaces what the reader typed.
            if !hasLoaded, let saved {
                text = saved
                hasLoaded = true
            }
        }
    }

    private func save() {
        isSaving = true
        Task {
            if await model.saveMemoryFile(text), let saved {
                text = saved
            }
            isSaving = false
        }
    }
}
