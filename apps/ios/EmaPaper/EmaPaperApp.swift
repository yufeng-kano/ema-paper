import SwiftUI

@main
struct EmaPaperApp: App {
    /// Nil while the app is only the host of its unit tests: they make their own models on
    /// stubs, and the host must not read the Keychain, the caches or the network of the
    /// app installed under the same bundle id.
    @State private var model: AppModel? = {
        guard NSClassFromString("XCTestCase") == nil else {
            return nil
        }
        let config = AppConfig(bundle: .main)
        return AppModel(config: config, session: URLSession(configuration: .ephemeral), secrets: KeychainStore(service: KeychainStore.service(for: config)))
    }()

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView()
                    .environment(model)
                    .task { await model.watchSignOut() }
            }
        }
        // The keyboard's shortcuts on an iPad (docs/ios.md § Keyboard and commands).
        .commands { AppCommands() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// This window's commands: the screens claim them, the menu bar sends them.
    @State private var router = CommandRouter()

    var body: some View {
        Group {
            if let library = model.library {
                FilesView(library: library)
            } else {
                SignInView()
            }
        }
        .environment(router)
        .focusedSceneValue(\.commandRouter, router)
        // The reader's theme (docs/ios-settings.md § General).
        .settingsAppearance()
    }
}
