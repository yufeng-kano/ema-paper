import SwiftUI

/// Recently Deleted (docs/mac.md § Screens; web.md § Files — the library, the Trash): the
/// title with the count and how long an item is kept, then Name, Original Location, Size and
/// Date Trashed. Put Back and Delete Immediately on the rows, Empty Trash in the toolbar.
struct TrashView: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowState.self) private var state
    let library: LibraryModel

    @State private var selection: Set<Int> = []
    @State private var sortOrder = [KeyPathComparator(\TrashRow.trashedAt, order: .reverse)]
    @State private var confirming: Confirm?

    private enum Confirm: Identifiable {
        case delete([Trash.Item])
        case empty
        var id: String {
            switch self {
            case .delete(let items): "delete \(items.map(\.id))"
            case .empty: "empty"
            }
        }
    }

    private var rows: [TrashRow] {
        library.trash.map(TrashRow.init).sorted(using: sortOrder)
    }

    private var retentionDays: Int? {
        app.me?.limits.trashRetentionDays.flatMap { $0 > 0 ? $0 : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("trash.title")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.5)
                Text("files.items \(rows.count)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if let days = retentionDays {
                    Text("trash.retention_short \(days)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)
            Table(of: TrashRow.self, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("files.name", value: \.name, comparator: .localizedStandard) { row in
                    HStack(spacing: 7) {
                        Image(systemName: row.item.kind == "folder" ? "folder" : "doc.text")
                            .font(.system(size: 14))
                            .foregroundStyle(row.item.kind == "folder" ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: 18)
                        Text(verbatim: row.name).lineLimit(1)
                    }
                }
                .width(min: 200, ideal: 380)
                TableColumn("trash.original_location", value: \.location, comparator: .localizedStandard) { row in
                    Label {
                        Text(verbatim: row.location)
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .foregroundStyle(.secondary)
                }
                .width(min: 120, ideal: 200)
                TableColumn("files.size", value: \.sizeKey) { row in
                    Group {
                        if let items = row.item.items {
                            Text("files.items \(items)")
                        } else {
                            Text(verbatim: row.item.storageBytes.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "—")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 64, ideal: 90)
                TableColumn("trash.date_trashed", value: \.trashedAt) { row in
                    Text(row.trashedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 120, ideal: 160)
            } rows: {
                ForEach(rows) { row in
                    TableRow(row)
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .contextMenu(forSelectionType: Int.self) { ids in
                let items = library.trash.filter { ids.contains($0.id) }
                if !items.isEmpty {
                    Button("trash.put_back") { Task { await library.putBack(items) } }
                    Divider()
                    Button("trash.delete_now") { confirming = .delete(items) }
                }
            } primaryAction: { _ in
                library.note = LibraryModel.Note(text: String(localized: "files.note.in_trash"), undoable: false)
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("trash.empty", systemImage: "trash")
                    } description: {
                        Text("trash.empty.hint")
                    }
                }
            }
            if let error = library.error {
                Divider()
                Text(verbatim: error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(Text("trash.title"))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button("menu.back", systemImage: "chevron.left") { state.back() }
                        .disabled(!state.canGoBack)
                    Button("menu.forward", systemImage: "chevron.right") { state.forward() }
                        .disabled(!state.canGoForward)
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("trash.empty_trash", role: .destructive) { confirming = .empty }
                    .disabled(library.trash.isEmpty)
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
        .task { await library.loadTrash() }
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
    var id: Int { item.id }
    var name: String { item.name }
    var trashedAt: Date { item.trashedAt }
    var sizeKey: Int { item.storageBytes ?? item.items ?? -1 }

    /// Where Put Back returns it: the path without its own name, *All Files* at the top.
    var location: String {
        let parent = (item.path as NSString).deletingLastPathComponent
        return parent.isEmpty || parent == "/" ? String(localized: "files.all_files") : parent
    }
}
