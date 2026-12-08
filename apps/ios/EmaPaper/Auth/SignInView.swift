import AuthenticationServices
import SwiftUI

/// The mark, one sentence, Apple's and Google's buttons as the deployment configures them,
/// else *Sign in* on the web (docs/ios.md § Screens).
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
        VStack(spacing: 24) {
            Spacer()
            Image("Mark")
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("app.name")
                .font(.largeTitle.bold())
            Text("signin.tagline")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            if let error = model.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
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
                    .clipShape(RoundedRectangle(cornerRadius: Self.buttonRadius))
                }
                if model.google != nil {
                    Button {
                        Task {
                            await model.signInWithGoogle { url, scheme in
                                try await webAuthenticationSession.authenticate(
                                    using: url, callback: .customScheme(scheme), additionalHeaderFields: [:]
                                )
                            }
                        }
                    } label: {
                        googleLabel
                    }
                    .buttonStyle(.plain)
                }
                if !hasNativeSignIn {
                    Button(action: signInOnTheWeb) {
                        Text("signin.continue")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .disabled(model.isSigningIn)
        }
        .padding(32)
        .frame(maxWidth: 480)
    }

    /// Google's own button (its sign-in branding guidelines): the G on white with a grey
    /// border, or on near-black in dark mode, as tall and as round as Apple's beside it.
    private var googleLabel: some View {
        let dark = colorScheme == .dark
        return HStack(spacing: 8) {
            Image("GoogleG")
                .resizable()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text("signin.google")
                .font(.system(size: 19, weight: .semibold))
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

    private static let buttonHeight: CGFloat = 50
    private static let buttonRadius: CGFloat = 12

    private func signInOnTheWeb() {
        Task {
            // The scheme the authorization server redirects to, from the configured URI.
            let scheme = URL(string: model.config.redirectURI)?.scheme ?? ""
            await model.signIn { url in
                try await webAuthenticationSession.authenticate(
                    using: url, callback: .customScheme(scheme), additionalHeaderFields: [:]
                )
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
                model.error = String(localized: "error.signin_failed")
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
            model.error = String(localized: "error.signin_failed")
        }
    }
}
