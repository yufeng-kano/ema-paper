import SwiftUI

/// The sheets a parse's row opens: retry its failed pages, re-convert it, convert a kept
/// file (web.md § Files — the library, *Parse states*).
enum ParseSheet: Identifiable {
    case retry(Library.Document)
    case reconvert(Library.Document)
    case convert(Library.Document)

    var id: String {
        switch self {
        case .retry(let document): "retry \(document.id)"
        case .reconvert(let document): "reconvert \(document.id)"
        case .convert(let document): "convert \(document.id)"
        }
    }
}

struct ParseSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let sheet: ParseSheet
    let library: LibraryModel
    /// From the Files list: a converted file, or a failed parse retried, opens by itself once
    /// its parse is done, as a single upload does (web.md § Files — the library). A document
    /// open already opens on its own.
    var opensWhenDone = false
    @State private var sending = false

    private var document: Library.Document {
        switch sheet {
        case .retry(let document), .reconvert(let document), .convert(let document): document
        }
    }

    private var title: LocalizedStringKey {
        switch sheet {
        case .retry: (document.failedPages ?? 0) > 0 ? "files.retry.title" : "files.retry.title_whole"
        case .reconvert: "files.reconvert.title"
        case .convert: "files.convert.title"
        }
    }

    private var note: LocalizedStringKey {
        switch sheet {
        case .retry:
            let whole = (document.failedPages ?? 0) == 0
            if document.reconvert != nil {
                return whole ? "files.retry.note_reconvert_whole" : "files.retry.note_reconvert"
            }
            return whole ? "files.retry.note_whole" : "files.retry.note"
        case .reconvert: return "files.reconvert.note"
        case .convert: return "files.convert.note"
        }
    }

    private var submit: LocalizedStringKey {
        switch sheet {
        case .retry: "files.retry.submit"
        case .reconvert: "files.reconvert.submit"
        case .convert: "files.convert.submit"
        }
    }

    /// The title at 13 pt semibold, the document as a row with its symbol, the notes in
    /// secondary text, then the buttons (docs/mac.md § Design, *Type*).
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                Image(systemName: FileRow.symbol(of: document))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(verbatim: document.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(document.name)
            }
            .padding(.top, 12)
            VStack(alignment: .leading, spacing: 6) {
                Text(note)
                if case .retry = sheet {
                    Text("files.retry.charge")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            if let error = library.error {
                Text(verbatim: error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            HStack {
                Spacer()
                Button("action.cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(submit) { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending)
            }
            .padding(.top, 18)
        }
        .padding(20)
        .frame(width: 420)
    }

    private func send() {
        sending = true
        Task {
            let done = switch sheet {
            case .retry(let document): await library.retry(document.id, model: nil)
            case .reconvert(let document): await library.reconvert(document.id, model: nil)
            case .convert(let document): await library.convert(document.id)
            }
            sending = false
            if done {
                if opensWhenDone {
                    switch sheet {
                    case .convert(let document): library.autoOpen = document.id
                    // A failed re-convert's retry leaves its version open: nothing to wait for.
                    case .retry(let document) where document.status == "failed": library.autoOpen = document.id
                    case .retry, .reconvert: break
                    }
                }
                dismiss()
            }
        }
    }
}
