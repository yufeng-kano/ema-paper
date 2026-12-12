import SwiftUI

/// *General*: the theme, the language and the reader's body margins (docs/ios-settings.md
/// § General).
struct SettingsGeneralPane: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @AppStorage(ReaderMargins.storageKey) private var margins = ReaderMargins.standard.rawValue

    /// The account the theme is kept for, the one `.settingsAppearance()` reads: none while
    /// signed out, or before the account is known.
    private var userID: Int? { app.isSignedIn ? app.me?.user.id ?? app.cachedUserID : nil }

    /// The language the app shows, in that language's own name.
    private var languageName: String {
        guard let code = Bundle.main.preferredLocalizations.first else { return "" }
        return Locale(identifier: code).localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }

    var body: some View {
        Form {
            Section {
                // Signed out, or before the account is known, the theme is the system's and
                // the group's foot says why.
                LabeledContent("settings.theme") {
                    Picker("settings.theme", selection: Binding(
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
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(userID == nil)
                }
                // The Mac keeps a per-app language under Language & Region in System Settings;
                // the app has no language list of its own.
                LabeledContent("settings.language") {
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                            openURL(url)
                        }
                    } label: {
                        // The glyph of what leaves the app, as the Account tab's web pages have it.
                        HStack(spacing: 4) {
                            Text(verbatim: languageName)
                            Image(systemName: "arrow.up.forward.app")
                                .imageScale(.small)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("settings.appearance")
                    .settingsHeader()
            } footer: {
                VStack(alignment: .leading, spacing: 3) {
                    // On the condition that disables Theme: signed out, or signed in while
                    // the account is not read yet (or could not be).
                    if !app.isSignedIn {
                        Text("settings.theme.signed_out")
                    } else if userID == nil {
                        Text("settings.theme.loading")
                    }
                    Text("settings.language.footer_mac")
                }
                .settingsFooter()
            }
            Section {
                LabeledContent("settings.margins") {
                    Picker("settings.margins", selection: Binding(
                        get: { ReaderMargins(stored: margins) },
                        set: { margins = $0.rawValue }
                    )) {
                        ForEach(ReaderMargins.allCases) { step in
                            Text(step.title).tag(step)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            } header: {
                Text("settings.reader")
                    .settingsHeader()
            } footer: {
                Text("settings.margins.footer")
                    .settingsFooter()
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 330)
    }
}

extension View {
    /// A group's title over its box: 11 pt semibold in the secondary colour, as the sidebar's
    /// sections (docs/mac.md § Design, *Type*). What stands at its right takes the regular
    /// weight.
    func settingsHeader() -> some View {
        font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    /// A group's line under its box, at the Mac's secondary size.
    func settingsFooter() -> some View {
        font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
