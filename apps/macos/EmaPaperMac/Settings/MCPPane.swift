import SwiftUI

/// *MCP Connector*: the endpoint with Copy, and the web's three steps that connect it
/// (docs/ios-settings.md § MCP connector). OAuth, no key to paste.
struct SettingsMCPPane: View {
    @Environment(AppModel.self) private var app

    /// The API's own origin: the authorization server protects `APP_URL + /mcp` alone.
    private var endpoint: String {
        app.config.apiURL.appending(path: "mcp").absoluteString
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Text(verbatim: endpoint)
                        .font(.system(size: 12).monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    SettingsCopyButton(text: endpoint)
                }
            } header: {
                HStack {
                    Text("settings.mcp.endpoint")
                    Spacer()
                    Text("settings.mcp.eyebrow")
                        .fontWeight(.regular)
                }
                .settingsHeader()
            }
            Section {
                let steps: [LocalizedStringKey] = ["settings.mcp.step1", "settings.mcp.step2", "settings.mcp.step3"]
                ForEach(steps.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: (index + 1).formatted())
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .frame(width: 20, height: 20)
                            .background(Color.chip, in: Circle())
                        Text(steps[index])
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("settings.mcp.how")
                    .settingsHeader()
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 400)
    }
}
