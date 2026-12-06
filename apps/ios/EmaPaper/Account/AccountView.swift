import SwiftUI

/// The address, the plan and the credits left, links to the web app for what the app
/// leaves to it, and Sign Out (docs/ios.md § Screens).
struct AccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            if let me = model.me {
                Section {
                    LabeledContent("account.email", value: me.user.email)
                    // The server names a plan by its id (`pro`): shown as a name.
                    LabeledContent("account.plan", value: me.plan.localizedCapitalized)
                    LabeledContent("account.credits", value: me.creditsRemaining.formatted(.number.precision(.fractionLength(0...2))))
                }
            } else if let error = model.error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
            }
            Section {
                Button("account.open_web") {
                    openURL(model.config.webURL)
                }
            } footer: {
                Text("account.open_web.footer")
            }
            Section {
                Button("account.sign_out", role: .destructive) {
                    Task { await model.signOut() }
                }
            }
        }
        .navigationTitle("account.title")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.loadMe() }
    }
}
