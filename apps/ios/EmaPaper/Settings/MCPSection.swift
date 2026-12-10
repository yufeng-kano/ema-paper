import SwiftUI

/// The MCP connector: the endpoint with Copy and the three steps that connect it
/// (docs/ios-settings.md § MCP connector). OAuth, no key to paste.
struct MCPSection: View {
    @Environment(AppModel.self) private var app

    /// The API's own origin: the authorization server protects `APP_URL + /mcp` alone.
    private var endpoint: String {
        app.config.apiURL.appending(path: "mcp").absoluteString
    }

    var body: some View {
        Form {
            Section {
                Text(verbatim: endpoint)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                SettingsCopyButton(text: endpoint)
            } header: {
                HStack {
                    Text("settings.mcp.endpoint")
                    Spacer()
                    Text("settings.mcp.eyebrow")
                        .textCase(nil)
                }
            }
            Section("settings.mcp.how") {
                step(1, "settings.mcp.step1")
                step(2, "settings.mcp.step2")
                step(3, "settings.mcp.step3")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.mcp")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: number.formatted())
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 22, height: 22)
                .background(.fill.secondary, in: Circle())
            Text(text)
        }
        .padding(.vertical, 2)
    }
}
