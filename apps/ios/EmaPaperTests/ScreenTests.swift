import SwiftUI
import Testing
import UIKit
@testable import EmaPaper

/// The signed-in screens drawn in the test host's window on fixture answers, which live
/// here and nowhere in the app. Each must lay out and load without a network. With
/// `TEST_RUNNER_EMA_SNAPSHOT_DIR` set for `xcodebuild test`, each is also written there as
/// a PNG to look at.
@Suite(.serialized) struct ScreenTests {
    static let me = """
        {"user": {"id": 7, "email": "reader@example.invalid", "name": "Reader", "picture": null},
         "plan": "free", "credits_remaining": 3.5, "period_end": "2027-01-01T00:00:00Z", "chat_min_credits": 5,
         "pack_checkout_available": false, "auto_convert": true, "default_view": "markdown", "console": false,
         "limits": {"upload_max_bytes": 134217728, "accepted_media_types": ["application/pdf", "image/png", "image/jpeg", "text/markdown"],
                    "markdown_media_types": ["text/markdown"], "attachment_max_bytes": 20971520, "attachments_per_message": 8,
                    "attachment_extensions": [".png", ".jpg", ".pdf", ".txt"], "selection_max_chars": 20000, "trash_retention_days": 30}}
        """

    private static let library = """
        {"folders": [{"id": 12, "parent_id": null, "name": "Deep learning", "path": "Deep learning"},
                     {"id": 15, "parent_id": 12, "name": "DINO", "path": "Deep learning/DINO"}],
         "documents": [
           {"id": 34, "folder_id": null, "name": "iBOT.pdf", "path": "iBOT.pdf", "kind": "pdf", "status": "succeeded",
            "media_type": null, "page_count": 21, "size_bytes": 4194304, "created_at": "2026-12-01T08:00:00Z", "finished_at": "2026-12-01T08:02:10Z"},
           {"id": 35, "folder_id": null, "name": "Whiteboard.png", "path": "Whiteboard.png", "kind": "image", "status": "failed",
            "media_type": null, "page_count": 1, "size_bytes": 1024, "created_at": "2026-12-06T08:00:00Z", "finished_at": null},
           {"id": 36, "folder_id": null, "name": "Reading list.md", "path": "Reading list.md", "kind": "markdown", "status": null,
            "media_type": null, "page_count": null, "size_bytes": null, "created_at": "2026-12-06T08:00:00Z", "finished_at": null},
           {"id": 37, "folder_id": null, "name": "Survey.pdf", "path": "Survey.pdf", "kind": "pdf", "status": "running",
            "media_type": null, "page_count": 21, "pages_done": 8, "size_bytes": 2048, "created_at": "2026-12-08T08:00:00Z", "finished_at": null}]}
        """

    private static let document = #"{"id": 34, "folder_id": null, "name": "iBOT.pdf", "path": "iBOT.pdf", "kind": "pdf", "status": "succeeded", "media_type": null, "page_count": 21, "size_bytes": 4194304, "original": true}"#

    private static let markdown = """
        <!-- page: 1 -->
        # iBOT: Image BERT Pre-Training

        We study masked image modeling with an online tokenizer. The loss is
        $\\mathcal{L} = -\\sum_{i} m_i \\cdot P_\\theta(u_i)^\\top \\log P_\\phi(\\hat{u}_i)$ over masked patches.

        $$
        \\hat{\\theta} \\leftarrow \\lambda \\hat{\\theta} + (1 - \\lambda)\\, \\theta \\tag{1}
        $$

        | Method | Top-1 |
        |--------|-------|
        | DINO   | 78.2  |
        | iBOT   | **79.5** |

        <!-- page: 2 -->
        ## Results

        - Linear probing improves by 1.3 points.
        - H<sub>2</sub>O is not in this paper.
        """

    @MainActor private static func app() -> AppModel {
        let (session, config) = StubURLProtocol.session { request, _ in
            switch request.url!.path() {
            case "/api/me": return .json(me)
            case "/v1/library": return .json(library)
            case "/v1/library/trash": return .json(#"{"trash": [{"id": 9, "kind": "folder", "name": "old", "path": "Deep learning/old", "trashed_at": "2026-12-05T08:00:00Z"}]}"#)
            case "/v1/library/documents/34": return .json(document)
            case "/v1/library/documents/37":
                return .json(#"{"id": 37, "folder_id": null, "name": "Survey.pdf", "path": "Survey.pdf", "kind": "pdf", "status": "running", "media_type": null, "page_count": 21, "pages_done": 8, "size_bytes": 2048, "original": true}"#)
            case "/v1/library/documents/34/doc.md":
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""d1""#], body: Data(markdown.utf8))
            // The native editor reads the text and the notes from the control plane
            // (docs/ios-editor.md § Routes).
            case "/api/library/documents/34/content":
                let content: [String: String] = ["markdown": markdown, "revision": "r1", "notes": "- check eq. 1", "notes_revision": "n1"]
                return StubURLProtocol.Answer(body: (try? JSONEncoder().encode(content)) ?? Data())
            case "/v1/library/documents/34/notes.md":
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/markdown; charset=utf-8", "ETag": #""n1""#], body: Data("- check eq. 1".utf8))
            case "/api/library/documents/34/conversations", "/api/library/conversations":
                return .json(#"{"conversations": [{"id": 3, "title": "Tidy up", "model": "m-1", "updated_at": "2026-12-06T08:05:00Z"}]}"#)
            case "/api/conversations/3": return .json(ChatThreadTests.detail)
            case "/api/agents/chat/models": return .json(#"{"data": [{"id": "m-1", "name": "Model One"}, {"id": "m-2", "name": "Model Two"}]}"#)
            case "/api/agents": return .json(#"{"agents": [{"name": "chat", "settings": {"effort": "medium", "model": null}}]}"#)
            case "/api/conversations/3/events":
                return StubURLProtocol.Answer(headers: ["Content-Type": "text/event-stream"], body: Data("id: 20\nevent: text_delta\ndata: {\"text\": \"Working on it\", \"turn_id\": \"t3\"}\n\n".utf8))
            default: return .json(#"{"error": {"type": "invalid_request", "message": "No such thing"}}"#, status: 404)
            }
        }
        return AppModel(
            config: config, session: session,
            secrets: MemorySecrets(clientID: "c", tokens: Tokens(accessToken: "a", refreshToken: "r")),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            caches: AccountCaches(
                cachesRoot: .temporaryDirectory.appending(path: UUID().uuidString),
                originalsRoot: .temporaryDirectory.appending(path: UUID().uuidString)
            )
        )
    }

    /// Shows `view` in a window of the test host, waits until `ready`, and writes the PNG.
    @MainActor private static func show(_ name: String, _ view: some View, app: AppModel, size: CGSize = CGSize(width: 393, height: 852), dark: Bool = false, until ready: () -> Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // The test host's own window, put back afterwards: on the Mac a second window of the
        // scene would share its toolbar while drawn in another appearance than the scene's.
        let window = try #require(scene.windows.first)
        let host = (root: window.rootViewController, frame: window.frame, style: window.overrideUserInterfaceStyle)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        // A bare hosting controller has no scene of SwiftUI's, so the phase is set here.
        window.rootViewController = UIHostingController(rootView: view.environment(app).environment(\.scenePhase, .active))
        defer {
            window.rootViewController = host.root
            window.frame = host.frame
            window.overrideUserInterfaceStyle = host.style
        }
        for _ in 0..<100 where !ready() {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready())
        // The web views and the lists draw a little after their data lands.
        try await Task.sleep(for: .milliseconds(700))
        guard let folder = ProcessInfo.processInfo.environment["EMA_SNAPSHOT_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try #require(image.pngData()).write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }

    @Test @MainActor func files() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        try await Self.show("files-iphone", FilesView(library: library), app: app) { library.library != nil }
        #expect(library.error == nil)
        #expect(library.folders(in: nil).map(\.name) == ["Deep learning"])
        #expect(library.documents(in: nil).first { $0.id == 37 }?.progress ?? (0, 0) == (8, 21))
        try await Self.show("files-ipad", FilesView(library: library), app: app, size: CGSize(width: 1024, height: 768)) { library.library != nil }
    }

    @Test @MainActor func trashAndAccount() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        try await Self.show("trash", NavigationStack { TrashView(library: library) }, app: app) { !library.trash.isEmpty }
        try await Self.show("account", NavigationStack { AccountView() }, app: app) { app.me != nil }
        try await Self.show("agent-list", AgentListView(library: library), app: app) { true }
        try await Self.show("agent-list-dark", AgentListView(library: library), app: app, dark: true) { true }
        try await Self.show("sign-in", SignInView(), app: app) { true }
        #expect(app.error == nil && library.error == nil)
    }

    @Test @MainActor func document() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        try await Self.show("document", NavigationStack { DocumentView(library: library, documentID: 34) }, app: app) { true }
        try await Self.show("document-ipad", NavigationStack { DocumentView(library: library, documentID: 34) }, app: app, size: CGSize(width: 1024, height: 768)) { true }
        #expect(library.error == nil)
    }

    /// A parse still running: no pane, so its original is never asked for, and its progress.
    @Test @MainActor func convertingDocument() async throws {
        let app = Self.app()
        let library = try #require(app.library)
        await app.loadMe()
        await library.load()
        try await Self.show("document-converting", NavigationStack { DocumentView(library: library, documentID: 37) }, app: app) { true }
        #expect(library.error == nil)
    }

    /// The Agent as the document and the folder present it: a sheet at an iPhone's size and
    /// a column at an iPad's. The host stands in for them, since a test cannot press their
    /// bar button.
    @Test @MainActor func agentPresentation() async throws {
        struct Host: View {
            @State var shows = true
            var body: some View {
                NavigationSplitView {
                    Text(verbatim: "side")
                } detail: {
                    List { Text(verbatim: "host") }
                        .navigationTitle(Text(verbatim: "Host"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("agent.title", systemImage: "sparkles") { shows.toggle() } }
                        .modifier(AgentPresentation(isPresented: $shows) { isSheet in
                            AgentView(scope: .document(id: 34), selection: nil, onClose: { shows = false }, isSheet: isSheet)
                        })
                }
            }
        }
        let app = Self.app()
        await app.loadMe()
        for (name, size) in [("agent-presented", CGSize(width: 393, height: 852)), ("agent-presented-ipad", CGSize(width: 1024, height: 768))] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            let host = UIHostingController(rootView: Host().environment(app).environment(\.scenePhase, .active))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await Task.sleep(for: .seconds(2))
            guard let folder = ProcessInfo.processInfo.environment["EMA_SNAPSHOT_DIR"] else { continue }
            // A sheet is another view controller's view, drawn over the host's.
            let shown: UIView = host.presentedViewController?.view ?? window
            let image = UIGraphicsImageRenderer(bounds: shown.bounds).image { _ in
                shown.drawHierarchy(in: shown.bounds, afterScreenUpdates: true)
            }
            try #require(image.pngData()).write(to: URL(filePath: folder).appending(path: "\(name).png"))
        }
    }

    @Test @MainActor func agent() async throws {
        let app = Self.app()
        await app.loadMe()
        try await Self.show("agent", AgentView(scope: .document(id: 34), selection: "the selected passage", onClose: {}), app: app) { true }
        try await Self.show("agent-library", AgentView(scope: .library(folderID: nil), selection: nil, onClose: {}), app: app) { true }
    }
}
