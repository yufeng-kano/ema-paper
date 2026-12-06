import SwiftUI

@main
struct EmaPaperApp: App {
    @State private var model = AppModel(
        config: AppConfig(bundle: .main),
        session: URLSession(configuration: .ephemeral),
        secrets: KeychainStore(service: Bundle.main.bundleIdentifier ?? "EmaPaper")
    )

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
                .task { await model.loadMe() }
        } else {
            SignInView()
        }
    }
}
