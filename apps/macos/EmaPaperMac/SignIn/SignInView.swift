import AuthenticationServices
import SwiftUI

/// The sign-in (docs/mac.md § Screens, *Sign in*): the mark, a sentence, and Sign in with
/// Apple and Sign in with Google as the deployment configures them, else *Sign in* on the
/// server's own page. The flows are the iOS app's (docs/ios.md § Signing in).
struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.colorScheme) private var colorScheme
    /// The nonce of the Apple sheet that is open, whose hash its request carried.
    @State private var appleNonce = Nonce()

    private var hasNativeSignIn: Bool {
        model.config.signInWithApple || model.google != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Image("Mark")
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text("app.name")
                .font(.system(size: 22, weight: .semibold))
                .padding(.top, 16)
            Text("signin.tagline")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: Self.columnWidth)
                .padding(.top, 6)
            VStack(spacing: 10) {
                if model.config.signInWithApple {
                    SignInWithAppleButton(.signIn) { request in
                        appleNonce = Nonce()
                        request.requestedScopes = [.email]
                        request.nonce = appleNonce.hashed
                    } onCompletion: { result in
                        signInWithApple(result)
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(height: Self.buttonHeight)
                    // The system button keeps the style it was made with: a theme change makes it anew.
                    .id(colorScheme)
                }
                if model.google != nil {
                    Button(action: signInWithGoogle) { googleLabel }
                        .buttonStyle(.plain)
                }
                if !hasNativeSignIn {
                    Button(action: signInOnTheServer) {
                        Text("signin.continue").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .frame(width: Self.columnWidth)
            .padding(.top, 32)
            .disabled(model.isSigningIn)
            if let error = model.error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Self.columnWidth)
                    .padding(.top, 14)
            }
            Spacer()
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The background reaches under the title bar, whose own background is asked hidden,
        // so the window can read as one surface.
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        // The window's content alone (docs/mac.md § Screens, *Sign in*): the name is the
        // window's for the Window menu, not drawn again in an empty title bar.
        .navigationTitle(Text("app.name"))
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    /// Google's own button in its branding guidelines' neutral theme, the G on a light grey
    /// fill with no border, in light and dark alike, beside Apple's black or white one. It is
    /// as tall and as round as Apple's (App Review guideline 4.8), its label at the size and
    /// weight of Apple's. The guidelines keep the G's size fixed to the button's; it is drawn
    /// smaller here, near Apple's logo, so the two read as one pair.
    private var googleLabel: some View {
        HStack(spacing: 6) {
            Image("GoogleG")
                .resizable()
                .frame(width: 11, height: 11)
                .accessibilityHidden(true)
            Text("signin.google")
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255))
        .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
        .background(Color(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF2 / 255), in: RoundedRectangle(cornerRadius: Self.buttonRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Self.buttonRadius, style: .continuous))
    }

    /// The column the buttons stand in (docs/mac.md § Screens, *Sign in*).
    private static let columnWidth: CGFloat = 320
    /// Apple's button on the Mac keeps its own height, 30 pt, whatever frame it is given, and
    /// its own corners: Google's takes both.
    private static let buttonHeight: CGFloat = 30
    private static let buttonRadius: CGFloat = 6

    private func signInWithGoogle() {
        Task {
            await model.signInWithGoogle { url, scheme in
                try await webAuthenticationSession.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
            }
        }
    }

    private func signInOnTheServer() {
        Task {
            // The scheme the authorization server redirects to, from the configured URI.
            let scheme = URL(string: model.config.redirectURI)?.scheme ?? ""
            await model.signIn { url in
                try await webAuthenticationSession.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
            }
        }
    }

    private func signInWithApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard
                let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                let identityToken = credential.identityToken.map({ String(decoding: $0, as: UTF8.self) })
            else {
                model.error = String(localized: "error.signin_failed", table: "Core")
                return
            }
            let code = credential.authorizationCode.map { String(decoding: $0, as: UTF8.self) }
            let nonce = appleNonce
            Task {
                await model.signInWithApple(identityToken: identityToken, authorizationCode: code, nonce: nonce)
            }
        case .failure(let error as ASAuthorizationError) where error.code == .canceled:
            return  // the reader closed the sheet
        case .failure:
            model.error = String(localized: "error.signin_failed", table: "Core")
        }
    }
}
