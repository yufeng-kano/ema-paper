import SwiftUI

/// The sections of the Settings window (docs/mac.md § Windows and menus).
enum SettingsTab: String, CaseIterable, Hashable {
    case general, preferences, account, usage, agent, keys, mcp

    /// The tab the next opening of Settings shows: the account menu's *Usage* asks for it.
    @MainActor static var requested: SettingsTab?
}

/// The app's Settings window, ⌘, (docs/mac.md § Screens, *Settings*): a toolbar tab per
/// section (built in its own step).
struct SettingsWindow: View {
    @Environment(AppModel.self) private var app
    @State private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                Text(verbatim: tab.rawValue)
                    .frame(width: 560, height: 360)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .onAppear {
            if let requested = SettingsTab.requested {
                tab = requested
                SettingsTab.requested = nil
            }
        }
    }
}

extension SettingsTab {
    var title: LocalizedStringKey {
        switch self {
        case .general: "settings.section.general"
        case .preferences: "settings.section.preferences"
        case .account: "settings.section.account"
        case .usage: "settings.section.usage"
        case .agent: "settings.section.agent"
        case .keys: "settings.section.keys"
        case .mcp: "settings.section.mcp"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .preferences: "slider.horizontal.3"
        case .account: "person.crop.circle"
        case .usage: "chart.bar"
        case .agent: "sparkles"
        case .keys: "key"
        case .mcp: "point.3.connected.trianglepath.dotted"
        }
    }
}
