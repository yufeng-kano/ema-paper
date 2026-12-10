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
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            Text("app.name")
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.4)
                .padding(.top, 18)
            Text("signin.tagline")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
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
            .frame(width: 280)
            .padding(.top, 28)
            .disabled(model.isSigningIn)
            if let error = model.error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .padding(.top, 14)
            }
            Spacer()
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(Text("app.name"))
    }

    /// Google's own button (its sign-in branding guidelines): the G on white with a grey
    /// border, or on near-black in the dark, as tall and as round as Apple's beside it.
    private var googleLabel: some View {
        let dark = colorScheme == .dark
        return HStack(spacing: 8) {
            Image("GoogleG")
                .resizable()
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
            Text("signin.google")
                .font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(dark ? Color(red: 0xE3 / 255, green: 0xE3 / 255, blue: 0xE3 / 255) : Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255))
        .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
        .background(dark ? Color(red: 0x13 / 255, green: 0x13 / 255, blue: 0x14 / 255) : .white, in: RoundedRectangle(cornerRadius: Self.buttonRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Self.buttonRadius)
                .strokeBorder(dark ? Color(red: 0x8E / 255, green: 0x91 / 255, blue: 0x8F / 255) : Color(red: 0x74 / 255, green: 0x77 / 255, blue: 0x75 / 255), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: Self.buttonRadius))
    }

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
