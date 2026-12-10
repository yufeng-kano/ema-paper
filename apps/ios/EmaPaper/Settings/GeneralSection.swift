import SwiftUI
import UIKit

extension SettingsTheme {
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

extension ReaderMargins {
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
