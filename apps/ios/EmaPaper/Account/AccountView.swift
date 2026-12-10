import SwiftUI

/// The address, the plan and the credits left, the third-party notices and Sign Out
/// (docs/ios.md § Screens).
struct AccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var legalPage: URL?
    @State private var showsDelete = false
    @State private var typedEmail = ""
    @State private var isDeleting = false
    @State private var deleteError: String?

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
                Button("account.privacy") { openLegal(model.config.webURL.appending(path: "privacy")) }
                Button("account.terms") { openLegal(model.config.webURL.appending(path: "terms")) }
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
            if model.me != nil {
                Section {
                    Button("account.delete", role: .destructive) {
                        typedEmail = ""
                        deleteError = nil
                        showsDelete = true
                    }
                }
            }
        }
        #if !targetEnvironment(macCatalyst)
        .sheet(isPresented: Binding(get: { legalPage != nil }, set: { if !$0 { legalPage = nil } })) {
            if let legalPage {
                SafariView(url: legalPage).ignoresSafeArea()
            }
        }
        #endif
        .sheet(isPresented: $showsDelete) {
            NavigationStack {
                Form {
                    Section {
                        Text("account.delete.body")
                    }
                    Section {
                        TextField("account.delete.field", text: $typedEmail)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } footer: {
                        if let deleteError {
                            Text(deleteError).foregroundStyle(.red)
                        }
                    }
                    Section {
                        Button("account.delete", role: .destructive) {
                            isDeleting = true
                            deleteError = nil
                            Task {
                                do {
                                    // A 204 shows the sign-in screen, and this sheet goes with the tab.
                                    try await model.deleteAccount()
                                } catch let refusal as APIError where refusal.type == "subscription_active" {
                                    deleteError = String(localized: "account.delete.subscription_active")
                                } catch let refusal as APIError where refusal.type == "checkout_open" {
                                    deleteError = String(localized: "account.delete.checkout_open")
                                } catch let refusal as APIError where refusal.type == "pay_unavailable" {
                                    deleteError = String(localized: "account.delete.pay_unavailable")
                                } catch {
                                    deleteError = error.localizedDescription
                                }
                                isDeleting = false
                            }
                        }
                        // The address signed in, trimmed and in any letter case, as the web's dialog asks.
                        .disabled(isDeleting || typedEmail.trimmingCharacters(in: .whitespaces).lowercased() != model.me?.user.email.lowercased())
                    }
                }
                .disabled(isDeleting)
                .navigationTitle("account.delete.title")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("action.cancel") { showsDelete = false }
                            .disabled(isDeleting)
                    }
                    if isDeleting {
                        ToolbarItem(placement: .confirmationAction) {
                            ProgressView()
                        }
                    }
                }
            }
            // A request in flight would go on after the reader thought they had backed out.
            .interactiveDismissDisabled(isDeleting)
        }
        .navigationTitle("account.title")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.loadMe() }
    }

    /// The in-app browser on an iPhone and an iPad; the Mac has none, and opens the default
    /// browser (docs/mac.md § Platform).
    private func openLegal(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        openURL(url)
        #else
        legalPage = url
        #endif
    }
}
