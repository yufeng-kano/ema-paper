import SwiftUI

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
    /// The signed-in reader's theme (docs/ios-settings.md § General), on each window's root.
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
