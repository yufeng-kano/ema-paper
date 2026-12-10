import SwiftUI
import UIKit

/// The app's theme: the system's, or light or dark whatever it says.
enum SettingsTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "settings.theme.system"
        case .light: "settings.theme.light"
        case .dark: "settings.theme.dark"
        }
    }
}

/// The reader's body margins: the web's five steps (docs/web.md § Body margins), kept as
/// raw strings under `reader.margins`, which the document view reads.
enum ReaderMargins: String, CaseIterable, Identifiable {
    case none, narrow, standard, wide, widest

    static let storageKey = "reader.margins"

    var id: String { rawValue }

    /// A stored value that is no step reads as `standard`.
    init(stored: String?) {
        self = stored.flatMap(ReaderMargins.init(rawValue:)) ?? .standard
    }

    var title: LocalizedStringKey {
        switch self {
        case .none: "settings.margins.none"
        case .narrow: "settings.margins.narrow"
        case .standard: "settings.margins.standard"
        case .wide: "settings.margins.wide"
        case .widest: "settings.margins.widest"
        }
    }
}

/// The theme, kept in the app's settings per user id (`settings.theme.<id>`). Observed, so
/// the root view's color scheme follows a pick at once.
@MainActor
@Observable
final class AppearanceSettings {
    static let shared = AppearanceSettings(defaults: .standard)

    private let defaults: UserDefaults
    /// Bumped on every pick: what the views observe, `UserDefaults` not being observable.
    private var revision = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static func key(for userID: Int) -> String { "settings.theme.\(userID)" }

    /// Signed out, or before the account is known, the theme is the system's.
    func theme(for userID: Int?) -> SettingsTheme {
        _ = revision
        guard let userID else { return .system }
        return defaults.string(forKey: Self.key(for: userID)).flatMap(SettingsTheme.init(rawValue:)) ?? .system
    }

    func setTheme(_ theme: SettingsTheme, for userID: Int) {
        defaults.set(theme.rawValue, forKey: Self.key(for: userID))
        revision += 1
    }
}

extension View {
    /// Applies the signed-in reader's theme. The host puts it on its root view, inside the
    /// `AppModel` environment (docs/ios-settings.md § General).
    func settingsAppearance() -> some View {
        modifier(SettingsAppearance())
    }
}

private struct SettingsAppearance: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.preferredColorScheme(AppearanceSettings.shared.theme(for: model.me?.user.id ?? model.cachedUserID).colorScheme)
    }
}

/// Theme, language and the reader's body margins.
struct GeneralSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage(ReaderMargins.storageKey) private var margins = ReaderMargins.standard.rawValue

    private var userID: Int? { model.me?.user.id ?? model.cachedUserID }

    /// The language the app shows, in that language's own name.
    private var languageName: String {
        guard let code = Bundle.main.preferredLocalizations.first else { return "" }
        return Locale(identifier: code).localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }

    var body: some View {
        Form {
            Section {
                SettingsLabeledPicker("settings.theme", selection: Binding(
                    get: { AppearanceSettings.shared.theme(for: userID) },
                    set: { theme in
                        if let userID {
                            AppearanceSettings.shared.setTheme(theme, for: userID)
                        }
                    }
                )) {
                    ForEach(SettingsTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .disabled(userID == nil)
                Button {
                    // The system keeps the per-app language on the app's page of its settings.
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    LabeledContent("settings.language") {
                        HStack(spacing: 4) {
                            Text(verbatim: languageName)
                            Image(systemName: "arrow.up.forward.app")
                                .imageScale(.small)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            } header: {
                Text("settings.appearance")
            } footer: {
                Text("settings.language.footer")
            }
            Section {
                SettingsLabeledPicker("settings.margins", selection: Binding(
                    get: { ReaderMargins(stored: margins) },
                    set: { margins = $0.rawValue }
                )) {
                    ForEach(ReaderMargins.allCases) { step in
                        Text(step.title).tag(step)
                    }
                }
            } header: {
                Text("settings.reader")
            } footer: {
                Text("settings.margins.footer")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.section.general")
        .navigationBarTitleDisplayMode(.inline)
    }
}
