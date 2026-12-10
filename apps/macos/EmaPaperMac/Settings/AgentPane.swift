import SwiftUI

/// *Agent* (docs/ios-settings.md § Agent).
struct SettingsAgentPane: View {
    let store: SettingsStore

    var body: some View {
        Form {}
            .formStyle(.grouped)
            .settingsPane(idealHeight: 640)
    }
}
