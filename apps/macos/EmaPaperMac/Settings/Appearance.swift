import SwiftUI

extension SettingsTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// The app's appearance for the theme; nil gives it back to the system.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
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
    /// The signed-in reader's theme (docs/ios-settings.md § General), on each window's root.
    func settingsAppearance() -> some View {
        modifier(SettingsAppearance())
    }
}

private struct SettingsAppearance: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        // Signed out the theme is the system's, as General shows it.
        let theme = AppearanceSettings.shared.theme(for: model.isSignedIn ? model.me?.user.id ?? model.cachedUserID : nil)
        // The app's appearance, not each window's `preferredColorScheme`: a window kept the last
        // scheme set once *System* asked for nil again, and stayed dark on a light Mac.
        content.onChange(of: theme, initial: true) {
            NSApp.appearance = theme.appearance
        }
    }
}
