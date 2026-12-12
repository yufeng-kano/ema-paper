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
        let model = AppModel(config: config, session: URLSession(configuration: .ephemeral), secrets: KeychainStore(service: KeychainStore.service(for: config)))
        // For the app's life, not a window's: the main window can close while the app and a
        // document's own window stay. The token store's sign-out stream ends for good once
        // its one reader is cancelled.
        Task { await model.watchSignOut() }
        Task { await model.pollParses() }
        return model
    }()

    var body: some Scene {
        WindowGroup(id: "main") {
            if let model {
                RootView()
                    .environment(model)
            }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands { MacCommands(app: model) }

        // *Open in New Window*: a document in a window of its own (docs/mac.md § Windows and
        // menus).
        WindowGroup(id: "document", for: Int.self) { $documentID in
            if let model {
                DocumentWindowRoot(documentID: documentID)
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

/// A document's own window, while the reader is signed in. Signing out closes it: the
/// document is the account's, and the next account would find it gone.
private struct DocumentWindowRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.controlActiveState) private var activeState
    let documentID: Int?

    var body: some View {
        if let documentID, let library = model.library {
            DocumentWindow(documentID: documentID, library: library)
                // The main window, which reads these otherwise, may be closed: the library
                // when none was read yet, and the account while it has never answered.
                .task {
                    if library.library == nil {
                        await library.load()
                    }
                }
                .task(id: activeState == .inactive) {
                    guard activeState != .inactive, model.me == nil else { return }
                    await model.loadMeUntilAnswered()
                }
                .onAppear { model.noteOpened(documentID) }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}

extension AppModel {
    /// The library read again every `interval` while any parse or re-convert is on its way
    /// (docs/ios.md § Screens, *Files*), for the app's life: a document's own window waits
    /// on it as the main window does, and either may be the only one open.
    func pollParses(every interval: Duration = .seconds(2)) async {
        for await parsing in Observations({ self.library?.isParsing == true }) where parsing {
            while let library, library.isParsing, !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await library.load()
            }
        }
    }
}
