import SwiftUI

/// The address, the plan and the credits left, the third-party notices and Sign Out
/// (docs/ios.md § Screens).
struct AccountView: View {
    @Environment(AppModel.self) private var model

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
                NavigationLink("account.acknowledgements") {
                    ScrollView {
                        // The repository's notices, bundled as they are.
                        Text(verbatim: Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: nil)
                            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding()
                    }
                    .navigationTitle("account.acknowledgements")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            Section {
                Button("account.sign_out", role: .destructive) {
                    Task { await model.signOut() }
                }
            }
        }
        .navigationTitle("account.title")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.loadMe() }
    }
}
