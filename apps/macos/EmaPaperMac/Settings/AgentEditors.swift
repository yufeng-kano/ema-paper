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

/// A language tag by the web's names; a tag outside them as it is stored.
func settingsLanguageTitle(_ tag: String) -> Text {
    switch tag {
    case "zh-TW": Text("settings.lang.zh-TW")
    case "zh-CN": Text("settings.lang.zh-CN")
    case "en": Text("settings.lang.en")
    case "ja": Text("settings.lang.ja")
    case "ko": Text("settings.lang.ko")
    case "fr": Text("settings.lang.fr")
    case "de": Text("settings.lang.de")
    case "es": Text("settings.lang.es")
    default: Text(verbatim: tag)
    }
}

extension View {
    /// A text editor in a form row: the text's background in a hairline box, as the web
    /// draws its editors, with a placeholder while empty.
    func settingsEditorBox(placeholder: LocalizedStringKey?, isEmpty: Bool, height: CGFloat) -> some View {
        scrollContentBackground(.hidden)
            // Its scroller as the system shows it, even in a sheet whose form hides its own.
            .scrollIndicators(.automatic)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(height: height)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }
            .overlay(alignment: .topLeading) {
                if let placeholder, isEmpty {
                    Text(placeholder)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The prompt editor (web.md § The Agent section, *Prompt*): the saved prompt or the
/// default, the tokens as buttons that insert at the cursor, a count against
/// `prompt_max_chars`, *Restore Default*, *Cancel* and *Save*. Save writes `null` when the
/// text is the default. Laid out as the other editors: the title, the body, and the buttons
/// in a foot under a hairline.
struct SettingsPromptSheet: View {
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

    private var title: LocalizedStringKey {
        switch agentName {
        case "parse": "settings.agent.prompt.title.parse"
        case "chat": "settings.agent.prompt.title.chat"
        case "check": "settings.agent.prompt.title.check"
        default: "settings.agent.prompt"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                Text(entry?.settings.prompt == nil ? LocalizedStringKey("settings.agent.prompt.default") : LocalizedStringKey("settings.agent.prompt.edited"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .settingsSheetTitle()
            VStack(alignment: .leading, spacing: 12) {
                // Each token a small bordered button with a plus, as the skill editor's
                // $ARGUMENTS: an action, never drawn as a static chip. The tokens come from the
                // API, so they wrap onto further lines rather than being cut: the chat agent's
                // five need more than the sheet's width.
                if let tokens = entry?.promptTokens, !tokens.isEmpty {
                    SettingsFlowLayout(spacing: 6) {
                        ForEach(tokens, id: \.self) { token in
                            Button {
                                settingsInsertToken(token, into: &text, selection: &selection)
                            } label: {
                                Label {
                                    Text(verbatim: token)
                                        .font(.system(size: 11).monospaced())
                                } icon: {
                                    Image(systemName: "plus")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(Text("settings.agent.prompt.insert \(token)"))
                            .accessibilityLabel(Text("settings.agent.prompt.insert \(token)"))
                        }
                    }
                }
                TextEditor(text: $text, selection: $selection)
                    .font(.system(size: 12).monospaced())
                    .autocorrectionDisabled()
                    .settingsEditorBox(placeholder: nil, isEmpty: text.isEmpty, height: 340)
                HStack(alignment: .top) {
                    SettingsErrorText(message: model.error)
                    Spacer()
                    SettingsCharCount(count: settingsLength(text), max: maxChars)
                }
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 12)
            Divider()
            HStack {
                Button("settings.agent.prompt.restore") { text = defaultPrompt }
                    .disabled(text == defaultPrompt)
                Spacer()
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("action.save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || text == saved || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isOver)
            }
            .settingsSheetFoot()
        }
        .frame(width: 640)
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

/// The instructions of the chat agent or of the format check, in place (web.md § The Agent
/// section, *Instructions*): the text with a placeholder and a count and, for the chat agent,
/// *What the Agent Receives* and the two languages. *Cancel* and *Save* are disabled until
/// something differs from what is saved; Save writes the languages and, only when the text
/// changed, the instructions, in one `PUT`.
struct SettingsInstructionsRows: View {
    let model: AgentSettingsModel
    let agentName: String
    let maxChars: Int?
    @State private var text = ""
    @State private var answerLanguage: String?
    @State private var translateLanguage: String?
    /// The saved values the editor last showed; nil until they were read.
    @State private var base: AgentSettings?
    @State private var isSaving = false
    @State private var showsContext = false

    private var saved: AgentSettings? { model.agent(agentName)?.settings }
    private var isChat: Bool { agentName == "chat" }
    private var textChanged: Bool { text != (saved?.instructions ?? "") }
    private var languagesChanged: Bool {
        isChat && (answerLanguage != saved?.answerLanguage || translateLanguage != saved?.translateLanguage)
    }
    /// Something typed or picked over what the editor last showed.
    private var hasDraft: Bool {
        text != (base?.instructions ?? "") || answerLanguage != base?.answerLanguage || translateLanguage != base?.translateLanguage
    }
    private var isOver: Bool { maxChars.map { settingsLength(text) > $0 } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isChat {
                Text("settings.agent.instructions.description")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("settings.agent.check.instructions")
            }
            TextEditor(text: $text)
                .font(.system(size: 13))
                .settingsEditorBox(
                    placeholder: isChat ? "settings.agent.instructions.placeholder" : "settings.agent.check.placeholder",
                    isEmpty: text.isEmpty,
                    height: 110
                )
            HStack {
                if isChat {
                    Button("settings.agent.receives") { showsContext = true }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
                Spacer()
                SettingsCharCount(count: settingsLength(text), max: maxChars)
            }
        }
        .padding(.vertical, 2)
        // A fresh answer, or the tab opened again, replaces what shows, never a draft being
        // edited. A draft is judged against what the editor showed, not the previous
        // answer: a refused save puts back settings the draft itself had replaced.
        .onAppear {
            if !hasDraft { reset() }
        }
        .onChange(of: saved) {
            if !hasDraft { reset() }
        }
        .sheet(isPresented: $showsContext) {
            SettingsContextSheet(model: model)
        }
        if isChat {
            languagePicker("settings.agent.answer_language", selection: $answerLanguage)
            languagePicker("settings.agent.translate_language", selection: $translateLanguage)
        }
        HStack {
            // The chat agent's take effect at the next turn, the check's at the next conversion.
            Text(isChat ? LocalizedStringKey("settings.agent.applies_next") : LocalizedStringKey("settings.agent.check.applies_next"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button("action.cancel") { reset() }
                .disabled(!textChanged && !languagesChanged)
            // Bordered, not filled: in a form the accent is kept for links, a switch that is on
            // and focus (docs/mac.md § Design, *Colour*). A sheet's Save keeps the default fill.
            Button("action.save") { save() }
                .disabled(isSaving || (!textChanged && !languagesChanged) || (textChanged && isOver))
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
        .pickerStyle(.menu)
    }

    /// Puts the saved values back.
    private func reset() {
        text = saved?.instructions ?? ""
        answerLanguage = saved?.answerLanguage
        translateLanguage = saved?.translateLanguage
        base = saved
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

/// *What the Agent Receives*: `GET /api/agents/chat/context` in the order a turn sends it,
/// each part with its size, opening onto its text. The sheet is as tall as its rows, growing
/// as they open, up to a height past which the list scrolls.
struct SettingsContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AgentSettingsModel

    private var locale: String { Bundle.main.preferredLocalizations.first ?? "en" }

    var body: some View {
        VStack(spacing: 0) {
            Text("settings.agent.receives")
                .settingsSheetTitle()
            Form {
                if let context = model.context {
                    Section {
                        ForEach(Array(context.parts.enumerated()), id: \.offset) { index, part in
                            row(number: index + 1, title: title(part), text: part.text, chars: part.chars)
                        }
                        row(number: context.parts.count + 1, title: Text("settings.context.turn"), text: context.turn.text, chars: context.turn.chars)
                    }
                } else if let error = model.contextError {
                    Section {
                        SettingsErrorText(message: error)
                    }
                } else {
                    Section {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 560)
            Divider()
            HStack {
                Spacer()
                Button("action.done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .settingsSheetFoot()
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.loadContext(locale: locale) }
    }

    private func row(number: Int, title: Text, text: String, chars: Int) -> some View {
        DisclosureGroup {
            Text(verbatim: text)
                .font(.system(size: 11).monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text(verbatim: "\(number).")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                title
                Spacer()
                Text("settings.context.chars \(chars)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ part: AgentContext.Part) -> Text {
        switch part.kind {
        case "prompt": part.own == true ? Text("settings.context.own_prompt") : Text("settings.context.default_prompt")
        case "instructions": Text("settings.context.instructions")
        case "catalogue": Text("settings.context.catalogue \(part.skills ?? 0)")
        case "agents_file": Text(verbatim: "AGENTS.md")
        case "memory_file": Text("settings.memory_file")
        case "memory": part.paused == true ? Text("settings.context.memory_paused") : Text("settings.context.memory \(part.count ?? 0)")
        default: Text(verbatim: part.kind)
        }
    }
}

/// *Memory file*: `memory.md` in a monospaced editor with a count against its own cap under
/// it, then *Cancel* and *Save* on the row below, as the instructions have them. A 409 says a
/// turn is running. The file is not cached.
struct SettingsMemoryFileSection: View {
    let model: AgentSettingsModel
    @State private var text = ""
    /// The file as the editor last took it; nil until it was read.
    @State private var base: String?
    @State private var isSaving = false

    private var saved: String? { model.memoryFile?.text }
    private var isOver: Bool { model.memoryFile.map { settingsLength(text) > $0.maxChars } ?? false }

    var body: some View {
        Section {
            // Until this editor has read the file it has nothing to edit, even when the
            // model holds an earlier read: Save would write an empty text over the file.
            if base == nil, model.memoryFileError == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $text)
                        .font(.system(size: 12).monospaced())
                        .autocorrectionDisabled()
                        .settingsEditorBox(placeholder: "settings.memory_file.placeholder", isEmpty: text.isEmpty, height: 140)
                        .disabled(base == nil)
                    HStack {
                        Spacer()
                        SettingsCharCount(count: settingsLength(text), max: model.memoryFile?.maxChars)
                    }
                }
                .padding(.vertical, 2)
            }
            // The read hangs on this row, which is always there.
            HStack {
                SettingsErrorText(message: model.memoryFileError)
                Spacer()
                Button("action.cancel") { text = base ?? "" }
                    .disabled(text == (base ?? ""))
                // Bordered, as the instructions' Save.
                Button("action.save") { save() }
                    .disabled(isSaving || base == nil || text == base || isOver)
            }
            .task {
                await model.loadMemoryFile()
                // A read never replaces what the reader typed. Untouched, the editor takes
                // the file as it is now: the agent may have written to it meanwhile.
                if let saved, base == nil || text == base {
                    text = saved
                    base = saved
                }
            }
        } header: {
            Text("settings.memory_file")
                .settingsHeader()
        } footer: {
            Text("settings.memory_file.description")
                .settingsFooter()
        }
    }

    private func save() {
        isSaving = true
        Task {
            if await model.saveMemoryFile(text), let saved {
                text = saved
                base = saved
            }
            isSaving = false
        }
    }
}
