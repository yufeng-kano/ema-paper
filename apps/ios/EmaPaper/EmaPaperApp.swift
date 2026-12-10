import SwiftUI

@main
struct EmaPaperApp: App {
    #if targetEnvironment(macCatalyst)
    @UIApplicationDelegateAdaptor private var delegate: MacAppDelegate
    #endif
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
        // The menu bar on the Mac, the keyboard's shortcuts on an iPad (docs/mac.md § The Mac
        // shell).
        .commands { AppCommands() }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        #endif

        #if targetEnvironment(macCatalyst)
        // Settings… ⌘, opens its own window on the Mac.
        WindowGroup("settings.title", id: "settings") {
            if let model, model.isSignedIn {
                SettingsView()
                    .environment(model)
                    .macWindow(minWidth: 640, minHeight: 480)
            }
        }
        .defaultSize(width: 760, height: 600)
        .windowResizability(.contentMinSize)
        #endif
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
        .macWindow()
    }
}
