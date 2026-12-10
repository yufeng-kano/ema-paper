import Foundation
import Observation

/// The app's theme: the system's, or light or dark whatever it says.
enum SettingsTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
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

