import SwiftUI

/// *PDFs and images*: Convert on upload and Open on (docs/ios-settings.md § Preferences).
struct PreferencesSection: View {
    @Environment(AppModel.self) private var app
    let model: PreferencesModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { model.autoConvert ?? false },
                    set: { on in Task { await save { await model.setAutoConvert(on) } } }
                )) {
                    Text("settings.preferences.auto_convert")
                    Text("settings.preferences.auto_convert.detail")
                }
                .disabled(model.autoConvert == nil)
                SettingsLabeledPicker("settings.preferences.default_view", selection: Binding(
                    get: { model.defaultView ?? "markdown" },
                    set: { view in Task { await save { await model.setDefaultView(view) } } }
                )) {
                    Text("settings.preferences.original").tag("original")
                    Text("settings.preferences.markdown").tag("markdown")
                }
                .disabled(model.defaultView == nil)
            } header: {
                Text("settings.preferences.title")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsErrorText(message: model.error)
                    Text("settings.preferences.footer")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.preferences")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.sync(from: app.me) }
        .onChange(of: app.me?.defaultView) { model.sync(from: app.me) }
        .onChange(of: app.me?.autoConvert) { model.sync(from: app.me) }
        .refreshable { await app.loadMe() }
    }

    /// A saved change reads `GET /api/me` again, so Files and the document view follow it.
    private func save(_ change: () async -> Bool) async {
        if await change() {
            await app.loadMe()
        }
    }
}
