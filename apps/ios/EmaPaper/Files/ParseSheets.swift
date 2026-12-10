import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// *Retry failed pages…*: the pages a retry sends, the model and what happens (docs/web.md
/// § Parse states, *the retry dialog*). On a failed re-convert it retries the re-convert's.
struct RetrySheet: View {
    let library: LibraryModel
    let documentID: Int
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var pages: DocumentPages?
    @State private var models: [ParseModels.Model] = []
    @State private var settings: ParseAgentSettings.Agent.Settings?
    @State private var chosen: String?
    @State private var images: [Int: UIImage] = [:]
    @State private var error: String?
    @State private var isSending = false

    /// The most pages drawn; the rest are a count.
    static let tilesMax = 12

    private var document: Library.Document? { library.document(documentID) }
    private var isReconvert: Bool { document?.status == "succeeded" && document?.reconvert?.status == "failed" }
    private var failedPages: Int { (isReconvert ? document?.reconvert?.failedPages : document?.failedPages) ?? 0 }
    private var missing: [DocumentPages.Page] { pages?.missing ?? [] }

    /// The fallback, else the model the failed pages last ran on or the job's while the
    /// catalog lists it, else the parse agent's own.
    private var model: String? {
        if let chosen {
            return chosen
        }
        let offered = { (id: String?) -> Bool in id.map { id in models.contains { $0.id == id } } ?? false }
        if let fallback = settings?.fallbackModel, !fallback.isEmpty {
            return fallback
        }
        let jobModel = isReconvert ? document?.reconvert?.model : document?.model
        return [missing.first { $0.model != nil }?.model, jobModel].first(where: offered) ?? settings?.model
    }

    /// What a retry sends, and when the document opens.
    private var note: LocalizedStringKey {
        switch (failedPages > 0, isReconvert) {
        case (true, false): "files.retry.note"
        case (true, true): "files.retry.note_reconvert"
        case (false, false): "files.retry.note_whole"
        case (false, true): "files.retry.note_reconvert_whole"
        }
    }

    private var submitTitle: Text {
        if missing.count == 1, let only = missing.first {
            return Text("files.retry.submit_one \(only.page)")
        }
        return missing.isEmpty ? Text("files.retry.submit") : Text("files.retry.submit_many \(missing.count)")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let pages {
                    if !pages.missing.isEmpty {
                        Section("files.retry.pages") {
                            ForEach(pages.missing.prefix(Self.tilesMax)) { page in
                                HStack(spacing: 12) {
                                    Group {
                                        if let image = images[page.page] {
                                            Image(uiImage: image).resizable().scaledToFit()
                                        } else {
                                            Color.secondary.opacity(0.1)
                                        }
                                    }
                                    .frame(width: 56, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("files.retry.page \(page.page)")
                                        Text(reason(page)).font(.footnote).foregroundStyle(.secondary)
                                        if let model = page.model {
                                            Text(verbatim: model).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .task { await loadImage(page.page) }
                            }
                            if pages.missing.count > Self.tilesMax {
                                Text("files.retry.more \(pages.missing.count - Self.tilesMax)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if let jobError = isReconvert ? document?.reconvert?.error : document?.error, !jobError.isEmpty {
                        // The job's own error when no page carries one.
                        Section {
                            Text(verbatim: jobError).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ProgressView()
                }
                // No page missing sends no page to a model: there is no model to pick.
                if failedPages > 0, !models.isEmpty {
                    Section {
                        Picker("files.retry.model", selection: Binding(get: { model ?? "" }, set: { chosen = $0 })) {
                            ForEach(models) { model in
                                Text(verbatim: model.name ?? model.id).tag(model.id)
                            }
                        }
                    }
                }
                Section {
                    Text(note)
                    Text("files.retry.charge").foregroundStyle(.secondary)
                }
                .font(.footnote)
                if let error {
                    Section {
                        Text(verbatim: error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(failedPages > 0 ? Text("files.retry.title") : Text("files.retry.title_whole"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        submit()
                    } label: {
                        submitTitle
                    }
                    .disabled(isSending || pages == nil)
                }
            }
            .task { await load() }
        }
        .interactiveDismissDisabled(isSending)
    }

    private func reason(_ page: DocumentPages.Page) -> LocalizedStringKey {
        if page.status == "pending" {
            return "files.retry.not_reached"
        }
        switch page.reason {
        case "blocked": return "files.reason.blocked"
        case "cut off": return "files.reason.cut_off"
        case "upstream call failed": return "files.reason.upstream"
        case "rate limited": return "files.reason.rate_limited"
        case "payment": return "files.reason.payment"
        case "render failed": return "files.reason.render"
        case "the image could not be decoded": return "files.reason.image"
        // A reason the app has no words for reads as the API wrote it.
        default: return LocalizedStringKey(page.reason ?? "")
        }
    }

    private func load() async {
        do {
            pages = try await app.api.pages(documentID: documentID)
        } catch {
            self.error = error.localizedDescription
            pages = DocumentPages(pages: [])
        }
        // Without the catalog and the settings the server's default still retries.
        models = ((try? await app.api.parseModels())?.data ?? []).sorted { $0.id < $1.id }
        settings = try? await app.api.parseAgentSettings()
    }

    private func loadImage(_ page: Int) async {
        guard images[page] == nil, let data = try? await app.api.pageImage(documentID: documentID, page: page) else { return }
        images[page] = UIImage(data: data)
    }

    private func submit() {
        isSending = true
        error = nil
        Task {
            let sent = await library.retry(documentID, model: failedPages > 0 ? model : nil)
            isSending = false
            if sent {
                dismiss()
            } else {
                // A failure shows here, in the sheet that asked.
                error = library.error
                library.error = nil
            }
        }
    }
}

/// *Re-convert…*: the model, from the parse agent's catalog with its own selected, and what
/// happens to the version open now and to edits (docs/web.md § Parse states).
struct ReconvertSheet: View {
    let library: LibraryModel
    let documentID: Int
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ParseModels.Model] = []
    @State private var model: String?
    @State private var error: String?
    @State private var isSending = false

    var body: some View {
        NavigationStack {
            Form {
                if !models.isEmpty {
                    Picker("files.retry.model", selection: Binding(get: { model ?? "" }, set: { model = $0 })) {
                        ForEach(models) { model in
                            Text(verbatim: model.name ?? model.id).tag(model.id)
                        }
                    }
                }
                Section {
                    Text("files.reconvert.note").font(.footnote)
                }
                if let error {
                    Section {
                        Text(verbatim: error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("files.reconvert.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("files.reconvert.submit") {
                        isSending = true
                        error = nil
                        Task {
                            let sent = await library.reconvert(documentID, model: model)
                            isSending = false
                            if sent {
                                dismiss()
                            } else {
                                error = library.error
                                library.error = nil
                            }
                        }
                    }
                    .disabled(isSending)
                }
            }
            .task {
                models = ((try? await app.api.parseModels())?.data ?? []).sorted { $0.id < $1.id }
                let own = (try? await app.api.parseAgentSettings())?.model
                if model == nil {
                    model = own.flatMap { own in models.contains { $0.id == own } ? own : nil } ?? models.first?.id
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }
}

/// *Convert to Markdown…* on a kept PDF or image: its name, kind and size, and what
/// converting does (docs/web.md § Opening a file, *Convert to document…*).
struct ConvertSheet: View {
    let library: LibraryModel
    let documentID: Int
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var isSending = false

    var body: some View {
        NavigationStack {
            Form {
                if let document = library.document(documentID) {
                    Section {
                        LabeledContent("files.name", value: document.name)
                        if let type = document.mediaType.flatMap({ UTType(mimeType: $0) }), let kind = type.localizedDescription {
                            LabeledContent("files.kind", value: kind)
                        }
                        if let bytes = document.sizeBytes {
                            LabeledContent("files.size", value: Int64(bytes).formatted(.byteCount(style: .file)))
                        }
                    }
                }
                Section {
                    Text("files.convert.note").font(.footnote)
                }
                if let error {
                    Section {
                        Text(verbatim: error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("files.convert.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("files.convert.submit") {
                        isSending = true
                        error = nil
                        Task {
                            let sent = await library.convert(documentID)
                            isSending = false
                            if sent {
                                // The row is a queued parse now; it opens once it succeeds.
                                library.autoOpen = documentID
                                dismiss()
                            } else {
                                error = library.error
                                library.error = nil
                            }
                        }
                    }
                    .disabled(isSending)
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }
}
