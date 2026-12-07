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
                    .frame(height: 50)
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
                        Text("signin.google")
                            .font(.title3.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                }
                if !hasNativeSignIn {
                    Button(action: signInOnTheWeb) {
                        Text("signin.continue")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                #if DEBUG
                if hasNativeSignIn {
                    // The dev login of a local stack is on the web sign-in alone.
                    Button("signin.web", action: signInOnTheWeb)
                        .font(.footnote)
                }
                #endif
            }
            .disabled(model.isSigningIn)
        }
        .padding(32)
        .frame(maxWidth: 480)
    }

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
