import SwiftUI

/// *Preferences*: one group, *PDFs and images*, of Convert on upload and Open on
/// (docs/ios-settings.md § Preferences). A change shows at once and is saved; a refused
/// save puts the control back and says why under the group.
struct SettingsPreferencesPane: View {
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
                .toggleStyle(.switch)
                .disabled(model.autoConvert == nil)
                LabeledContent("settings.preferences.default_view") {
                    Picker("settings.preferences.default_view", selection: Binding(
                        get: { model.defaultView ?? "markdown" },
                        set: { view in Task { await save { await model.setDefaultView(view) } } }
                    )) {
                        Text("settings.preferences.original").tag("original")
                        Text("settings.preferences.markdown").tag("markdown")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.defaultView == nil)
                }
            } header: {
                Text("settings.preferences.title")
                    .settingsHeader()
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsErrorText(message: model.error)
                    Text("settings.preferences.footer")
                        .settingsFooter()
                }
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 280)
        .onAppear { model.sync(from: app.me) }
        .onChange(of: app.me?.defaultView) { model.sync(from: app.me) }
        .onChange(of: app.me?.autoConvert) { model.sync(from: app.me) }
    }

    /// A saved change reads `GET /api/me` again, so the Files screen's size check and a
    /// document's first view follow it at once.
    private func save(_ change: () async -> Bool) async {
        if await change() {
            await app.loadMe()
        }
    }
}
