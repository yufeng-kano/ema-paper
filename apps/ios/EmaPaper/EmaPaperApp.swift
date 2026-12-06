import SwiftUI

@main
struct EmaPaperApp: App {
    @State private var model: AppModel = {
        let config = AppConfig(bundle: .main)
        // A grant belongs to the server that issued it: a build pointed at another server
        // keeps its own, and never spends or deletes this one's.
        let service = "\(Bundle.main.bundleIdentifier ?? "EmaPaper") \(config.apiURL.absoluteString)"
        return AppModel(config: config, session: URLSession(configuration: .ephemeral), secrets: KeychainStore(service: service))
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { await model.watchSignOut() }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let library = model.library {
            FilesView(library: library)
        } else {
            SignInView()
        }
    }
}
