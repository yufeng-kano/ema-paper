import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Recently Deleted (docs/mac.md § Screens; web.md § Files — the library, the Trash): the
/// toolbar's title with the count and how long an item is kept, then Name, Original Location,
/// Size and Date Trashed in a table styled as the Files list, of which a narrow list keeps
/// fewer. Put Back (⌘⌫) and Delete Immediately (⌥⌘⌫) on the rows, Empty Trash at the
/// toolbar's right and in the list's own menu.
struct TrashView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowState.self) private var state
    let library: LibraryModel

    /// Keyed by kind and id: a folder and a document may share an id.
    @State private var selection: Set<LibraryItem> = []
    @State private var sortOrder = [KeyPathComparator(\TrashRow.trashedAt, order: .reverse)]
    @State private var confirming: Confirm?
    /// The list's width, which picks the columns.
    @State private var width: CGFloat = 0

    private enum Confirm: Identifiable {
        case delete([Trash.Item])
        case empty
        var id: String {
            switch self {
            case .delete(let items): "delete \(items.map(\.key))"
            case .empty: "empty"
            }
        }
    }

    private var rows: [TrashRow] {
        library.trash.map(TrashRow.init).sorted(using: sortOrder)
    }

    /// How many of Original Location, Size and Date Trashed the list's width keeps, the least
    /// needed going first (web.md § Files, *A narrow list drops columns*): Size under 700 pt,
    /// Original Location under 590, the date under 340. All three until the list is measured.
    private var keptColumns: Int {
        width == 0 ? 3 : [700, 590, 340].count { width >= $0 }
    }

    private var retentionDays: Int? {
        app.me?.limits.trashRetentionDays.flatMap { $0 > 0 ? $0 : nil }
    }

    var body: some View {
        // As the Files list: secondary headers, rows 30 pt tall, the system's icons, the
        // columns' minimums that fit the width that keeps them, Name taking what the others
        // leave.
        Table(of: TrashRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(Text("files.name").foregroundStyle(.secondary), value: \.name, comparator: .localizedStandard) { row in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(for: row.type))
                        .resizable()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(verbatim: row.name).lineLimit(1).help(row.name)
                }
                .frame(height: 22)
            }
            .width(min: 150, ideal: 200)
            if keptColumns >= 2 {
                TableColumn(Text("trash.original_location").foregroundStyle(.secondary), value: \.location, comparator: .localizedStandard) { row in
                    // The system's folder icon, the Name column's.
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                            .resizable()
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                        Text(verbatim: row.location)
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .width(min: 120, ideal: 160, max: 220)
            }
            if keptColumns == 3 {
                TableColumn(Text("files.size").foregroundStyle(.secondary), value: \.sizeKey) { row in
                    Group {
                        if let items = row.item.items {
                            Text("files.items \(items)")
                        } else {
                            Text(verbatim: row.item.storageBytes.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "")
                        }
                    }
                    .foregroundStyle(.secondary)
                }
                .width(min: 64, ideal: 76, max: 100)
                .alignment(.numeric)
            }
            if keptColumns >= 1 {
                TableColumn(Text("trash.date_trashed").foregroundStyle(.secondary), value: \.trashedAt) { row in
                    Text(verbatim: FileRow.dateText(row.trashedAt)).foregroundStyle(.secondary)
                }
                // Any date in either language, as the Files list's date column.
                .width(min: 126, ideal: 150, max: 190)
                .alignment(.trailing)
            }
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        // Laid out anew when a column goes or comes back, so the columns fit the list again,
        // as the Files list's.
        .id(keptColumns)
        .contextMenu(forSelectionType: LibraryItem.self) { keys in
            let items = library.trash.filter { keys.contains($0.key) }
            if items.isEmpty {
                Button("trash.empty_trash") { confirming = .empty }
                    .disabled(library.trash.isEmpty)
            } else {
                Button("trash.put_back") { Task { await library.putBack(items) } }
                Divider()
                Button("trash.delete_now") { confirming = .delete(items) }
            }
        } primaryAction: { _ in
            library.note = LibraryModel.Note(text: String(localized: "files.note.in_trash"), undoable: false)
        }
        .overlay {
            if rows.isEmpty {
                EmptyState(symbol: "trash", title: Text("trash.empty"))
            }
        }
        // The note says what Put Back, the deletes and a double click did, as the folder's
        // foot does, on the table's own background.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            FilesFooter(library: library)
        }
        .background(Color(nsColor: .textBackgroundColor))
        // A list measured at 0 is between two layouts, not narrow: it keeps the columns it has.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
        .navigationTitle(Text("trash.title"))
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button("menu.back", systemImage: "chevron.left") { state.back() }
                        .disabled(!state.canGoBack)
                        .help(Text("menu.back"))
                    Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                        .disabled(!state.canGoForward)
                        .help(Text("menu.forward"))
                }
                .controlGroupStyle(.navigation)
            }
            // The toolbar's title (docs/mac.md § Windows and menus): the title, then the count
            // and how long an item is kept, as a folder's path and count stand.
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    Text("trash.title")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    let selected = rows.count(where: { selection.contains($0.id) })
                    if selected > 1 {
                        Text("files.selected_count \(selected) \(rows.count)")
                    } else {
                        Text("files.items \(rows.count)")
                    }
                    if let days = retentionDays {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text("trash.retention_short \(days)")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 4)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Button("trash.empty_trash", role: .destructive) { confirming = .empty }
                    .disabled(library.trash.isEmpty)
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Bindable(state).showsAgent) {
                    Label("agent.title", systemImage: "bubble.left")
                }
                .help(Text("agent.title"))
            }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { confirm in
            Button("trash.delete_for_good", role: .destructive) {
                Task {
                    switch confirm {
                    case .delete(let items): await library.deleteForGood(items)
                    case .empty: await library.emptyTrash()
                    }
                    selection = []
                }
            }
            Button("action.cancel", role: .cancel) {}
        } message: { _ in
            Text("trash.cannot_undo")
        }
        .focusedSceneValue(\.trashCommands, commands)
        .task { await library.loadTrash() }
    }

    /// What the menu bar's Edit and View items act on while the Trash shows: the selected rows
    /// that are still in it.
    private var commands: TrashCommands {
        let chosen = rows.map(\.item).filter { selection.contains($0.key) }
        let library = library
        var commands = TrashCommands(refresh: { Task { await library.loadTrash() } })
        if !chosen.isEmpty {
            commands.putBack = { Task { await library.putBack(chosen) } }
            commands.deleteImmediately = { confirming = .delete(chosen) }
        }
        return commands
    }

    private var confirmTitle: Text {
        switch confirming {
        case .delete(let items): Text("trash.confirm_delete \(items.count)")
        case .empty: Text("trash.confirm_empty \(library.trash.count)")
        case nil: Text(verbatim: "")
        }
    }
}

/// One row of the Trash, with the values its columns sort by.
struct TrashRow: Identifiable {
    let item: Trash.Item
    var id: LibraryItem { item.key }
    var name: String { item.name }
    var trashedAt: Date { item.trashedAt }
    var sizeKey: Int { item.storageBytes ?? item.items ?? -1 }

    /// The type whose icon the row shows, as the Files list's (`FileIcon`).
    var type: UTType {
        switch item.kind {
        case "folder": .folder
        case "pdf": .pdf
        case "markdown": UTType(filenameExtension: "md") ?? .plainText
        default: UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        }
    }

    /// Where Put Back returns it: the path without its own name, *All Files* at the top.
    var location: String {
        let parent = (item.path as NSString).deletingLastPathComponent
        return parent.isEmpty || parent == "/" ? String(localized: "files.all_files") : parent
    }
}

/// What the menu bar's Edit and View items do while the Trash shows (docs/mac.md § Windows and
/// menus): ⌘⌫ puts back and ⌥⌘⌫ deletes for good, as Finder's Trash has them, and Refresh
/// reads the Trash again. Nil where an item does not apply now, which disables it.
struct TrashCommands {
    var putBack: (() -> Void)?
    var deleteImmediately: (() -> Void)?
    var refresh: () -> Void
}

extension FocusedValues {
    @Entry var trashCommands: TrashCommands?
}
