import SwiftUI
import WebKit

/// The bundled reader page in a `WKWebView` (docs/ios.md § The document view): markdown in
/// as a string, drawn by markdown-it and KaTeX with raw HTML off. It loads nothing from the
/// network, and a link never opens in it.
@MainActor
final class ReaderPage: NSObject, WKNavigationDelegate {
    enum Mode: String {
        /// The document view: scrolls, with the page's own margins.
        case document
        /// An answer in the thread: as tall as its text, which `onHeight` reports.
        case message
    }

    let webView: WKWebView
    private let mode: Mode
    private var isLoaded = false
    private var wanted = ""
    private var shown: String?

    var onHeight: (CGFloat) -> Void = { _ in }
    /// The page has drawn the markdown it was last given.
    var onDrawn: () -> Void = {}
    var onSelection: (String) -> Void = { _ in }
    var onLink: (URL) -> Void = { _ in }

    init(api: APIClient, caches: AccountCaches, userID: @escaping @MainActor () -> Int?, mode: Mode) {
        self.mode = mode
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(ReaderSchemeHandler(api: api, caches: caches, userID: userID), forURLScheme: ReaderURL.scheme)
        configuration.websiteDataStore = .nonPersistent()
        let messages = MessageReceiver()
        configuration.userContentController.add(messages, name: "ema")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        messages.page = self
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = mode == .document
        // An answer in the thread is as tall as its text: on the Mac its scroll view would
        // otherwise show a scroll bar for the fraction of a point the height is rounded by.
        webView.scrollView.showsVerticalScrollIndicator = mode == .document
        webView.scrollView.showsHorizontalScrollIndicator = mode == .document
        webView.load(URLRequest(url: ReaderURL.page))
    }

    /// The system's blue in its light and dark values, as CSS colours: a link in the page
    /// is the colour a link is in the rest of the app.
    private static let accent: [String] = [UIUserInterfaceStyle.light, .dark].map { style in
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        UIColor.systemBlue.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return "rgb(\(Int(red * 255)) \(Int(green * 255)) \(Int(blue * 255)))"
    }

    /// Draws `markdown`, now or once the page has loaded.
    func show(_ markdown: String) {
        wanted = markdown
        guard isLoaded, shown != markdown else {
            return
        }
        shown = markdown
        // Passed as an argument, never spliced into the script.
        webView.callAsyncJavaScript(
            "emaRender(markdown, mode, accent)", arguments: ["markdown": markdown, "mode": mode.rawValue, "accent": Self.accent], in: nil, in: .page
        )
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        show(wanted)
    }

    /// The system ended the page's process, which leaves the view blank: the page is loaded
    /// again and draws what was wanted.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        shown = nil
        webView.load(URLRequest(url: ReaderURL.page))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.request.url == ReaderURL.page, action.navigationType == .other {
            return .allow
        }
        // Everything else leaves the page as it is. A link the reader tapped is the app's to open.
        if action.navigationType == .linkActivated, let url = action.request.url {
            onLink(url)
        }
        return .cancel
    }

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: Any] else {
            return
        }
        switch message["type"] as? String {
        case "height": (message["value"] as? Double).map { onHeight($0) }
        case "drawn": onDrawn()
        case "selection": (message["text"] as? String).map(onSelection)
        default: break
        }
    }
}

/// The page's messages, passed on without the content controller keeping the page alive.
private final class MessageReceiver: NSObject, WKScriptMessageHandler {
    weak var page: ReaderPage?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        page?.receive(message.body)
    }
}

/// Answers `emapaper-doc://` (docs/ios.md § The document view): the page's own files from
/// the bundle, and a figure's crop or an inserted image from the API with the reader's
/// token, which so never enters the page.
@MainActor
final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let mediaTypes = ["html": "text/html", "css": "text/css", "js": "text/javascript", "woff2": "font/woff2"]

    private let api: APIClient
    private let caches: AccountCaches
    /// Asked each time: the account is known only once `GET /api/me` answered.
    private let currentUserID: @MainActor () -> Int?
    /// The requests still wanted. A task the web view stopped must never be answered.
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(api: APIClient, caches: AccountCaches, userID: @escaping @MainActor () -> Int?) {
        self.api = api
        self.caches = caches
        currentUserID = userID
    }

    /// Where a document's figure or inserted image is kept: in the document's own folder,
    /// which a changed text drops (docs/ios.md § Caches).
    static func cacheName(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let at = parts.firstIndex(of: "documents"), at + 2 < parts.count else { return nil }
        return "\(mediaFolder(String(parts[at + 1])))/\(parts[(at + 2)...].joined(separator: "_"))"
    }

    static func mediaFolder(_ documentID: String) -> String { "media/\(documentID)" }

    /// A kept picture's type, by its first bytes: a figure's path has no extension.
    private static func mediaType(_ data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if head.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if head.count == 12, head[0..<4] == [0x52, 0x49, 0x46, 0x46], head[8..<12] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return "image/png"
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let target = ReaderURL.target(for: url) else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        switch target {
        case .bundled(let path):
            guard
                let file = Bundle.main.resourceURL?.appending(path: "Reader/\(path)"),
                let data = try? Data(contentsOf: file),
                let mediaType = Self.mediaTypes[file.pathExtension]
            else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            answer(task, url: url, data: data, mediaType: mediaType)
        case .api(let path):
            let name = Self.cacheName(path)
            let userID = currentUserID()
            if let userID, let name, let data = caches.read(name, userID: userID) {
                answer(task, url: url, data: data, mediaType: Self.mediaType(data))
                return
            }
            let id = ObjectIdentifier(task)
            running[id] = Task {
                do {
                    let (data, response) = try await api.data(for: api.request("GET", path))
                    if let userID, let name {
                        caches.write(data, name, userID: userID)
                    }
                    if running.removeValue(forKey: id) != nil {
                        answer(task, url: url, data: data, mediaType: response.value(forHTTPHeaderField: "Content-Type") ?? "image/png")
                    }
                } catch {
                    if running.removeValue(forKey: id) != nil {
                        task.didFailWithError(error)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func answer(_ task: WKURLSchemeTask, url: URL, data: Data, mediaType: String) {
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": mediaType, "Content-Length": String(data.count), "Cache-Control": "no-store"]
        )!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}

/// The reader page as a SwiftUI view.
struct ReaderView: UIViewRepresentable {
    let markdown: String
    let mode: ReaderPage.Mode
    var onHeight: (CGFloat) -> Void = { _ in }
    var onDrawn: () -> Void = {}
    var onSelection: (String) -> Void = { _ in }
    let onLink: (URL) -> Void
    @Environment(AppModel.self) private var app

    func makeCoordinator() -> ReaderPage {
        ReaderPage(api: app.api, caches: app.caches, userID: { [weak app] in app?.library?.userID }, mode: mode)
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onHeight = onHeight
        context.coordinator.onDrawn = onDrawn
        context.coordinator.onSelection = onSelection
        context.coordinator.onLink = onLink
        context.coordinator.show(markdown)
    }
}
