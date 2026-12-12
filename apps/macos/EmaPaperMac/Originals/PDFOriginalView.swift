import PDFKit
import SwiftUI

/// The PDF pane: the password prompt, the file PDFKit cannot open, and the pages with the
/// page indicator and the way back over them (docs/ios-originals.md § The PDF view). Find's
/// field is the window's toolbar's; this pane runs the search from the page it is on.
struct PDFOriginalView: View {
    let file: URL
    let controller: OriginalController
    let export: () -> Void
    let quickLook: () -> Void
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
                        Button("originals.export", action: export)
                        Button("action.quick_look", action: quickLook)
                    }
                }
            } else {
                DelayedSpinner()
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
        // At the state sheet's sizes (`StateSheet`).
        VStack(spacing: 12) {
            Image(systemName: "lock")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(height: 44)
                .accessibilityHidden(true)
            Text("originals.pdf.password.title")
                .font(.system(size: 17, weight: .semibold))
            Text("originals.pdf.password.body")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            SecureField("originals.pdf.password.field", text: $password)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
                .focused($passwordFocused)
                .onSubmit { unlock(document) }
            if wrongPassword {
                Text("originals.pdf.password.wrong")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
            Button("originals.pdf.password.open") { unlock(document) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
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
            AccessibilityNotification.Announcement(String(localized: "originals.pdf.password.wrong")).post()
        }
    }
}

/// The pages, with the page indicator and the way back at the foot.
private struct PDFReader: View {
    let document: PDFDocument
    let controller: OriginalController
    @Environment(\.openURL) private var openURL
    @State private var currentPage = 1
    @State private var pageCount = 0
    @State private var scrolls = 0
    @State private var indicatorShows = false
    @State private var editingPage = false

    var body: some View {
        let find = controller.find
        PDFKitView(
            document: document,
            controller: controller,
            showsThumbnails: controller.showsThumbnails ?? true,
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
            openLink: { openURL($0) }
        )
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
            .padding(.bottom, 20)
        }
        .onChange(of: find.query) {
            find.search(find.query, anchorPage: currentPage - 1)
        }
        .onAppear {
            find.attach(document)
            controller.pdfReady = true
            // A query typed in the toolbar's field while the file downloaded or asked for its
            // password: the change above came before this view, so it is searched now.
            if !find.query.isEmpty {
                find.search(find.query, anchorPage: currentPage - 1)
            }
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
        .onDisappear {
            controller.pdfReady = false
            // Closing the bar clears the hits; the text read stays with the document.
            find.close()
        }
    }
}

/// The page indicator, *3 / 14*, which turns into the page field when pressed
/// (docs/ios-originals.md § The PDF view, *The page indicator*).
struct PageIndicator: View {
    let current: Int
    let total: Int
    @Binding var isEditing: Bool
    /// The 1-based page to go to.
    let go: (Int) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if isEditing {
                HStack(spacing: 6) {
                    Text("originals.page.field.label")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(text: $text, prompt: Text(verbatim: String(current))) {
                        Text("originals.page.field \(total)")
                    }
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .frame(width: CGFloat(String(total).count) * 8 + 16)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { isEditing = false }
                    .onAppear { focused = true }
                    Text(verbatim: "/ \(total)")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            } else {
                Button {
                    text = ""
                    isEditing = true
                } label: {
                    Text(verbatim: "\(current) / \(total)").monospacedDigit()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("originals.page.indicator \(current) \(total)"))
                .accessibilityHint(Text("originals.page.hint"))
            }
        }
        .modifier(PanePill())
        // Leaving the field commits, as Return does.
        .onChange(of: focused) {
            if !focused, isEditing {
                commit()
            }
        }
    }

    private func commit() {
        guard isEditing else { return }
        isEditing = false
        if let target = PageEntry.target(text, current: current, total: total) {
            go(target)
        }
    }
}

/// The way back to the document after a jump, with ⌘[ (docs/ios-originals.md § The jump
/// from the document).
struct BackPill: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: "arrow.uturn.backward")
                .lineLimit(1)
                .modifier(PanePill())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityHint(Text("originals.back.hint"))
    }
}
