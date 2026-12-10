import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The Original view: the view picked from the row, the bar's zoom, find and thumbnails, the
/// More menu, export, Quick Look and converting a kept file (docs/ios-originals.md).
struct OriginalPane: View {
    let model: DocumentModel
    let controller: OriginalController
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

    /// The file Quick Look shows.
    @State private var preview: URL?
    @State private var exporting = false
    /// Export was chosen before the file had arrived: the exporter opens when it does.
    @State private var exportsWhenLoaded = false
    @State private var confirmingConvert = false
    @State private var askingConsent = false
    /// The AI notice was shown on the way to a conversion.
    @State private var convertsAfterConsent = false
    @State private var isConverting = false
    @State private var error: String?

    private var source: OriginalSource? { OriginalSource.of(model.document) }
    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        Group {
            if let source {
                content(source, loader: loader(source))
                    .task(id: source.path) {
                        if source.downloadsOnOpen {
                            await loader(source).load()
                        }
                    }
                    .toolbar { toolbar(source, loader: loader(source)) }
                    .fileExporter(
                        isPresented: $exporting,
                        document: loader(source).file.map { OriginalFileDocument(file: $0) },
                        contentType: loader(source).contentType ?? .data,
                        defaultFilename: exportName(loader(source))
                    ) { result in
                        if case .failure(let failure) = result, (failure as? CocoaError)?.code != .userCancelled {
                            error = failure.localizedDescription
                        }
                    }
                    .focusedSceneValue(\.originalCommands, commands(source))
            } else {
                ContentUnavailableView("original.unavailable", systemImage: "doc.questionmark")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.document.status == "failed" {
                Label("originals.parse_failed", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
            }
        }
        .quickLookPreview($preview)
        .alert("originals.convert.title", isPresented: $confirmingConvert) {
            Button("action.cancel", role: .cancel) {}
            Button("originals.convert.confirm") { Task { await convert() } }
        } message: {
            Text(convertMessage)
        }
        .sheet(isPresented: $askingConsent, onDismiss: {
            if convertsAfterConsent, app.hasAIConsent {
                confirmingConvert = true
            }
            convertsAfterConsent = false
        }) {
            AIConsentSheet()
        }
        .alert("error.title", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("action.ok", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func loader(_ source: OriginalSource) -> OriginalLoader {
        controller.loader(for: source, document: model.document, api: app.api, caches: app.caches)
    }

    // MARK: The view

    @ViewBuilder
    private func content(_ source: OriginalSource, loader: OriginalLoader) -> some View {
        switch source.viewer {
        case .pdf, .image:
            switch loader.state {
            case .loaded(let file):
                if source.viewer == .pdf {
                    PDFOriginalView(file: file, controller: controller, export: { export(loader) }, quickLook: { quickLook(loader) })
                } else {
                    ImageOriginalView(file: file, name: model.document.name, controller: controller, export: { export(loader) }, quickLook: { quickLook(loader) })
                }
            case .loading(let fraction):
                DownloadProgress(fraction: fraction) { loader.cancel() }
            case .failed(let failure):
                FailureSheet(failure: failure, title: Text("original.unavailable")) {
                    loader.reset()
                    Task { await loader.load() }
                }
            case .idle:
                DelayedSpinner()
            }
        case .player:
            MediaOriginalView(model: model, source: source, loader: loader, controller: controller, export: { export(loader) }, quickLook: { quickLook(loader) })
                .safeAreaInset(edge: .top, spacing: 0) { downloadBanner(loader) }
        case .text:
            TextOriginalView(source: source)
                .safeAreaInset(edge: .top, spacing: 0) { downloadBanner(loader) }
        case .noPreview:
            noPreview(loader)
        }
    }

    /// A download the reader asked for while the view shows something else: a streamed
    /// video, a text file's first bytes.
    @ViewBuilder
    private func downloadBanner(_ loader: OriginalLoader) -> some View {
        if case .loading(let fraction) = loader.state {
            HStack(spacing: 12) {
                if let fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("action.cancel") { loader.cancel() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    @ViewBuilder
    private func noPreview(_ loader: OriginalLoader) -> some View {
        let title = Text("originals.no_preview.title")
        let message = Text("originals.no_preview.body")
        switch loader.state {
        case .idle:
            StateSheet(systemImage: glyph, title: title, message: message) {
                Button { Task { await loader.load() } } label: { downloadLabel }
                    .buttonStyle(.borderedProminent)
            }
        case .loading(let fraction):
            DownloadProgress(fraction: fraction) { loader.cancel() }
        case .loaded(let file):
            StateSheet(systemImage: glyph, title: title, message: message) {
                Button("action.quick_look") { preview = file }
                    .buttonStyle(.borderedProminent)
                ShareLink(item: file) { Label("action.share", systemImage: "square.and.arrow.up") }
                Button("originals.export") { exporting = true }
            }
        case .failed(let failure):
            FailureSheet(failure: failure, title: title) {
                loader.reset()
                Task { await loader.load() }
            }
        }
    }

    private var downloadLabel: Text {
        if let size = model.document.sizeBytes {
            Text("originals.download.size \(OriginalFacts.size(size))")
        } else {
            Text("originals.download")
        }
    }

    /// The file's own glyph, by its type.
    private var glyph: String {
        guard let type = OriginalKind.type(name: model.document.name, mediaType: model.document.mediaType) else {
            return "doc"
        }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .html) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .font) { return "textformat" }
        return "doc"
    }

    // MARK: The bar

    @ToolbarContentBuilder
    private func toolbar(_ source: OriginalSource, loader: OriginalLoader) -> some ToolbarContent {
        let zooms = (source.viewer == .pdf || source.viewer == .image) && loader.file != nil && !compact
        let isPDF = source.viewer == .pdf && controller.pdfReady
        if zooms {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("originals.zoom.out", systemImage: "minus.magnifyingglass") { controller.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)
                zoomMenu(source)
                Button("originals.zoom.in", systemImage: "plus.magnifyingglass") { controller.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)
                    // ⌘= zooms in too, on a layout where + needs Shift.
                    .background {
                        // Keys with no button of their own: shortcuts inside the level's menu
                        // only act while it is open.
                        HStack {
                            Button("originals.zoom.in") { controller.zoomIn() }
                                .keyboardShortcut("=", modifiers: .command)
                            Button("originals.zoom.actual_size") { controller.zoomToActualSize() }
                                .keyboardShortcut("0", modifiers: .command)
                        }
                        .opacity(0)
                        .accessibilityHidden(true)
                    }
            }
        }
        if isPDF, !compact {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("originals.find", systemImage: "magnifyingglass") { controller.showFind() }
                    .keyboardShortcut("f", modifiers: .command)
                Toggle(isOn: Binding(get: { thumbnailsShown }, set: { controller.showsThumbnails = $0 })) {
                    Label("originals.thumbnails", systemImage: "sidebar.leading")
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            moreMenu(source, loader: loader)
        }
    }

    private var thumbnailsShown: Bool {
        #if targetEnvironment(macCatalyst)
        controller.showsThumbnails ?? true
        #else
        controller.showsThumbnails ?? false
        #endif
    }

    /// The level, which opens fit and the presets with the current one ticked; a fit ticks
    /// only the fit, a level between presets nothing.
    private func zoomMenu(_ source: OriginalSource) -> some View {
        let scale = controller.zoomScale
        let selection = Binding<Int>(
            get: {
                guard let scale else { return -2 }
                if controller.isFit { return -1 }
                let percent = Zoom.percent(scale)
                return Zoom.presets.contains { Zoom.percent($0) == percent } ? percent : -2
            },
            set: { tag in
                if tag == -1 {
                    controller.zoomToFit()
                } else if tag > 0 {
                    controller.zoom(.scale(Double(tag) / 100))
                }
            }
        )
        return Menu {
            Picker("originals.zoom", selection: selection) {
                Text(source.viewer == .pdf ? LocalizedStringKey("originals.zoom.fit_width") : LocalizedStringKey("originals.zoom.fit_window")).tag(-1)
                Divider()
                ForEach(Zoom.presets, id: \.self) { preset in
                    Text(preset.formatted(.percent.precision(.fractionLength(0)))).tag(Zoom.percent(preset))
                }
            }
            .pickerStyle(.inline)
            Button("originals.zoom.actual_size") { controller.zoomToActualSize() }
        } label: {
            if let scale {
                Text(scale.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            } else {
                Text(verbatim: "–")
            }
        }
        .accessibilityLabel(scale.map { level in
            controller.isFit
                ? Text("originals.zoom.level.fit \(level.formatted(.percent.precision(.fractionLength(0))))")
                : Text("originals.zoom.level \(level.formatted(.percent.precision(.fractionLength(0))))")
        } ?? Text("originals.zoom"))
    }

    // MARK: More

    /// Built when it opens (docs/ios-originals.md § The More menu).
    private func moreMenu(_ source: OriginalSource, loader: OriginalLoader) -> some View {
        Menu {
            Section {
                facts(source, loader: loader)
            } header: {
                Text(model.document.kind == "file" ? LocalizedStringKey("originals.facts.file") : LocalizedStringKey("originals.facts.parse"))
            }
            if model.document.kind == "file", source.viewer == .pdf || source.viewer == .image {
                Section {
                    Button("originals.convert", systemImage: "doc.text") { startConvert() }
                        .disabled(!canConvert || isConverting)
                    if app.me != nil, !canConvert {
                        Text("originals.convert.not_accepted")
                    }
                }
            }
            viewItems(source, loader: loader)
            Section {
                Button("originals.export", systemImage: "square.and.arrow.down") { export(loader) }
                    .disabled(loader.isLoading)
                if let file = loader.file {
                    ShareLink(item: file) { Label("originals.share", systemImage: "square.and.arrow.up") }
                    Button("action.quick_look", systemImage: "eye") { preview = file }
                    #if targetEnvironment(macCatalyst)
                    Button("originals.open_default", systemImage: "arrow.up.forward.app") { openURL(file) }
                    #endif
                } else if !source.downloadsOnOpen {
                    Button("originals.download", systemImage: "arrow.down.circle") { Task { await loader.load() } }
                        .disabled(loader.isLoading)
                }
            }
        } label: {
            Label("originals.more", systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder
    private func facts(_ source: OriginalSource, loader: OriginalLoader) -> some View {
        let document = model.document
        if let kind = OriginalFacts.kind(loader.contentType) {
            Text("originals.facts.kind \(kind)")
        }
        if source.viewer == .image || source.viewer == .player, let size = controller.pixelSize, let dimensions = OriginalFacts.dimensions(size) {
            Text("originals.facts.dimensions \(dimensions)")
        }
        if source.viewer == .player, let seconds = controller.duration, let duration = OriginalFacts.duration(seconds) {
            Text("originals.facts.duration \(duration)")
        }
        if source.viewer == .pdf, let pages = controller.pdf?.document?.pageCount ?? document.pageCount, pages > 0 {
            Text("originals.facts.pages \(pages)")
        }
        if let bytes = document.sizeBytes {
            Text("originals.facts.size \(OriginalFacts.size(bytes))")
        }
        if let created = document.createdAt {
            Text("originals.facts.added \(created.formatted(date: .abbreviated, time: .shortened))")
        }
        Text("originals.facts.location \(OriginalFacts.location(path: document.path) ?? String(localized: "originals.facts.location.root"))")
    }

    /// What the view on screen offers in More: find and fit on an iPhone, the image's
    /// multiples of fit there, the thumbnails elsewhere.
    @ViewBuilder
    private func viewItems(_ source: OriginalSource, loader: OriginalLoader) -> some View {
        let isPDF = source.viewer == .pdf && controller.pdfReady
        if compact, isPDF {
            Section {
                Button("originals.find", systemImage: "magnifyingglass") { controller.showFind() }
                Button("originals.zoom.fit_width", systemImage: "arrow.left.and.right") { controller.zoomToFit() }
            }
        } else if compact, source.viewer == .image, loader.file != nil {
            Section {
                Button("originals.zoom.fit_window") { controller.zoomToFit() }
                Button("originals.zoom.multiple \(2)") { controller.zoom(.fitMultiple(2)) }
                Button("originals.zoom.multiple \(3)") { controller.zoom(.fitMultiple(3)) }
                Button("originals.zoom.multiple \(5)") { controller.zoom(.fitMultiple(5)) }
            }
        }
    }

    // MARK: Export and Quick Look

    /// The bytes downloaded, never a copy PDFKit re-wrote; downloaded first when not here.
    private func export(_ loader: OriginalLoader) {
        if loader.file != nil {
            exporting = true
            return
        }
        exportsWhenLoaded = true
        Task {
            await loader.load()
            if exportsWhenLoaded, loader.file != nil {
                exporting = true
            }
            exportsWhenLoaded = false
        }
    }

    private func quickLook(_ loader: OriginalLoader) {
        if let file = loader.file {
            preview = file
            return
        }
        Task {
            await loader.load()
            preview = loader.file
        }
    }

    /// The exporter adds the extension of the type it is given; with none known, the name
    /// keeps its own.
    private func exportName(_ loader: OriginalLoader) -> String {
        let name = model.document.name
        return loader.contentType == nil ? name : (name as NSString).deletingPathExtension
    }

    private func commands(_ source: OriginalSource) -> OriginalCommands {
        var find: (@MainActor () -> Void)?
        if source.viewer == .pdf {
            find = { controller.showFind() }
        }
        return OriginalCommands(
            zoomIn: { controller.zoomIn() },
            zoomOut: { controller.zoomOut() },
            actualSize: { controller.zoomToActualSize() },
            fit: { controller.zoomToFit() },
            find: find
        )
    }

    // MARK: Converting

    /// The parse agent takes the file's type (`accepted_media_types` of `GET /api/me`).
    private var canConvert: Bool {
        guard let limits = app.me?.limits else { return false }
        let mediaType = model.document.mediaType
            ?? OriginalKind.type(name: model.document.name, mediaType: nil)?.preferredMIMEType
        return mediaType.map { limits.acceptedMediaTypes.contains($0) } ?? false
    }

    private var convertMessage: String {
        let document = model.document
        let facts = [
            document.name,
            OriginalFacts.kind(OriginalKind.type(name: document.name, mediaType: document.mediaType)),
            document.sizeBytes.map(OriginalFacts.size),
        ].compactMap { $0 }.joined(separator: " · ")
        return facts + "\n\n" + String(localized: "originals.convert.body")
    }

    /// The AI notice first, the first time on this device and account.
    private func startConvert() {
        if app.hasAIConsent {
            confirmingConvert = true
        } else {
            convertsAfterConsent = true
            askingConsent = true
        }
    }

    private func convert() async {
        isConverting = true
        defer { isConverting = false }
        do {
            try await app.api.convert(documentID: model.documentID, view: "markdown")
        } catch {
            self.error = error.localizedDescription
            return
        }
        // The row is a running parse now: the document shows its progress until it opens.
        await app.library?.load()
        await model.load()
    }
}

/// The original's bytes for the system's exporter, read from the downloaded file.
struct OriginalFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.item] }

    let file: URL

    init(file: URL) {
        self.file = file
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: file, options: [])
    }
}

/// What the View menu's zoom and find items act on: the original in the focused window.
extension FocusedValues {
    @Entry var originalCommands: OriginalCommands?
}
