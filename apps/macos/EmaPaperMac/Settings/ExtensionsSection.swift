import SwiftUI

/// What a skill or subagent editor opens on.
enum SettingsExtensionEditing: Identifiable {
    case newSkill
    case skill(Skill)
    case newSubagent
    case subagent(Subagent)

    var id: String {
        switch self {
        case .newSkill: "skill-new"
        case .skill(let skill): "skill-\(skill.name)"
        case .newSubagent: "subagent-new"
        case .subagent(let subagent): "subagent-\(subagent.name)"
        }
    }
}

/// A tool's name, for the tools a chat turn declares (docs/chat.md § Tools); nil for one
/// without a name here.
func settingsToolName(_ tool: String) -> LocalizedStringKey? {
    switch tool {
    case "view_page": "agent.tool.view_page"
    case "view_figure": "agent.tool.view_figure"
    case "str_replace_based_edit_tool": "agent.tool.str_replace_based_edit_tool"
    case "bash": "agent.tool.bash"
    case "skill": "agent.tool.skill"
    case "subagent": "agent.tool.subagent"
    case "memory": "agent.tool.memory"
    case "web_search": "agent.tool.web_search"
    case "search_papers": "agent.tool.search_papers"
    case "read_url": "agent.tool.read_url"
    case "download_file": "agent.tool.download_file"
    case "convert_file": "agent.tool.convert_file"
    case "insert_image": "agent.tool.insert_image"
    default: nil
    }
}

/// A tool as the settings show it, in the chat agent's Tools and in the subagent editor
/// alike: its name, then its id monospaced in the secondary colour; a tool without a name by
/// its id alone.
struct SettingsToolLabel: View {
    let tool: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let name = settingsToolName(tool) {
                Text(name)
                Text(verbatim: tool)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: tool)
                    .font(.system(size: 12).monospaced())
            }
        }
    }
}

/// The Skills and Subagents tables (docs/ios-settings.md § Agent; web.md § The Agent
/// section), each with its *New* button at the group's foot, as Add Memory is. A skill's two
/// toggles save at once and are put back when refused; no row has a delete, which is the
/// editor's.
struct SettingsExtensionsSections: View {
    let model: ExtensionsModel
    let agents: AgentSettingsModel
    let promptMaxChars: Int?
    @State private var editing: SettingsExtensionEditing?

    var body: some View {
        Section {
            ForEach(model.skills) { skill in
                HStack(alignment: .top, spacing: 12) {
                    SettingsExtensionHeading(name: skill.name, builtin: skill.builtin, description: skill.description)
                    Spacer(minLength: 8)
                    Toggle("settings.skill.slash", isOn: Binding(
                        get: { skill.userInvocable },
                        set: { on in Task { await model.setSkill(skill.name, "user_invocable", on, \.userInvocable) } }
                    ))
                    .accessibilityLabel(Text("settings.skill.slash.label \(skill.name)"))
                    Toggle("settings.skill.auto", isOn: Binding(
                        get: { skill.modelInvocable },
                        set: { on in Task { await model.setSkill(skill.name, "model_invocable", on, \.modelInvocable) } }
                    ))
                    .accessibilityLabel(Text("settings.skill.auto.label \(skill.name)"))
                    Button {
                        editing = .skill(skill)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help(Text("settings.extension.edit \(skill.name)"))
                    .accessibilityLabel(Text("settings.extension.edit \(skill.name)"))
                }
                .toggleStyle(.checkbox)
                .padding(.vertical, 2)
            }
            HStack {
                Button("settings.skill.new", systemImage: "plus") { editing = .newSkill }
                Spacer()
            }
        } header: {
            Text("settings.skills")
                .settingsHeader()
        } footer: {
            SettingsErrorText(message: model.error)
        }
        Section {
            ForEach(model.subagents) { subagent in
                HStack(alignment: .top, spacing: 12) {
                    SettingsExtensionHeading(name: subagent.name, builtin: subagent.builtin, description: subagent.description)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        if let model = subagent.model {
                            Text(verbatim: model)
                                .font(.system(size: 11).monospaced())
                        } else {
                            Text("settings.subagent.follows_conversation")
                        }
                        if subagent.writes {
                            Text("settings.subagent.tools.writes \(subagent.tools.count)")
                        } else {
                            Text("settings.subagent.tools.read_only \(subagent.tools.count)")
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    Button {
                        editing = .subagent(subagent)
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help(Text("settings.extension.edit \(subagent.name)"))
                    .accessibilityLabel(Text("settings.extension.edit \(subagent.name)"))
                }
                .padding(.vertical, 2)
            }
            // The editors hang on this row, which is always there: a modifier on a section
            // reaches each of its rows.
            HStack {
                Button("settings.subagent.new", systemImage: "plus") { editing = .newSubagent }
                Spacer()
            }
            .sheet(item: $editing) { editing in
                switch editing {
                case .newSkill: SettingsSkillEditor(model: model, skill: nil, maxChars: promptMaxChars)
                case .skill(let skill): SettingsSkillEditor(model: model, skill: skill, maxChars: promptMaxChars)
                case .newSubagent: SettingsSubagentEditor(model: model, agents: agents, subagent: nil, maxChars: promptMaxChars)
                case .subagent(let subagent): SettingsSubagentEditor(model: model, agents: agents, subagent: subagent, maxChars: promptMaxChars)
                }
            }
        } header: {
            Text("settings.subagents")
                .settingsHeader()
        }
    }
}

/// A row's monospaced name, *Built-in* for a built-in, and the description.
private struct SettingsExtensionHeading: View {
    let name: String
    let builtin: Bool
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: name)
                    .font(.system(size: 12).monospaced())
                if builtin {
                    Text("settings.extension.builtin")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if !description.isEmpty {
                Text(verbatim: description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }
}

/// An editor's title, and beside it what the skill or subagent is, as the prompt sheet says
/// its own state: *Built-in*, *Built-in · Edited* or *Custom*. A new one (`builtin` nil) says
/// nothing.
private struct SettingsExtensionTitle: View {
    let title: Text
    let builtin: Bool?
    let modified: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            title
            if let builtin {
                Group {
                    if !builtin {
                        Text("settings.extension.custom")
                    } else if modified {
                        Text("settings.extension.builtin.edited")
                    } else {
                        Text("settings.extension.builtin")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                // A long name is cut short, never the state.
                .fixedSize()
            }
        }
        .settingsSheetTitle()
    }
}

/// An editor's foot: a refused save or delete, then *Restore Default* on a built-in,
/// *Delete* on one of the reader's own, *Cancel* and *Save*, the sheet's default button. The
/// error stands here, not in the form, which may be scrolled away from it.
struct SettingsEditorFoot: View {
    let builtin: Bool
    let isNew: Bool
    let isDefault: Bool
    let deleteTitle: LocalizedStringKey
    let canSave: Bool
    let error: String?
    let restore: () -> Void
    let delete: () -> Void
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                SettingsErrorText(message: error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if builtin {
                    Button("settings.agent.prompt.restore", action: restore)
                        .disabled(isDefault)
                } else if !isNew {
                    SettingsDestructiveButton(title: deleteTitle, action: delete)
                }
                Spacer()
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("action.save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .settingsSheetFoot()
    }
}

/// The skill editor: name (read only on a built-in), argument hint, when to use, the two
/// switches, and the body with a count and *Insert $ARGUMENTS*. A name must match the API's
/// rule; the server's refusals show here, and the editor stays open.
struct SettingsSkillEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: ExtensionsModel
    let skill: Skill?
    let maxChars: Int?
    @State private var name = ""
    @State private var argumentHint = ""
    @State private var description = ""
    @State private var userInvocable = true
    @State private var modelInvocable = true
    @State private var bodyText = ""
    @State private var selection: TextSelection?
    @State private var isSaving = false
    @State private var confirmsDelete = false
    @State private var error: String?

    private var builtin: Bool { skill?.builtin ?? false }
    private var nameIsValid: Bool { builtin || ExtensionsModel.isValidName(name) }
    private var isOver: Bool { maxChars.map { settingsLength(bodyText) > $0 } ?? false }
    private var isDefault: Bool {
        guard let values = skill?.default else { return true }
        return description == values.description && argumentHint == values.argumentHint && bodyText == values.body
            && userInvocable == values.userInvocable && modelInvocable == values.modelInvocable
    }
    private var isUnchanged: Bool {
        guard let skill else { return false }
        return name == skill.name && description == skill.description && argumentHint == skill.argumentHint
            && bodyText == skill.body && userInvocable == skill.userInvocable && modelInvocable == skill.modelInvocable
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsExtensionTitle(
                title: skill.map { Text("settings.skill.title \($0.name)") } ?? Text("settings.skill.new"),
                builtin: skill?.builtin, modified: skill?.modified ?? false
            )
            Form {
                Section {
                    if builtin {
                        LabeledContent("settings.extension.name") {
                            Text(verbatim: name)
                                .font(.system(size: 12).monospaced())
                                .textSelection(.enabled)
                        }
                    } else {
                        TextField("settings.extension.name", text: $name)
                            .font(.system(size: 12).monospaced())
                            .autocorrectionDisabled()
                    }
                    // The rule's line under the field it speaks of, not in the group's foot.
                    if !name.isEmpty, !nameIsValid {
                        Text("settings.extension.name_rule")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                    TextField("settings.skill.argument_hint", text: $argumentHint, prompt: Text("settings.skill.argument_hint.placeholder"))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("settings.extension.when")
                        TextEditor(text: $description)
                            .font(.system(size: 13))
                            .settingsEditorBox(placeholder: nil, isEmpty: description.isEmpty, height: 56)
                    }
                }
                Section {
                    Toggle(isOn: $userInvocable) {
                        Text("settings.skill.slash_switch \(name)")
                    }
                    Toggle("settings.skill.auto_switch", isOn: $modelInvocable)
                }
                .toggleStyle(.switch)
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $bodyText, selection: $selection)
                            .font(.system(size: 12).monospaced())
                            .autocorrectionDisabled()
                            .settingsEditorBox(placeholder: nil, isEmpty: bodyText.isEmpty, height: 160)
                        HStack {
                            Button {
                                settingsInsertToken("$ARGUMENTS", into: &bodyText, selection: &selection)
                            } label: {
                                Label {
                                    Text(verbatim: "$ARGUMENTS")
                                        .font(.system(size: 11).monospaced())
                                } icon: {
                                    Image(systemName: "plus")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(Text("settings.skill.insert_arguments"))
                            .accessibilityLabel(Text("settings.skill.insert_arguments"))
                            Spacer()
                            SettingsCharCount(count: settingsLength(bodyText), max: maxChars)
                        }
                    }
                } header: {
                    Text("settings.skill.body")
                        .settingsHeader()
                }
            }
            .formStyle(.grouped)
            // As tall as its content up to a cap, past which it scrolls: the sheet hangs under
            // the Settings window's toolbar, and its foot must stay on a laptop's screen. The
            // cap stands above the form with the name rule's line shown (about 600 pt), so that
            // line brings no scroller; the sheet is then about 700 pt.
            .frame(maxHeight: 640)
            Divider()
            SettingsEditorFoot(
                builtin: builtin, isNew: skill == nil, isDefault: isDefault, deleteTitle: "settings.skill.delete",
                canSave: !isSaving && nameIsValid && !isUnchanged && !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isOver,
                error: error
            ) {
                if let values = skill?.default {
                    description = values.description
                    argumentHint = values.argumentHint
                    bodyText = values.body
                    userInvocable = values.userInvocable
                    modelInvocable = values.modelInvocable
                }
            } delete: {
                confirmsDelete = true
            } save: {
                save()
            }
        }
        // As tall as its content, up to the form's cap.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isSaving)
        .confirmationDialog("settings.skill.delete", isPresented: $confirmsDelete) {
            Button("settings.skill.delete", role: .destructive) { delete() }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("settings.skill.delete.message \(skill?.name ?? "")")
        }
        .onAppear {
            guard let skill else { return }
            name = skill.name
            argumentHint = skill.argumentHint
            description = skill.description
            userInvocable = skill.userInvocable
            modelInvocable = skill.modelInvocable
            bodyText = skill.body
        }
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await model.saveSkill(original: skill?.name, name: name, description: description, argumentHint: argumentHint, body: bodyText, userInvocable: userInvocable, modelInvocable: modelInvocable, builtin: builtin)
                dismiss()
            } catch {
                self.error = settingsMessage(error)
            }
            isSaving = false
        }
    }

    private func delete() {
        guard let skill else { return }
        isSaving = true
        Task {
            do {
                try await model.delete("skills", name: skill.name)
                dismiss()
            } catch {
                self.error = settingsMessage(error)
            }
            isSaving = false
        }
    }
}

/// The subagent editor: name, model (*Follows the conversation* or the chat models), when
/// to use, *Can change files*, the tools (the editor *view only* while `writes` is off, and
/// `bash` only beside `writes`) and the prompt. At least one tool is needed to save, and a
/// subagent with no model sends `model: null`.
struct SettingsSubagentEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: ExtensionsModel
    let agents: AgentSettingsModel
    let subagent: Subagent?
    let maxChars: Int?
    @State private var name = ""
    @State private var chosenModel: String?
    @State private var description = ""
    @State private var writes = false
    @State private var tools: [String] = ["view_page", "view_figure"]
    @State private var prompt = ""
    @State private var isSaving = false
    @State private var confirmsDelete = false
    @State private var error: String?

    private var builtin: Bool { subagent?.builtin ?? false }
    private var nameIsValid: Bool { builtin || ExtensionsModel.isValidName(name) }
    private var isOver: Bool { maxChars.map { settingsLength(prompt) > $0 } ?? false }
    private var chosenTools: [String] { ExtensionsModel.canonicalTools(tools, writes: writes) }
    private var isDefault: Bool {
        guard let values = subagent?.default else { return true }
        return description == values.description && chosenModel == values.model && writes == values.writes
            && chosenTools == values.tools && prompt == values.prompt
    }
    private var isUnchanged: Bool {
        guard let subagent else { return false }
        return name == subagent.name && description == subagent.description && chosenModel == subagent.model
            && writes == subagent.writes && chosenTools == subagent.tools && prompt == subagent.prompt
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsExtensionTitle(
                title: subagent.map { Text("settings.subagent.title \($0.name)") } ?? Text("settings.subagent.new"),
                builtin: subagent?.builtin, modified: subagent?.modified ?? false
            )
            Form {
                Section {
                    if builtin {
                        LabeledContent("settings.extension.name") {
                            Text(verbatim: name)
                                .font(.system(size: 12).monospaced())
                                .textSelection(.enabled)
                        }
                    } else {
                        TextField("settings.extension.name", text: $name)
                            .font(.system(size: 12).monospaced())
                            .autocorrectionDisabled()
                    }
                    // The rule's line under the field it speaks of, not in the group's foot.
                    if !name.isEmpty, !nameIsValid {
                        Text("settings.extension.name_rule")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                    Picker("settings.agent.model", selection: $chosenModel) {
                        Text("settings.subagent.follows_conversation").tag(String?.none)
                        if let stored = chosenModel, !agents.models.contains(where: { $0.id == stored }) {
                            Text(verbatim: stored).tag(String?.some(stored))
                        }
                        ForEach(agents.models) { choice in
                            Text(verbatim: choice.name ?? choice.id).tag(String?.some(choice.id))
                        }
                    }
                    .pickerStyle(.menu)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("settings.extension.when")
                        TextEditor(text: $description)
                            .font(.system(size: 13))
                            .settingsEditorBox(placeholder: nil, isEmpty: description.isEmpty, height: 56)
                    }
                }
                Section {
                    Toggle("settings.subagent.writes", isOn: Binding(
                        get: { writes },
                        set: { on in
                            writes = on
                            // A shell can change anything: it goes when the switch does.
                            if !on { tools.removeAll { $0 == "bash" } }
                        }
                    ))
                    .toggleStyle(.switch)
                    ForEach(Subagent.toolNames, id: \.self) { tool in
                        Toggle(isOn: Binding(
                            get: { tools.contains(tool) },
                            set: { on in
                                if on { tools.append(tool) } else { tools.removeAll { $0 == tool } }
                            }
                        )) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                SettingsToolLabel(tool: tool)
                                if tool == "str_replace_based_edit_tool", !writes {
                                    Text("settings.subagent.view_only")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                if tool == "bash", !writes {
                                    Text("settings.subagent.needs_writes")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(tool == "bash" && !writes)
                    }
                } header: {
                    Text("settings.agent.tools")
                        .settingsHeader()
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $prompt)
                            .font(.system(size: 12).monospaced())
                            .autocorrectionDisabled()
                            .settingsEditorBox(placeholder: nil, isEmpty: prompt.isEmpty, height: 120)
                        HStack {
                            Spacer()
                            SettingsCharCount(count: settingsLength(prompt), max: maxChars)
                        }
                    }
                } header: {
                    Text("settings.agent.prompt")
                        .settingsHeader()
                }
            }
            .formStyle(.grouped)
            // As the skill editor's, a cap past which the form scrolls: this one passes it. The
            // cap stands lower than the skill editor's, which keeps this sheet near 660 pt.
            .frame(maxHeight: 560)
            Divider()
            SettingsEditorFoot(
                builtin: builtin, isNew: subagent == nil, isDefault: isDefault, deleteTitle: "settings.subagent.delete",
                canSave: !isSaving && nameIsValid && !isUnchanged && !chosenTools.isEmpty && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isOver,
                error: error
            ) {
                if let values = subagent?.default {
                    description = values.description
                    chosenModel = values.model
                    writes = values.writes
                    tools = values.tools
                    prompt = values.prompt
                }
            } delete: {
                confirmsDelete = true
            } save: {
                save()
            }
        }
        // As tall as its content, up to the form's cap.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isSaving)
        .confirmationDialog("settings.subagent.delete", isPresented: $confirmsDelete) {
            Button("settings.subagent.delete", role: .destructive) { delete() }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("settings.subagent.delete.message \(subagent?.name ?? "")")
        }
        .onAppear {
            guard let subagent else { return }
            name = subagent.name
            chosenModel = subagent.model
            description = subagent.description
            writes = subagent.writes
            tools = subagent.tools
            prompt = subagent.prompt
        }
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await model.saveSubagent(original: subagent?.name, name: name, description: description, model: chosenModel, writes: writes, tools: chosenTools, prompt: prompt, builtin: builtin)
                dismiss()
            } catch {
                self.error = settingsMessage(error)
            }
            isSaving = false
        }
    }

    private func delete() {
        guard let subagent else { return }
        isSaving = true
        Task {
            do {
                try await model.delete("subagents", name: subagent.name)
                dismiss()
            } catch {
                self.error = settingsMessage(error)
            }
            isSaving = false
        }
    }
}
