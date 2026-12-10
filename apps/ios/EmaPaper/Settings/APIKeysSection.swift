import SwiftUI

/// API keys: create with a one-time reveal, the active keys, revoke, and the REST example
/// (docs/ios-settings.md § API keys).
struct APIKeysSection: View {
    @Environment(AppModel.self) private var app
    let model: APIKeysModel
    @State private var asksName = false
    @State private var newName = ""
    @State private var revoking: APIKeySummary?

    private var curlExample: String {
        let parse = app.config.apiURL.appending(path: "v1/parse").absoluteString
        return "curl -X POST \(parse) \\\n  -H \"Authorization: Bearer sr_your_api_key\" \\\n  -F file=@document.pdf"
    }

    var body: some View {
        Form {
            if let revealed = model.revealed {
                Section {
                    Text(verbatim: revealed.key)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .privacySensitive()
                    HStack {
                        SettingsCopyButton(text: revealed.key)
                        Spacer()
                        Button("action.done") { model.dismissReveal() }
                    }
                    .buttonStyle(.bordered)
                } header: {
                    Text("settings.keys.created \(revealed.name)")
                } footer: {
                    Label("settings.keys.created.warning", systemImage: "exclamationmark.triangle")
                }
            }
            Section {
                if model.keys.isEmpty {
                    if model.hasLoaded {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("settings.keys.empty")
                            Text("settings.keys.empty.detail")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else if model.error == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                ForEach(model.keys) { key in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: key.name)
                            Spacer()
                            Text(verbatim: "\(key.prefix)…")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(verbatim: meta(key))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("settings.keys.revoke", role: .destructive) { revoking = key }
                    }
                    .contextMenu {
                        Button("settings.keys.revoke", systemImage: "xmark.circle", role: .destructive) { revoking = key }
                    }
                }
            } header: {
                Text("settings.keys.active")
            } footer: {
                SettingsErrorText(message: model.error)
            }
            Section {
                Text(verbatim: curlExample)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                SettingsCopyButton(text: curlExample)
            } header: {
                Text("settings.keys.rest")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("settings.keys.create", systemImage: "plus") {
                    newName = ""
                    asksName = true
                }
                .disabled(model.isCreating)
            }
        }
        .alert("settings.keys.create", isPresented: $asksName) {
            TextField("settings.keys.name", text: $newName)
                .textInputAutocapitalization(.never)
            Button("action.cancel", role: .cancel) {}
            Button("action.create") {
                let name = String(newName.prefix(255))
                Task { await model.create(name: name) }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("settings.keys.revoke.title", isPresented: Binding(
            get: { revoking != nil },
            set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible, presenting: revoking) { key in
            Button("settings.keys.revoke", role: .destructive) {
                Task { await model.revoke(key.id) }
            }
            Button("action.cancel", role: .cancel) {}
        } message: { key in
            Text("settings.keys.revoke.message \(key.name)")
        }
        .task { await model.load() }
        .refreshable { await model.load() }
        // Leaving the section forgets the plaintext: it is shown once.
        .onDisappear { model.dismissReveal() }
    }

    private func meta(_ key: APIKeySummary) -> String {
        let created = String(localized: "settings.keys.created_at \(key.createdAt.formatted(date: .abbreviated, time: .omitted))")
        let used = key.lastUsedAt.map { String(localized: "settings.keys.last_used \($0.formatted(date: .abbreviated, time: .shortened))") }
            ?? String(localized: "settings.keys.never_used")
        return "\(created) · \(used)"
    }
}
