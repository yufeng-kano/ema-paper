import PDFKit
import SwiftUI

/// The PDF pane: the password prompt, the file PDFKit cannot open, and the pages with the
/// find bar, the page indicator and the way back over them (docs/ios-originals.md § The PDF
/// view).
struct PDFOriginalView: View {
    let file: URL
    let controller: OriginalController
    let export: () -> Void
    let quickLook: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var password = ""
    @State private var wrongPassword = false
    /// Bumped on an unlock: `isLocked` is not observed.
    @State private var unlocks = 0
    @FocusState private var passwordFocused: Bool

    var body: some View {
        Group {
            if let opened = controller.pdf, opened.file == file {
                if let document = opened.document {
                    if document.isLocked, unlocks >= 0 {
                        passwordPrompt(document)
                    } else {
                        PDFReader(document: document, controller: controller)
                    }
                } else {
                    StateSheet(systemImage: "doc.badge.exclamationmark", title: Text("originals.pdf.corrupt"), message: Text("originals.pdf.corrupt.body")) {
                        Button("originals.export", action: export).buttonStyle(.borderedProminent)
                        Button("action.quick_look", action: quickLook)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: file) {
            if controller.pdf?.file != file {
                controller.pdf = OpenedPDF(file: file)
            }
        }
    }

    /// The password goes to PDFKit alone: never sent, kept or logged.
    private func passwordPrompt(_ document: PDFDocument) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lock")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("originals.pdf.password.title")
                .font(.headline)
            Text("originals.pdf.password.body")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            SecureField("originals.pdf.password.field", text: $password)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
                .focused($passwordFocused)
                .onSubmit { unlock(document) }
                .accessibilityHint(wrongPassword ? Text("originals.pdf.password.wrong") : Text(verbatim: ""))
            if wrongPassword {
                Text("originals.pdf.password.wrong")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button("originals.pdf.password.open") { unlock(document) }
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { passwordFocused = true }
    }

    private func unlock(_ document: PDFDocument) {
        guard !password.isEmpty else { return }
        if document.unlock(withPassword: password) {
            password = ""
            wrongPassword = false
            unlocks += 1
        } else {
            wrongPassword = true
            passwordFocused = true
            UIAccessibility.post(notification: .announcement, argument: String(localized: "originals.pdf.password.wrong"))
        }
    }
}

/// The pages, with the find bar at the top, and the page indicator and the way back at the foot.
private struct PDFReader: View {
    let document: PDFDocument
    let controller: OriginalController
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    @State private var currentPage = 1
    @State private var pageCount = 0
    @State private var scrolls = 0
    @State private var indicatorShows = false
    @State private var editingPage = false
    @State private var link: LinkTarget?

    struct LinkTarget: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var compact: Bool { sizeClass == .compact }

    private var showsThumbnails: Bool {
        #if targetEnvironment(macCatalyst)
        controller.showsThumbnails ?? true
        #else
        controller.showsThumbnails ?? false
        #endif
    }

    var body: some View {
        let find = controller.find
        PDFKitView(
            document: document,
            controller: controller,
            compact: compact,
            showsThumbnails: showsThumbnails,
            zoomRequest: controller.zoomRequest,
            pendingReveal: controller.pendingReveal,
            pageRequest: controller.pageRequest,
            activeRevealID: controller.activeReveal?.id,
            findStep: find.step,
            findHitCount: find.state.hits.count,
            onPage: { current, total in
                currentPage = current
                pageCount = total
            },
            onScroll: { scrolls += 1 },
            openLink: open
        )
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: compact ? .top : .topTrailing) {
            if find.isPresented {
                FindBar(find: find, focusRequest: controller.findFocusRequest, compact: compact)
                    .padding(compact ? 8 : 12)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if pageCount > 0 {
                    PageIndicator(current: currentPage, total: pageCount, isEditing: $editingPage) { page in
                        controller.go(toPage: page - 1)
                    }
                    .opacity(indicatorShows || editingPage ? 1 : 0)
                    .allowsHitTesting(indicatorShows || editingPage)
                    .animation(.easeOut(duration: 0.25), value: indicatorShows)
                }
                if let back = controller.back {
                    BackPill(label: back.label) { controller.goBack() }
                }
            }
            .padding(.bottom, compact ? 24 : 20)
        }
        .onChange(of: find.query) {
            find.search(find.query, anchorPage: currentPage - 1)
        }
        .onAppear {
            find.attach(document)
            controller.pdfReady = true
        }
        // Shows on a scroll and fades 2 s after the last one.
        .task(id: scrolls) {
            guard scrolls > 0 else { return }
            indicatorShows = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                indicatorShows = false
            }
        }
        #if !targetEnvironment(macCatalyst)
        .sheet(item: $link) { target in
            SafariView(url: target.url).ignoresSafeArea()
        }
        #endif
        .onDisappear {
            controller.pdfReady = false
            if find.isPresented {
                find.close()
            }
        }
    }

    /// A web link opens in the default browser on the Mac, in the in-app browser elsewhere.
    private func open(_ url: URL) {
        #if targetEnvironment(macCatalyst)
        openURL(url)
        #else
        link = LinkTarget(url: url)
        #endif
    }
}
