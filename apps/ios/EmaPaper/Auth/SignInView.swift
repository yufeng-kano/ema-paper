import SwiftUI

/// The mark, one sentence, *Continue with Google* (docs/ios.md § Screens).
struct SignInView: View {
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
            Button {
            } label: {
                Text("signin.continue")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: 480)
    }
}

#Preview {
    SignInView()
}
