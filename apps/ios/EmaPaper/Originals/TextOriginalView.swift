import SwiftUI
import UIKit

/// A text file's first 256 KiB, monospaced, selectable, read with one `Range` request
/// (docs/ios-originals.md § The text view).
struct TextOriginalView: View {
    let source: OriginalSource
    @Environment(AppModel.self) private var app

    private enum Phase: Equatable {
        case loading
        case loaded(String, cutNote: String?)
        case failed(OriginalFailure)
    }

    @State private var phase = Phase.loading

    var body: some View {
        Group {
            switch phase {
            case .loading:
                DelayedSpinner()
            case .loaded(let text, let note):
                SelectableText(text: text, note: note)
                    .ignoresSafeArea(edges: .bottom)
            case .failed(let failure):
                FailureSheet(failure: failure, title: Text("originals.text.failed")) {
                    Task { await load() }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        phase = .loading
        do {
            let prefix = try await app.api.prefix(source.path, limit: TextPreview.limit)
            let note = prefix.isCut ? String(localized: "originals.text.cut \(OriginalFacts.size(TextPreview.limit))") : nil
            phase = .loaded(TextPreview.decode(prefix.data), cutNote: note)
        } catch {
            phase = .failed(OriginalFailure(error))
        }
    }
}

/// A read-only `UITextView`: it draws a long text quickly, and selects and copies it.
private struct SelectableText: UIViewRepresentable {
    let text: String
    let note: String?

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .secondarySystemBackground
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)
        view.dataDetectorTypes = []
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let metrics = UIFontMetrics(forTextStyle: .callout)
        let base = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let font = metrics.scaledFont(for: UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
        if let note {
            content.append(NSAttributedString(string: "\n\n" + note, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel,
            ]))
        }
        if view.attributedText != content {
            view.attributedText = content
        }
    }
}
