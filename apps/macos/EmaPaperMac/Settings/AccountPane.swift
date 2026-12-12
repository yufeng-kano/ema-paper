import SwiftUI

/// *Account*: the reader signed in with Sign Out, the plan and the credits left; the legal
/// pages and the third-party notices; Delete Account in a group of its own, last
/// (docs/ios-settings.md § Account, docs/mac.md § Windows and menus). The legal pages open
/// in the default browser.
struct SettingsAccountPane: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var showsNotices = false
    @State private var showsDelete = false

    var body: some View {
        Form {
            Section {
                if let me = app.me {
                    // The initial on a chip, as the sidebar's account row draws it. An account
                    // with no name, as Sign in with Apple often leaves one, shows its address
                    // alone, as the web does: once, not as a name and again under it.
                    HStack(spacing: 12) {
                        let name = me.user.name.flatMap { $0.isEmpty ? nil : $0 }
                        Text(verbatim: String((name ?? me.user.email).prefix(1)).uppercased())
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Color.chip, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            if let name {
                                Text(verbatim: name)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(verbatim: me.user.email)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            } else {
                                Text(verbatim: me.user.email)
                                    .font(.system(size: 13, weight: .semibold))
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer()
                        signOutButton
                    }
                    .padding(.vertical, 4)
                    // The server names a plan by its id (`pro`): shown as a name.
                    LabeledContent("account.plan", value: me.plan.localizedCapitalized)
                    LabeledContent("account.credits", value: me.creditsRemaining.settingsCredits)
                } else if !app.isSignedIn {
                    Text("settings.signed_out")
                        .foregroundStyle(.secondary)
                } else if let error = app.error {
                    SettingsErrorText(message: error)
                    HStack {
                        Button("action.retry") { Task { await app.loadMe() } }
                        Spacer()
                        signOutButton
                    }
                } else {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Spacer()
                        signOutButton
                    }
                }
            } header: {
                Text("settings.section.account")
                    .settingsHeader()
            }
            Section {
                webRow("account.privacy", path: "privacy")
                webRow("account.terms", path: "terms")
                // A push button at the row's right, as System Settings opens a sheet from a
                // row: no glyph, which would say it leaves the app or goes deeper.
                LabeledContent("account.acknowledgements") {
                    Button("account.acknowledgements.show") { showsNotices = true }
                }
            } header: {
                Text("account.legal")
                    .settingsHeader()
            }
            if app.isSignedIn {
                Section {
                    HStack {
                        Spacer()
                        SettingsDestructiveButton(title: "account.delete.open") { showsDelete = true }
                            .disabled(app.me == nil)
                    }
                } footer: {
                    Text("account.delete.footer")
                        .settingsFooter()
                }
            }
        }
        .formStyle(.grouped)
        .settingsPane(idealHeight: 450)
        .sheet(isPresented: $showsNotices) {
            SettingsNoticesSheet()
        }
        .sheet(isPresented: $showsDelete) {
            SettingsDeleteAccountSheet()
        }
    }

    private var signOutButton: some View {
        Button("account.sign_out") {
            Task { await app.signOut() }
        }
    }

    /// A page of the web app that opens in the browser: the label at the left, the glyph of
    /// what leaves the app at the right, the one General's Language row has.
    private func webRow(_ title: LocalizedStringKey, path: String) -> some View {
        Button {
            openURL(app.config.webURL.appending(path: path))
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.forward.app")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The notices of what the Mac app bundles from others (`ThirdPartyNotices.txt`: SwiftMath,
/// iosMath and SwiftMath's math fonts), whose licences ask that their text go with every
/// copy. The file holds no words of the app's: each section is named by the package or the
/// licence, in the system font, and its notices and licence texts keep their own line breaks
/// in a monospaced face.
struct SettingsNoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// The file's sections: a line starting `# ` opens one and names it, and the lines after
    /// are its notices and licence texts.
    static let sections: [(title: String, text: String)] = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
              let file = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        var sections: [(title: String, text: [String])] = []
        for line in file.components(separatedBy: "\n") {
            if line.hasPrefix("# ") {
                sections.append((String(line.dropFirst(2)), []))
            } else if !sections.isEmpty {
                sections[sections.count - 1].text.append(line)
            }
        }
        return sections.map { ($0.title, $0.text.joined(separator: "\n").trimmingCharacters(in: .newlines)) }
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("account.acknowledgements")
                .settingsSheetTitle()
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("account.acknowledgements.intro")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Self.sections, id: \.title) { section in
                        Text(verbatim: section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.top, 24)
                            .padding(.bottom, 8)
                        // The texts are wrapped at 90 columns at most, which fit the sheet:
                        // they are not wrapped again.
                        Text(verbatim: section.text)
                            .font(.system(size: 11).monospaced())
                            .lineSpacing(1)
                            .fixedSize()
                    }
                }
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
        .frame(width: 680, height: 560)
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

    /// The address signed in; empty only before the account is read, when Delete Account
    /// is disabled.
    private var email: String { app.me?.user.email ?? "" }

    private var matches: Bool {
        !email.isEmpty && typedEmail.trimmingCharacters(in: .whitespaces).lowercased() == email.lowercased()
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
            // The address to type, said in full, and again as the field's placeholder.
            Text("account.delete.confirm \(email)")
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            TextField(email, text: $typedEmail)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .disabled(isDeleting)
                .padding(.top, 8)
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
