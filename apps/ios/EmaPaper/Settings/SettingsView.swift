import SwiftUI

/// The settings' seven sections, in the web's order (docs/ios-settings.md § The screen).
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, preferences, account, usage, agent, keys, mcp

    var id: String { rawValue }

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

    var systemImage: String {
        switch self {
        case .general: "gearshape.fill"
        case .preferences: "slider.horizontal.3"
        case .account: "person.fill"
        case .usage: "chart.bar.fill"
        case .agent: "sparkles"
        case .keys: "key.fill"
        case .mcp: "point.3.connected.trianglepath.dotted"
        }
    }

    /// The square behind the glyph, as the system's Settings colours its rows.
    var tint: Color {
        switch self {
        case .general: .gray
        case .preferences: .blue
        case .account: .indigo
        case .usage: .green
        case .agent: .purple
        case .keys: .orange
        case .mcp: .teal
        }
    }
}

/// The settings: a sidebar and a detail in a regular width, a pushed list in a compact one.
/// It brings its own navigation, so a host shows it as a root: a tab, a sheet or a window.
struct SettingsView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @SceneStorage("settings.section") private var selected: SettingsSection = .general

    var body: some View {
        SettingsStoreHost { _ in
            if sizeClass == .compact {
                compact
            } else {
                regular
            }
        }
        .settingsAppearance()
    }

    private var regular: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsSection?>(
                get: { selected },
                set: { if let section = $0 { selected = section } }
            )) {
                ForEach(SettingsSection.allCases) { section in
                    NavigationLink(value: section) {
                        SettingsSectionLabel(section: section)
                    }
                    .tag(section)
                }
            }
            .navigationTitle("settings.title")
            .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 300)
        } detail: {
            NavigationStack {
                SettingsDetail(section: selected)
            }
            // A section's pushed screens belong to it: another section starts at its top.
            .id(selected)
        }
    }

    private var compact: some View {
        NavigationStack {
            List(SettingsSection.allCases) { section in
                NavigationLink(value: section) {
                    SettingsSectionLabel(section: section)
                }
            }
            .navigationTitle("settings.title")
            .navigationDestination(for: SettingsSection.self) { section in
                SettingsDetail(section: section)
            }
        }
    }
}

/// A section's row: its glyph white on a small rounded square of its own colour.
struct SettingsSectionLabel: View {
    let section: SettingsSection

    var body: some View {
        Label {
            Text(section.title)
        } icon: {
            Image(systemName: section.systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(section.tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

/// One section, with no navigation of its own, for a host that has its own.
struct SettingsDetail: View {
    let section: SettingsSection

    var body: some View {
        SettingsStoreHost { store in
            switch section {
            case .general: GeneralSection()
            case .preferences: PreferencesSection(model: store.preferences)
            case .account: AccountView()
            case .usage: UsageSection(model: store.usage)
            case .agent: AgentSection(store: store)
            case .keys: APIKeysSection(model: store.keys)
            case .mcp: MCPSection()
            }
        }
    }
}

/// Hands its content the signed-in account's `SettingsStore`: the one an enclosing host
/// made, else its own. A store is made per user id, so another account gets a new one and
/// the old one's late answers are shown nowhere.
struct SettingsStoreHost<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var inherited: SettingsStore?
    @State private var own: SettingsStore?
    @ViewBuilder let content: (SettingsStore) -> Content

    private var userID: Int? { model.me?.user.id ?? model.cachedUserID }

    var body: some View {
        if let inherited, inherited.userID == userID {
            content(inherited)
        } else if let own, own.userID == userID {
            content(own).environment(own)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: userID) {
                    own = SettingsStore(api: model.api, caches: model.caches, userID: userID)
                }
        }
    }
}
