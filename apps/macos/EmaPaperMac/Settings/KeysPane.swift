import SwiftUI

/// *API Keys*: the active keys, newest first, each revoked after asking, and the REST
/// example (docs/ios-settings.md § API keys). The app creates no key: `POST /api/keys` takes
/// the signed-in web session alone, so a leaked app token cannot mint a credential that
/// outlives it. The keys are not cached.
struct SettingsKeysPane: View {
    @Environment(AppModel.self) private var app
    let model: APIKeysModel
    @State private var revoking: APIKeySummary?

    private var curlExample: String {
        let parse = app.config.apiURL.appending(path: "v1/parse").absoluteString
        return "curl -X POST \(parse) \\\n  -H \"Authorization: Bearer sr_your_api_key\" \\\n  -F file=@document.pdf"
    }

    var body: some View {
        Form {
            Section {
                if model.keys.isEmpty {
                    if model.hasLoaded {
                        // Text, not a link: the app links to no page of the web app.
                        VStack(alignment: .leading, spacing: 3) {
                            Text("settings.keys.empty")
                            Text("settings.keys.empty.detail")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    } else if model.error == nil {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    }
                }
                ForEach(model.keys.sorted { $0.createdAt > $1.createdAt }) { key in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: key.name)
                                Text(verbatim: "\(key.prefix)…")
                                    .font(.system(size: 11).monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(verbatim: meta(key))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        SettingsDestructiveButton(title: "settings.keys.revoke") { revoking = key }
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button("settings.keys.revoke", systemImage: "xmark.circle", role: .destructive) { revoking = key }
                    }
                }
            } header: {
                Text("settings.keys.active")
                    .settingsHeader()
            } footer: {
                SettingsErrorText(message: model.error)
            }
            // The example with Copy beside it, as the MCP endpoint has it.
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Text(verbatim: curlExample)
                        .font(.system(size: 11).monospaced())
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsCopyButton(text: curlExample)
                }
                .padding(.vertical, 2)
            } header: {
                Text("settings.keys.rest")
                    .settingsHeader()
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 420)
        .confirmationDialog("settings.keys.revoke.title", isPresented: Binding(
            get: { revoking != nil },
            set: { if !$0 { revoking = nil } }
        ), presenting: revoking) { key in
            Button("settings.keys.revoke", role: .destructive) {
                Task { await model.revoke(key.id) }
            }
            Button("action.cancel", role: .cancel) {}
        } message: { key in
            Text("settings.keys.revoke.message \(key.name)")
        }
        .task { await model.load() }
    }

    private func meta(_ key: APIKeySummary) -> String {
        let created = String(localized: "settings.keys.created_at \(key.createdAt.settingsDay)")
        let used = key.lastUsedAt.map { String(localized: "settings.keys.last_used \($0.formatted(date: .abbreviated, time: .shortened))") }
            ?? String(localized: "settings.keys.never_used")
        return "\(created) · \(used)"
    }
}
