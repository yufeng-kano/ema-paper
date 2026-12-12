import SwiftUI

/// The library's search palette, ⌘K and the sidebar's Search row (docs/mac.md § Windows and
/// menus, *Search*): the folders and documents whose name holds the query, folders first,
/// at most 50; with the query empty, the recent documents. The arrows move, Return opens,
/// Escape or a click outside closes.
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

    /// The rows for `query`; the `recent` documents still in the library when it is empty.
    static func hits(for query: String, in library: LibraryModel, recent: [Int]) -> [Hit] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            return recent.compactMap { library.document($0) }.map(Hit.document)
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
        let hits = Self.hits(for: query, in: library, recent: app.recentDocuments)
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
                        onMove: { step in selected = min(max(selected + step, 0), max(hits.count - 1, 0)) },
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
                                    Button { open(hit) } label: { row(hit) }
                                        .buttonStyle(.plain)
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

    private func row(_ hit: Hit) -> some View {
        let (symbol, name, place): (String, String, String) = switch hit {
        case .folder(let folder): ("folder", folder.name, parentPath(folder.path))
        case .document(let document): (FileRow.symbol(of: document), document.name, parentPath(document.path))
        }
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(verbatim: name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(verbatim: place)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .contentShape(Rectangle())
    }

    /// The folder an item is in, by its path; *All Files* at the top level.
    private func parentPath(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return String(localized: "files.all_files") }
        return String(path[..<slash])
    }

    private func open(_ hit: Hit) {
        state.showsSearch = false
        switch hit {
        case .folder(let folder): state.go(.folder(folder.id))
        case .document(let document): state.go(.document(document.id))
        }
    }
}
