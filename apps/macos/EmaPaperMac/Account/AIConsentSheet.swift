import SwiftUI

/// Asked before the first upload that converts and the first message: what goes to the
/// model providers (docs/ios.md § Screens, *The AI notice*). Laid out as the settings'
/// question sheets are: a symbol in the secondary colour, the title at 17 pt semibold, the
/// text at 13 pt, and the buttons at the right of the foot (docs/mac.md § Design).
struct AIConsentSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// What waits for the reader's yes.
    let onAgree: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "sparkles")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("ai.consent.title")
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 12)
            Text("ai.consent.body")
                .font(.system(size: 13))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Link("account.privacy", destination: app.config.webURL.appending(path: "privacy"))
                .font(.system(size: 13))
                .padding(.top, 12)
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
            .padding(.top, 20)
        }
        .padding(20)
        .frame(width: 460)
    }
}
