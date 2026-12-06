import AuthenticationServices
import SwiftUI

/// The mark, one sentence, *Continue with Google* (docs/ios.md § Screens).
struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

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
            Button {
                Task {
                    // The scheme the authorization server redirects to, from the configured URI.
                    let scheme = URL(string: model.config.redirectURI)?.scheme ?? ""
                    await model.signIn { url in
                        try await webAuthenticationSession.authenticate(
                            using: url, callback: .customScheme(scheme), additionalHeaderFields: [:]
                        )
                    }
                }
            } label: {
                // The accent is dark in the light appearance and pale in the dark one, so
                // the label takes the background's colour to keep its contrast in both.
                Text("signin.continue")
                    .foregroundStyle(Color(.systemBackground))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isSigningIn)
        }
        .padding(32)
        .frame(maxWidth: 480)
    }
}
