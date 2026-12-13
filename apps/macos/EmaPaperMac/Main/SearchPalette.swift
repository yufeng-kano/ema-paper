import SwiftUI

/// The library's search palette, ⌘K and Go › Search Library… (docs/mac.md § Windows and
/// menus, *Search*): the folders and documents whose name holds the query, folders first,
/// at most 50; with the query empty, the recent documents. The arrows move, Return opens,
/// Escape, a click outside or any move of the window closes.
struct SearchPalette: View {
    @Environment(AppModel.self) private var app
    let library: LibraryModel
    let state: WindowState
    @State private var query = ""
    @State private var selected = 0
    @State private var focusRequests = 0

    enum Hit: Identifiable, Equatable {
        case folder(Library.Folder)
        case document(Library.Document)

        var id: String {
            switch self {
            case .folder(let folder): "f\(folder.id)"
            case .document(let document): "d\(document.id)"
            }
        }
    }

    /// The rows for `query`; the `recent` documents when it is empty.
    static func hits(for query: String, in library: LibraryModel, recent: [Library.Document]) -> [Hit] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            return recent.map(Hit.document)
        }
        let folders = (library.library?.folders ?? [])
            .filter { $0.name.localizedStandardContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let documents = (library.library?.documents ?? [])
            .filter { $0.name.localizedStandardContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Array((folders.map(Hit.folder) + documents.map(Hit.document)).prefix(50))
    }

    var body: some View {
        let hits = Self.hits(for: query, in: library, recent: app.recentInLibrary)
        ZStack(alignment: .top) {
            Color.black.opacity(0.08)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { state.showsSearch = false }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ToolbarSearchField(
                        text: $query, prompt: String(localized: "search.prompt"), focusRequests: focusRequests,
                        onSubmit: { if hits.indices.contains(selected) { open(hits[selected]) } },
                        width: nil,
                        onMove: { step in
                            selected = min(max(selected + step, 0), max(hits.count - 1, 0))
                            // VoiceOver stays in the field: the row the arrows reach is said.
                            if hits.indices.contains(selected) {
                                let name = switch hits[selected] {
                                case .folder(let folder): folder.name
                                case .document(let document): document.name
                                }
                                AccessibilityNotification.Announcement(name).post()
                            }
                        },
                        onCancel: { state.showsSearch = false }
                    )
                }
                .padding(10)
                Divider()
                if hits.isEmpty {
                    Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "search.empty" : "search.no_results")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("sidebar.recent")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                // Each row keeps its hit's identity: an `.id` by position made a
                                // row moved by a new query draw the hit it showed before.
                                ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                                    row(hit)
                                        .rowHover(selected: index == selected)
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 340)
                        .fixedSize(horizontal: false, vertical: true)
                        .onChange(of: selected) {
                            if hits.indices.contains(selected) {
                                proxy.scrollTo(hits[selected].id)
                            }
                        }
                    }
                }
            }
            .frame(width: 560)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
            .shadow(color: .black.opacity(0.18), radius: 28, y: 12)
            .padding(.top, 72)
            .accessibilityAddTraits(.isModal)
        }
        .onChange(of: query) { selected = 0 }
        .onAppear { focusRequests += 1 }
        .onExitCommand { state.showsSearch = false }
    }

    /// A row as the Files list draws its name: the system's icon for its type, then the name;
    /// the folder it is in at the right, *All Files* at the top level. The icon is hidden from
    /// accessibility, so the row says its kind as its value, as the Files list's Kind column
    /// does.
    private func row(_ hit: Hit) -> some View {
        let (row, path): (FileRow, String) = switch hit {
        case .folder(let folder): (FileRow(folder: folder), folder.path)
        case .document(let document): (FileRow(document: document), document.path)
        }
        let parent = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? String(localized: "files.all_files")
        return Button { open(hit) } label: {
            HStack(spacing: 8) {
                FileIcon(row: row)
                Text(verbatim: row.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(verbatim: parent)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(verbatim: row.kind))
    }

    /// The move closes the palette (`WindowState.go`).
    private func open(_ hit: Hit) {
        switch hit {
        case .folder(let folder): state.go(.folder(folder.id))
        case .document(let document): state.go(.document(document.id))
        }
    }
}
