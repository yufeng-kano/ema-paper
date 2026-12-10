import SwiftUI

/// The Trash: each item trashed on its own, newest first, selected as Files' rows are, with
/// Put Back, *Delete Immediately…* and *Empty Trash* (docs/ios.md § Screens, *Files*, *The
/// Trash*). The two deletes ask first; nothing else does.
struct TrashView: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var app
    @State private var selection: Set<LibraryItem> = []
    @State private var editMode: EditMode = .inactive
    /// The items a delete for good is asking about; every item for Empty Trash.
    @State private var deleting: Deleting?

    struct Deleting: Identifiable {
        let id = UUID()
        let items: [Trash.Item]
        let everything: Bool
    }

    private var rows: [LibraryItem] { library.trash.map(\.key) }

    private func items(_ keys: Set<LibraryItem>) -> [Trash.Item] {
        library.trash.filter { keys.contains($0.key) }
    }

    var body: some View {
        List(selection: $selection) {
            ForEach(library.trash, id: \.key) { item in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                        // Where Put Back returns it: the folder above, or the top.
                        Group {
                            let origin = (item.path as NSString).deletingLastPathComponent
                            if origin.isEmpty {
                                Text("files.title")
                            } else {
                                Text(verbatim: origin)
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(item.trashedAt, format: .relative(presentation: .named))
                            if let count = item.items {
                                Text("files.items \(count)")
                            } else if let bytes = item.storageBytes {
                                Text(Int64(bytes), format: .byteCount(style: .file))
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                } icon: {
                    if item.kind == "folder" {
                        Image(systemName: "folder.fill").font(.title).foregroundStyle(.blue.gradient)
                    } else {
                        Image(systemName: "doc.text").font(.title).foregroundStyle(.secondary)
                    }
                }
                .tag(item.key)
                .swipeActions(edge: .trailing) {
                    Button("trash.delete_now", systemImage: "trash", role: .destructive) {
                        deleting = Deleting(items: [item], everything: false)
                    }
                    Button("trash.put_back", systemImage: "arrow.uturn.backward") {
                        Task { await library.putBack([item]) }
                    }
                    .tint(.accentColor)
                }
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .contextMenu(forSelectionType: LibraryItem.self) { keys in
            if keys.isEmpty {
                Button("trash.empty_trash", systemImage: "trash.slash", role: .destructive) {
                    deleting = Deleting(items: library.trash, everything: true)
                }
                .disabled(library.trash.isEmpty)
            } else {
                let chosen = items(keys)
                Button("trash.put_back", systemImage: "arrow.uturn.backward") {
                    Task { await library.putBack(chosen) }
                }
                Button("trash.delete_now", systemImage: "trash", role: .destructive) {
                    deleting = Deleting(items: chosen, everything: false)
                }
            }
        } primaryAction: { _ in
            // Nothing in the Trash opens: the server answers 404 for all of it.
            library.show(String(localized: "files.note.in_trash"), undoable: false)
        }
        .environment(\.editMode, $editMode)
        .overlay {
            if library.trash.isEmpty {
                ContentUnavailableView("trash.empty", systemImage: "trash")
            }
        }
        .safeAreaInset(edge: .bottom) {
            // How long an item is kept is the server's to say; 0 is for ever.
            if !library.trash.isEmpty, let days = app.me?.limits.trashRetentionDays, days > 0 {
                Text("trash.retention \(days)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .listStyle(.plain)
        .labelStyle(RowLabelStyle())
        .navigationTitle("trash.title")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("trash.empty_trash", role: .destructive) {
                    deleting = Deleting(items: library.trash, everything: true)
                }
                .disabled(library.trash.isEmpty)
                #if !targetEnvironment(macCatalyst)
                Button(editMode.isEditing ? LocalizedStringKey("action.done") : LocalizedStringKey("files.select")) {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    if !editMode.isEditing {
                        selection = []
                    }
                }
                .disabled(library.trash.isEmpty)
                #endif
            }
            if editMode.isEditing {
                ToolbarItemGroup(placement: .bottomBar) {
                    let chosen = items(selection)
                    Button("trash.put_back", systemImage: "arrow.uturn.backward") {
                        Task { await library.putBack(chosen) }
                    }
                    .disabled(chosen.isEmpty)
                    Spacer()
                    Button("trash.delete_now", systemImage: "trash", role: .destructive) {
                        deleting = Deleting(items: chosen, everything: false)
                    }
                    .disabled(chosen.isEmpty)
                }
            }
        }
        .confirmationDialog(
            deleting.map { $0.everything ? Text("trash.confirm_empty \($0.items.count)") : Text("trash.confirm_delete \($0.items.count)") } ?? Text(verbatim: ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { asked in
            Button("trash.delete_for_good", role: .destructive) {
                Task {
                    if asked.everything {
                        await library.emptyTrash()
                    } else {
                        await library.deleteForGood(asked.items)
                    }
                }
            }
            Button("action.cancel", role: .cancel) {}
        } message: { _ in
            Text("trash.cannot_undo")
        }
        .commandTarget([.selectAll, .refresh], isEnabled: { command in
            command == .refresh || !library.trash.isEmpty
        }, perform: { command in
            switch command {
            case .selectAll: selection = Set(rows)
            case .refresh: Task { await library.load() }
            default: break
            }
        })
        .onChange(of: rows) { selection.formIntersection(rows) }
        .task { await library.loadTrash() }
        .refreshable { await library.loadTrash() }
    }
}
