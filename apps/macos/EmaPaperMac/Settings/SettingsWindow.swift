import SwiftUI

/// The sections of the Settings window (docs/mac.md § Windows and menus), in the web's order
/// (docs/ios-settings.md § The screen).
enum SettingsTab: String, CaseIterable, Hashable {
    case general, preferences, account, usage, agent, keys, mcp

    /// The tab the next opening of Settings shows: the account menu's *Usage* asks for it.
    /// It is observed, so a Settings window already open turns to it as well.
    @MainActor static var requested: SettingsTab? {
        get { SettingsRequest.shared.tab }
        set { SettingsRequest.shared.tab = newValue }
    }
}

/// Where `SettingsTab.requested` is kept: an observed value, which a static property alone
/// is not.
@MainActor
@Observable
private final class SettingsRequest {
    static let shared = SettingsRequest()
    var tab: SettingsTab?
}

/// The app's Settings window, ⌘, (docs/mac.md § Screens, *Settings*; docs/ios-settings.md):
/// the system's settings window with a toolbar tab per section, each a grouped `Form`.
/// It holds the signed-in account's `SettingsStore`, made per user id, so a late answer
/// for another account lands in a store no pane shows.
struct SettingsWindow: View {
    @Environment(AppModel.self) private var app
    /// The open tab; *General* until one was picked or asked for.
    @State private var tab: SettingsTab = .general
    @State private var store: SettingsStore?

    /// Nil while signed out: no store is made and nothing is read.
    private var userID: Int? { app.me?.user.id ?? app.cachedUserID }

    var body: some View {
        TabView(selection: $tab) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                pane(tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        // The open tab's name, as the Settings scene titles its window.
        .navigationTitle(tab.title)
        // The window follows the reader's theme, as the main window does.
        .settingsAppearance()
        .task(id: "\(app.isSignedIn) \(userID.map(String.init) ?? "-")") {
            guard app.isSignedIn else {
                store = nil
                return
            }
            if store == nil || store?.userID != userID {
                store = SettingsStore(api: app.api, caches: app.caches, userID: userID)
            }
        }
        .onChange(of: SettingsRequest.shared.tab, initial: true) {
            if let requested = SettingsRequest.shared.tab {
                tab = requested
                SettingsRequest.shared.tab = nil
            }
        }
    }

    @ViewBuilder
    private func pane(_ tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            SettingsGeneralPane()
        case .account:
            SettingsAccountPane()
        case .mcp:
            SettingsMCPPane()
        case .preferences, .usage, .agent, .keys:
            if !app.isSignedIn {
                SettingsSignedOutPane()
            } else if let store, store.userID == userID {
                switch tab {
                case .preferences: SettingsPreferencesPane(model: store.preferences)
                case .usage: SettingsUsagePane(model: store.usage)
                case .agent: SettingsAgentPane(store: store)
                default: SettingsKeysPane(model: store.keys)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .settingsPane(idealHeight: 320)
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

extension View {
    /// A pane's size in the Settings window, which takes each tab's ideal size: the web's
    /// content width, and a tall pane scrolls inside the height it is given.
    func settingsPane(idealHeight: CGFloat) -> some View {
        frame(width: 680)
            .frame(minHeight: 280, idealHeight: idealHeight, maxHeight: .infinity)
    }
}

/// What a pane bound to the account shows while signed out.
struct SettingsSignedOutPane: View {
    var body: some View {
        Text("settings.signed_out")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .settingsPane(idealHeight: 280)
    }
}
