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
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let sheet: ParseSheet
    let library: LibraryModel
    /// From the Files list: a converted file, or a failed parse retried, opens by itself once
    /// its parse is done, as a single upload does (web.md § Files — the library). A document
    /// open already opens on its own.
    var opensWhenDone = false
    /// The pages a retry sends, once read. A retry that sends no page reads none.
    @State private var pages: DocumentPages?
    @State private var images: [Int: NSImage] = [:]
    /// The pages whose picture could not be read.
    @State private var brokenImages: Set<Int> = []
    @State private var models: [ParseModels.Model] = []
    @State private var settings: ParseAgentSettings.Agent.Settings?
    /// The reader's pick; until there is one, `defaultModel`.
    @State private var chosen: String?
    /// Whether what the sheet reads before it sends has come.
    @State private var loaded = false
    /// This sheet's own failure. The library's error is the Files footer's, and may be older
    /// than the sheet.
    @State private var error: String?
    @State private var sending = false

    /// The most pages drawn; the rest are a count.
    static let tilesMax = 12

    private var document: Library.Document {
        switch sheet {
        case .retry(let document), .reconvert(let document), .convert(let document): document
        }
    }

    /// A failed re-convert's retry: the pages, error and model are the re-convert's.
    private var isReconvert: Bool {
        document.status == "succeeded" && document.reconvert?.status == "failed"
    }

    /// How many pages a retry sends, as the row counts them.
    private var failedPages: Int {
        (isReconvert ? document.reconvert?.failedPages : document.failedPages) ?? 0
    }

    private var missing: [DocumentPages.Page] { pages?.missing ?? [] }

    /// A retry that sends pages and a re-convert run on a model the reader picks; a retry that
    /// sends no page has none to pick.
    private var picksModel: Bool {
        switch sheet {
        case .retry: failedPages > 0
        case .reconvert: true
        case .convert: false
        }
    }

    /// What the sheet sends until the reader picks another; nil is the server's default.
    /// A retry: the parse agent's fallback, else the model a failed page last ran on or the
    /// job's while the catalog lists it, else the parse agent's own. A re-convert: the parse
    /// agent's own (web.md § Parse states).
    private var defaultModel: String? {
        switch sheet {
        case .retry:
            if let fallback = settings?.fallbackModel, !fallback.isEmpty {
                return fallback
            }
            let jobModel = isReconvert ? document.reconvert?.model : document.model
            let offered = [missing.first { $0.model != nil }?.model, jobModel].compactMap { $0 }.first { id in
                models.contains { $0.id == id }
            }
            return offered ?? settings?.model
        case .reconvert: return settings?.model
        case .convert: return nil
        }
    }

    private var model: String? { chosen ?? defaultModel }

    /// The job's own error when no page carries one: something ended it before any page did,
    /// or its format check failed after every page.
    private var jobError: String? {
        guard failedPages == 0 || (pages != nil && !missing.contains { $0.reason != nil }) else { return nil }
        let error = isReconvert ? document.reconvert?.error : document.error
        return error?.isEmpty == false ? error : nil
    }

    /// The title, by the count of the pages a retry sends.
    var title: LocalizedStringKey {
        switch sheet {
        case .retry: failedPages > 0 ? "files.retry.title" : "files.retry.title_whole"
        case .reconvert: "files.reconvert.title"
        case .convert: "files.convert.title"
        }
    }

    /// What a retry sends and when the document opens; what a re-convert or a conversion does.
    var note: LocalizedStringKey {
        switch sheet {
        case .retry:
            switch (failedPages > 0, isReconvert) {
            case (true, false): "files.retry.note"
            case (true, true): "files.retry.note_reconvert"
            case (false, false): "files.retry.note_whole"
            case (false, true): "files.retry.note_reconvert_whole"
            }
        case .reconvert: "files.reconvert.note"
        case .convert: "files.convert.note"
        }
    }

    /// *Retry page N* or *Retry N pages* once the pages are read, *Retry* when none is missing.
    private var submit: Text {
        switch sheet {
        case .retry:
            if missing.count == 1, let only = missing.first {
                return Text("files.retry.submit_one \(only.page)")
            }
            return missing.isEmpty ? Text("files.retry.submit") : Text("files.retry.submit_many \(missing.count)")
        case .reconvert: return Text("files.reconvert.submit")
        case .convert: return Text("files.convert.submit")
        }
    }

    /// Laid out as the AI notice that may come before it: the title at 17 pt semibold, the
    /// document as a row with the Files list's icon for it, then what the sheet asks and its
    /// notes at 13 pt, then the buttons, 460 pt wide (docs/mac.md § Design, *Type*). A retry
    /// that sends pages shows them as tiles over the model; a re-convert shows the model.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
            HStack(spacing: 8) {
                FileIcon(row: FileRow(document: document))
                Text(verbatim: document.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(document.name)
            }
            .font(.system(size: 13))
            .padding(.top, 10)
            VStack(alignment: .leading, spacing: 10) {
                if let jobError {
                    Text(verbatim: jobError)
                        .foregroundStyle(.red)
                }
                if case .retry = sheet, failedPages > 0 {
                    if pages == nil {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else if !missing.isEmpty {
                        tiles
                        if missing.count > Self.tilesMax {
                            Text("files.retry.more \(missing.count - Self.tilesMax)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if picksModel, loaded {
                    modelPicker
                }
                Text(note)
                if case .retry = sheet {
                    Text("files.retry.charge")
                }
                if let error {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                }
            }
            .font(.system(size: 13))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            HStack {
                Spacer()
                // A send under way finishes here: its failure is this sheet's to show.
                Button("action.cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(sending)
                Button { send() } label: { submit }
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending || !loaded)
            }
            .padding(.top, 20)
        }
        .padding(20)
        .frame(width: 460)
        .task { await load() }
    }

    /// The pages a retry sends, four to a row in a well: each as the original shows it, its
    /// number, why it failed and on which model. Past a row and a half they scroll, the next
    /// row's pictures cut at the well's foot, so the buttons stay on the screen.
    private var tiles: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4), alignment: .leading, spacing: 12) {
                ForEach(missing.prefix(Self.tilesMax)) { page in
                    VStack(alignment: .leading, spacing: 2) {
                        Color(nsColor: .textBackgroundColor)
                            .aspectRatio(3 / 4, contentMode: .fit)
                            .overlay {
                                if let image = images[page.page] {
                                    Image(nsImage: image)
                                        .resizable()
                                        .scaledToFit()
                                } else if brokenImages.contains(page.page) {
                                    Image(systemName: "photo")
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .overlay { Rectangle().strokeBorder(Color(nsColor: .separatorColor)) }
                            .padding(.bottom, 4)
                        Text("files.retry.page \(page.page)")
                            .fontWeight(.semibold)
                        reason(page)
                            .foregroundStyle(.red)
                        if let model = page.model {
                            Text(verbatim: model)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(model)
                        }
                    }
                    .font(.system(size: 11))
                    .accessibilityElement(children: .combine)
                    .task { await loadImage(page.page) }
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 280)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
        .accessibilityLabel("files.retry.pages")
    }

    /// The catalog's models, the one the sheet would send first when the catalog does not
    /// list it, and the server's default when it would send none. Both stay while another
    /// model is picked, so the sheet's own can be picked again.
    private var modelPicker: some View {
        Picker("files.retry.model", selection: Binding(get: { model }, set: { chosen = $0 })) {
            if defaultModel == nil {
                Text("agent.model.default").tag(String?.none)
            }
            if let defaultModel, !models.contains(where: { $0.id == defaultModel }) {
                Text(verbatim: defaultModel).tag(String?.some(defaultModel))
            }
            ForEach(models) { choice in
                Text(verbatim: choice.name ?? choice.id).tag(String?.some(choice.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(sending)
    }

    private func reason(_ page: DocumentPages.Page) -> Text {
        if page.status == "pending" {
            return Text("files.retry.not_reached")
        }
        switch page.reason {
        case "blocked": return Text("files.reason.blocked")
        case "cut off": return Text("files.reason.cut_off")
        case "upstream call failed": return Text("files.reason.upstream")
        case "rate limited": return Text("files.reason.rate_limited")
        case "payment": return Text("files.reason.payment")
        case "render failed": return Text("files.reason.render")
        case "the image could not be decoded": return Text("files.reason.image")
        // A reason the app has no words for reads as the API wrote it.
        default: return Text(verbatim: page.reason ?? "")
        }
    }

    /// A retry that sends pages reads them, and it and a re-convert read the catalog and the
    /// parse agent's settings; without those the server's default still runs.
    private func load() async {
        if case .retry = sheet, failedPages > 0 {
            do {
                pages = try await app.api.pages(documentID: document.id)
            } catch {
                self.error = error.localizedDescription
                pages = DocumentPages(pages: [])
            }
        }
        if picksModel {
            models = (try? await app.api.parseModels())?.data ?? []
            settings = try? await app.api.parseAgentSettings()
        }
        loaded = true
    }

    /// A tile's picture. A tile scrolled out of the well cancels its read, which failed
    /// nothing: the tile reads it again when it shows.
    private func loadImage(_ page: Int) async {
        guard images[page] == nil, !brokenImages.contains(page) else { return }
        if let data = try? await app.api.pageImage(documentID: document.id, page: page), let image = NSImage(data: data) {
            images[page] = image
        } else if !Task.isCancelled {
            brokenImages.insert(page)
        }
    }

    private func send() {
        // A second Return or click can come before the disabled button is drawn: one send,
        // as each one spends the account's credits.
        guard !sending else { return }
        sending = true
        error = nil
        Task {
            let done = switch sheet {
            // A retry that sends no page names no model.
            case .retry(let document): await library.retry(document.id, model: failedPages > 0 ? model : nil)
            case .reconvert(let document): await library.reconvert(document.id, model: model)
            case .convert(let document): await library.convert(document.id)
            }
            sending = false
            guard done else {
                // The failure shows here, in the sheet that asked, and not again in the footer.
                error = library.error
                library.error = nil
                return
            }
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
