import SwiftUI

/// One main window's place and history (docs/mac.md § Windows and menus): the open folder,
/// the Trash or a document, Back and Forward, and whether the sidebar and the Agent column
/// show.
@MainActor
@Observable
final class WindowState {
    enum Place: Hashable {
        case folder(Int?)
        case trash
        case document(Int)
    }

    private(set) var place: Place = .folder(nil)
    private(set) var backStack: [Place] = []
    private(set) var forwardStack: [Place] = []
    var showsAgent = false
    /// The sidebar's visibility, the split view's (docs/mac.md § Design, *Reading first*): a
    /// document opened from a folder or the Trash puts the sidebar away, and leaving documents
    /// brings back one it put away. The reader's own show or hide, while reading or before, is
    /// theirs to keep.
    var columns = NavigationSplitViewVisibility.all {
        didSet {
            // Shown while put away for reading: the reader's, kept when they leave documents.
            if columns != .detailOnly {
                hidForReading = false
            }
        }
    }
    /// The sidebar was put away for a document, and comes back when the window leaves documents.
    @ObservationIgnored private var hidForReading = false
    /// A document's own window (*Open in New Window*): its place stays on its document.
    @ObservationIgnored var isDocumentWindow = false
    /// What a document asked the Agent for (*Ask the Agent*, a skill on a block), until the
    /// Agent column takes it.
    var pendingAsk: AgentAsk?
    /// Bumped by *New Chat* ⌥⌘N: the Agent column starts a new conversation each time.
    var newChatRequest = 0
    /// What the document open in this window lends the Agent column; nil without one.
    @ObservationIgnored var documentLink: DocumentLink?
    var search = ""
    /// The library's search palette, ⌘K (docs/mac.md § Windows and menus, *Search*).
    var showsSearch = false
    /// A row the open folder selects once it shows: the folder just left, a revealed
    /// document, a row just made.
    var pendingSelection: LibraryItem?
    /// The AI notice is asked before the first upload that converts (docs/ios.md § Screens,
    /// *The AI notice*); what waits for it.
    var showsAIConsent = false
    var heldAction: (() -> Void)?

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Every move closes the search palette, the same place picked again too.
    func go(_ place: Place) {
        showsSearch = false
        guard place != self.place else { return }
        backStack.append(self.place)
        forwardStack.removeAll()
        moveSidebar(from: self.place, to: place)
        self.place = place
        search = ""
    }

    /// A drag held over a folder opens it after `springDelay`, as Finder's spring-loaded
    /// folders do (web.md § Files, *Folders spring open*). Leaving a folder cancels its own
    /// wait alone: the next folder's enter can arrive before the last one's exit.
    func springLoad(_ folder: Int?, targeted: Bool) {
        if targeted {
            springLoading?.task.cancel()
            let task = Task { [weak self, delay = springDelay] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                springLoading = nil
                go(.folder(folder))
            }
            springLoading = (folder, task)
        } else if let springLoading, springLoading.folder == folder {
            springLoading.task.cancel()
            self.springLoading = nil
        }
    }

    @ObservationIgnored private var springLoading: (folder: Int?, task: Task<Void, Never>)?
    @ObservationIgnored var springDelay: Duration = .milliseconds(800)

    func back() {
        showsSearch = false
        guard let last = backStack.popLast() else { return }
        forwardStack.append(place)
        moveSidebar(from: place, to: last)
        place = last
        // A query belongs to the folder it was typed in, as `go` has it.
        search = ""
    }

    func forward() {
        showsSearch = false
        guard let next = forwardStack.popLast() else { return }
        backStack.append(place)
        moveSidebar(from: place, to: next)
        place = next
        search = ""
    }

    /// Reading first: a document opened from a folder or the Trash puts the sidebar away; one
    /// opened from another keeps it as the reader left it. Leaving documents brings back a
    /// sidebar put away for reading, not one the reader hid.
    private func moveSidebar(from old: Place, to new: Place) {
        let reading = if case .document = new { true } else { false }
        let wasReading = if case .document = old { true } else { false }
        if reading, !wasReading, columns != .detailOnly {
            columns = .detailOnly
            hidForReading = true
        } else if !reading, hidForReading {
            columns = .all
            hidForReading = false
        }
    }

    /// The folder a sidebar row stands for, the Trash, or a recent document.
    var sidebarSelection: SidebarItem? {
        switch place {
        case .folder(let id): .folder(id)
        case .trash: .trash
        case .document(let id): .document(id)
        }
    }

    /// The library *Enclosing Folder* reads; set by the window that owns this state.
    @ObservationIgnored weak var library: LibraryModel?

    func goUp() {
        if let library { up(in: library) }
    }

    /// *Enclosing Folder*: the open folder's parent, with the folder just left selected.
    func up(in library: LibraryModel) {
        switch place {
        case .folder(let id?):
            pendingSelection = .folder(id)
            go(.folder(library.folder(id)?.parentID))
        case .document(let id):
            pendingSelection = .document(id)
            go(.folder(library.document(id)?.folderID))
        case .folder(nil), .trash:
            return
        }
    }
}

extension WindowState {
    /// Picked or dropped files, onto the queue into `folder`. One that will be converted
    /// waits for the AI notice; one kept as it is goes at once.
    func upload(_ files: [PickedFile], into folder: Int?, app: AppModel, library: LibraryModel) {
        guard let me = app.me else {
            files.forEach { try? FileManager.default.removeItem(at: $0.url) }
            return
        }
        let policy = UploadPolicy(limits: me.limits, autoConvert: me.autoConvert ?? false)
        let converts = files.contains { policy.outcome(name: $0.name, mediaType: $0.mediaType) == .parse }
        let send = { library.enqueue(files, into: folder, policy: policy) }
        if converts, !app.hasAIConsent {
            heldAction = send
            showsAIConsent = true
        } else {
            send()
        }
    }

    /// An address from outside the app (docs/ios.md § Screens, *Files*, *Addresses*): a
    /// folder, or the folder holding a document with its row selected. An id the library
    /// does not hold opens the top level.
    func open(_ address: FilesAddress, in library: LibraryModel) {
        switch address {
        case .folder(let id):
            go(.folder(id.flatMap { library.folder($0) == nil ? nil : $0 }))
        case .document(let id):
            guard let document = library.document(id) else {
                go(.folder(nil))
                return
            }
            pendingSelection = .document(id)
            go(.folder(document.folderID))
        }
    }
}

enum SidebarItem: Hashable {
    case folder(Int?)
    case trash
    case document(Int)
}

extension FocusedValues {
    /// The focused main window's state, for the menu bar.
    @Entry var windowState: WindowState?
}

/// What an open document lends the Agent column beside it (docs/ios-agent.md § Asked from
/// the document): a section's text for an ask, the jump of an answer's section link, the
/// document read again after the agent edited it, and an answer added to the notes
/// (docs/mac.md § Windows and menus, *The Agent*, *Add to Notes*).
@MainActor
struct DocumentLink {
    let documentID: Int
    let sectionMarkdown: (AgentAsk.Section) -> String?
    let showSection: (_ anchor: String) -> Void
    let reload: () -> Void
    /// The document's text and notes: the column draws its status note while no pane of the
    /// text shows, as on the Original.
    var editor: EditorModel?
    /// Whether the document has notes an answer can go to, read when asked: a parse that
    /// finishes gains them.
    var hasNotes: () -> Bool = { false }
    /// *Add to Notes*: the markdown appended at the end of the notes, where the reader is.
    var addToNotes: (String) -> Void = { _ in }

    /// *Add to Notes* as an answer offers it: only on a document with notes to take it.
    var notesTarget: ((String) -> Void)? {
        hasNotes() ? addToNotes : nil
    }
}
