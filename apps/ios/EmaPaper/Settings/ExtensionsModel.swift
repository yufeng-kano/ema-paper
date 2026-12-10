import Foundation
import Observation

/// The chat agent's skills and subagents (docs/ios-settings.md § Agent, *Skills*,
/// *Subagents*): the two lists, the row toggles, and the editors' saves.
@MainActor
@Observable
final class ExtensionsModel {
    private let api: SettingsAPI
    private let cache: SettingsCache
    private(set) var skills: [Skill] = []
    private(set) var subagents: [Subagent] = []
    var error: String?

    /// A skill's name: what `POST /api/skills` accepts (docs/api.md § Skills and subagents).
    nonisolated static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,63}/) != nil
    }

    init(api: SettingsAPI, cache: SettingsCache) {
        self.api = api
        self.cache = cache
        skills = cache.read(SkillsAnswer.self, SettingsCache.skills)?.skills ?? []
        subagents = cache.read(SubagentsAnswer.self, SettingsCache.subagents)?.subagents ?? []
    }

    func load() async {
        async let skillsRead: Void = loadSkills()
        async let subagentsRead: Void = loadSubagents()
        _ = await (skillsRead, subagentsRead)
    }

    private func loadSkills() async {
        do {
            let (answer, data) = try await api.skills()
            skills = answer.skills
            cache.write(data, SettingsCache.skills)
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    private func loadSubagents() async {
        do {
            let (answer, data) = try await api.subagents()
            subagents = answer.subagents
            cache.write(data, SettingsCache.subagents)
            error = nil
        } catch {
            self.error = settingsMessage(error)
        }
    }

    // MARK: The row toggles

    /// `user_invocable` or `model_invocable`, at once; a refusal puts it back.
    func setSkill(_ name: String, _ field: String, _ value: Bool, _ keyPath: WritableKeyPath<Skill, Bool>) async {
        guard let index = skills.firstIndex(where: { $0.name == name }) else { return }
        let before = skills[index][keyPath: keyPath]
        skills[index][keyPath: keyPath] = value
        do {
            try await api.putExtension("skills", name: name, [field: .bool(value)])
            error = nil
            await loadSkills()
        } catch {
            if let index = skills.firstIndex(where: { $0.name == name }) {
                skills[index][keyPath: keyPath] = before
            }
            self.error = settingsMessage(error)
        }
    }

    // MARK: The editors

    /// Creates (`original` nil) or writes a skill. The answer is the editor's to show: it
    /// stays open on a refusal, which is thrown to it.
    func saveSkill(original: String?, name: String, description: String, argumentHint: String, body: String, userInvocable: Bool, modelInvocable: Bool, builtin: Bool) async throws {
        var fields: [String: JSONValue] = [
            "description": .string(description),
            "argument_hint": .string(argumentHint),
            "body": .string(body),
            "user_invocable": .bool(userInvocable),
            "model_invocable": .bool(modelInvocable),
        ]
        if let original {
            if !builtin && name != original {
                fields["name"] = .string(name)
            }
            try await api.putExtension("skills", name: original, fields)
        } else {
            fields["name"] = .string(name)
            try await api.createExtension("skills", fields)
        }
        await loadSkills()
    }

    func saveSubagent(original: String?, name: String, description: String, model: String?, writes: Bool, tools: [String], prompt: String, builtin: Bool) async throws {
        var fields: [String: JSONValue] = [
            "description": .string(description),
            "model": model.map { JSONValue.string($0) } ?? .null,
            "writes": .bool(writes),
            "tools": .array(Self.canonicalTools(tools, writes: writes).map { JSONValue.string($0) }),
            "prompt": .string(prompt),
        ]
        if let original {
            if !builtin && name != original {
                fields["name"] = .string(name)
            }
            try await api.putExtension("subagents", name: original, fields)
        } else {
            fields["name"] = .string(name)
            try await api.createExtension("subagents", fields)
        }
        await loadSubagents()
    }

    /// Deletes one of the reader's own; on a built-in it removes the edit.
    func delete(_ kind: String, name: String) async throws {
        try await api.deleteExtension(kind, name: name)
        if kind == "skills" {
            await loadSkills()
        } else {
            await loadSubagents()
        }
    }

    /// The tools in the API's order, `bash` only with `writes` (docs/api.md).
    nonisolated static func canonicalTools(_ tools: [String], writes: Bool) -> [String] {
        Subagent.toolNames.filter { tools.contains($0) && (writes || $0 != "bash") }
    }
}
