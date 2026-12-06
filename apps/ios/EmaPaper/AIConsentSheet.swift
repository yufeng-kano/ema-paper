import SwiftUI

/// Shown before the first upload and the first message: what goes to the model providers
/// (docs/ios.md § Screens, *The AI notice*).
struct AIConsentSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "sparkles")
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("ai.consent.title")
                        .font(.title2.bold())
                    Text("ai.consent.body")
                    Link("account.privacy", destination: app.config.webURL.appending(path: "privacy"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        app.agreeToAI()
                        dismiss()
                    } label: {
                        Text("ai.consent.agree").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(app.me == nil)
                    Button("ai.consent.later") { dismiss() }
                }
                .controlSize(.large)
                .padding(24)
            }
        }
    }
}
