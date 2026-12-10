import SwiftUI

/// The Mac app (docs/mac.md): the main window, a document's own window, the Settings
/// window and the menu bar.
@main
struct EmaPaperMacApp: App {
    /// Nil while the app is only the host of its unit tests: they make their own models on
    /// stubs, and the host must not read the Keychain, the caches or the network of the app
    /// installed under the same bundle id.
    @State private var model: AppModel? = {
        guard NSClassFromString("XCTestCase") == nil else {
            return nil
        }
        let config = AppConfig(bundle: .main)
        return AppModel(config: config, session: URLSession(configuration: .ephemeral), secrets: KeychainStore(service: KeychainStore.service(for: config)))
    }()

    var body: some Scene {
        WindowGroup(id: "main") {
            if let model {
                RootView()
                    .environment(model)
                    .task { await model.watchSignOut() }
            }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands { MacCommands() }

        // *Open in New Window*: a document in a window of its own (docs/mac.md § Windows and
        // menus).
        WindowGroup(id: "document", for: Int.self) { $documentID in
            if let model, let documentID, let library = model.library {
                DocumentWindow(documentID: documentID, library: library)
                    .environment(model)
            }
        }
        .defaultSize(width: 980, height: 760)
        .windowToolbarStyle(.unified)

        Settings {
            if let model {
                SettingsWindow()
                    .environment(model)
            }
        }
    }
}

/// The main window's content: the sign-in, or the library once signed in.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let library = model.library {
                MainWindow(library: library)
            } else {
                SignInView()
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .settingsAppearance()
    }
}
