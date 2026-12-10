import SwiftUI

/// Asked before the first upload that converts and the first message: what goes to the
/// model providers (docs/ios.md § Screens, *The AI notice*).
struct AIConsentSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// What waits for the reader's yes.
    let onAgree: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 28))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("ai.consent.title")
                .font(.system(size: 17, weight: .semibold))
            Text("ai.consent.body")
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Link("account.privacy", destination: app.config.webURL.appending(path: "privacy"))
                .font(.system(size: 13))
            HStack {
                Spacer()
                Button("ai.consent.later") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("ai.consent.agree") {
                    app.agreeToAI()
                    onAgree()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(app.me == nil)
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 460)
    }
}
