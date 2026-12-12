import SwiftUI

/// *Account*: the reader signed in, the plan and the credits left, the legal pages, the
/// third-party notices, Sign Out and Delete Account (docs/ios-settings.md § Account,
/// docs/ios.md § Screens, *Account*). The legal pages open in the default browser.
struct SettingsAccountPane: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var showsNotices = false
    @State private var showsDelete = false

    var body: some View {
        Form {
            if let me = app.me {
                Section {
                    // The initial on a chip, as the sidebar's account row draws it.
                    HStack(spacing: 12) {
                        let name = me.user.name?.isEmpty == false ? me.user.name! : me.user.email
                        Text(verbatim: String(name.prefix(1)).uppercased())
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Color.chip, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: name)
                                .font(.system(size: 13, weight: .semibold))
                            Text(verbatim: me.user.email)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                    // The server names a plan by its id (`pro`): shown as a name.
                    LabeledContent("account.plan", value: me.plan.localizedCapitalized)
                    LabeledContent("account.credits", value: me.creditsRemaining.settingsCredits)
                }
            } else if !app.isSignedIn {
                Section {
                    Text("settings.signed_out")
                        .foregroundStyle(.secondary)
                }
            } else if let error = app.error {
                Section {
                    SettingsErrorText(message: error)
                    Button("action.retry") { Task { await app.loadMe() } }
                }
            } else {
                Section {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                }
            }
            Section {
                row("account.privacy", symbol: "arrow.up.forward") {
                    openURL(app.config.webURL.appending(path: "privacy"))
                }
                row("account.terms", symbol: "arrow.up.forward") {
                    openURL(app.config.webURL.appending(path: "terms"))
                }
                row("account.acknowledgements", symbol: "chevron.right") {
                    showsNotices = true
                }
            }
            if app.isSignedIn {
                Section {
                    // Sign Out at the right, where a group's action stands; Delete Account
                    // apart at the left, in red.
                    HStack {
                        SettingsDestructiveButton(title: "account.delete") { showsDelete = true }
                            .disabled(app.me == nil)
                        Spacer()
                        Button("account.sign_out") {
                            Task { await app.signOut() }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 420)
        .sheet(isPresented: $showsNotices) {
            SettingsNoticesSheet()
        }
        .sheet(isPresented: $showsDelete) {
            SettingsDeleteAccountSheet()
        }
    }

    /// A row that opens something: the label at the left, where it goes at the right.
    private func row(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The repository's `THIRD_PARTY_NOTICES`, which the app bundles, since the licences of
/// what the document view bundles ask that their text go with every copy.
private struct SettingsNoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("account.acknowledgements")
                .settingsSheetTitle()
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                Text(verbatim: Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: nil)
                    .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
                    .font(.system(size: 11).monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("action.done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .settingsSheetFoot()
        }
        .frame(width: 620, height: 520)
    }
}

/// *Delete Account* as the web's dialog has it (docs/web.md § Deleting the account): what
/// goes, the address signed in typed to confirm, and a destructive button disabled until it
/// matches, trimmed and in any letter case. A 204 leaves as Sign Out leaves; a refusal shows
/// here, and the sheet cannot be closed while the request runs.
struct SettingsDeleteAccountSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var typedEmail = ""
    @State private var isDeleting = false
    @State private var error: String?

    private var matches: Bool {
        guard let email = app.me?.user.email else { return false }
        return typedEmail.trimmingCharacters(in: .whitespaces).lowercased() == email.lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 24))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text("account.delete.title")
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 12)
            Text("account.delete.body")
                .font(.system(size: 13))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            TextField("account.delete.field", text: $typedEmail)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .disabled(isDeleting)
                .padding(.top, 16)
            SettingsErrorText(message: error)
                .padding(.top, 8)
            HStack {
                if isDeleting {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isDeleting)
                SettingsDestructiveButton(title: "account.delete") { delete() }
                    .disabled(isDeleting || !matches)
            }
            .padding(.top, 20)
        }
        .padding(20)
        .frame(width: 460)
        // A request in flight would go on after the reader thought they had backed out.
        .interactiveDismissDisabled(isDeleting)
    }

    private func delete() {
        isDeleting = true
        error = nil
        Task {
            do {
                try await app.deleteAccount()
                dismiss()
            } catch let refusal as APIError where refusal.type == "subscription_active" {
                error = String(localized: "account.delete.subscription_active")
            } catch let refusal as APIError where refusal.type == "checkout_open" {
                error = String(localized: "account.delete.checkout_open")
            } catch let refusal as APIError where refusal.type == "pay_unavailable" {
                error = String(localized: "account.delete.pay_unavailable")
            } catch {
                self.error = error.localizedDescription
            }
            isDeleting = false
        }
    }
}
