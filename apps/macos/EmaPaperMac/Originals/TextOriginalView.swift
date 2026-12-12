import AppKit
import Quartz
import SwiftUI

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

/// A read-only `NSTextView`: it draws a long text quickly, and selects and copies it.
private struct SelectableText: NSViewRepresentable {
    let text: String
    let note: String?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = true
        view.backgroundColor = .textBackgroundColor
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ])
        if let note {
            content.append(NSAttributedString(string: "\n\n" + note, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        if view.textStorage?.isEqual(to: content) != true {
            view.textStorage?.setAttributedString(content)
        }
    }
}

/// Quick Look's own view of a downloaded file, for a file no other view shows
/// (docs/mac.md § Screens, *Original*).
struct QuickLookView: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.shouldCloseWithWindow = false
        view.previewItem = file as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != file {
            view.previewItem = file as NSURL
        }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }

    /// Fills what it is offered, as the PDF view does.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QLPreviewView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
