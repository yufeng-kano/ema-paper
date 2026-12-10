import Foundation

/// A document's text and notes as the editor reads and saves them (docs/ios-editor.md
/// § Routes). The control-plane routes take the app's bearer (docs/api.md § The app's
/// bearer); the notes keep the data plane's `If-Match` save the app has always made.
struct DocumentContent: Decodable, Sendable, Equatable {
    let markdown: String
    let revision: String
    let notes: String
    let notesRevision: String

    enum CodingKeys: String, CodingKey {
        case markdown, revision, notes
        case notesRevision = "notes_revision"
    }
}

/// A skill of the reader's, as the menus offer it: the user-invocable ones alone.
struct EditorSkill: Decodable, Sendable, Equatable, Identifiable {
    let name: String
    let description: String
    let userInvocable: Bool
    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description
        case userInvocable = "user_invocable"
    }
}

struct EditorAPI: Sendable {
    let api: APIClient
    let documentID: Int

    private var control: String { "/api/library/documents/\(documentID)" }
    private var data: String { "/v1/library/documents/\(documentID)" }

    private struct Revision: Decodable {
        let revision: String
    }

    /// `GET /api/library/documents/{id}/content`.
    func content() async throws -> DocumentContent {
        try await api.get("\(control)/content")
    }

    /// `PUT /api/library/documents/{id}/content`, the revision the text was made from as
    /// `base_revision`. A 409 `revision_conflict` is thrown as the `APIError` it is.
    func saveContent(_ markdown: String, baseRevision: String) async throws -> String {
        struct Body: Encodable, Sendable {
            let markdown: String
            let base_revision: String
        }
        let answer: Revision = try await api.send("PUT", "\(control)/content", json: Body(markdown: markdown, base_revision: baseRevision))
        return answer.revision
    }

    /// `PUT /v1/library/documents/{id}/notes.md` with `If-Match: "<revision>"`; the new
    /// revision is the answer's.
    func saveNotes(_ text: String, baseRevision: String) async throws -> String {
        var request = api.request("PUT", "\(data)/notes.md")
        request.setValue("\"\(baseRevision)\"", forHTTPHeaderField: "If-Match")
        request.setValue("text/markdown; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(text.utf8)
        let (body, response) = try await api.data(for: request)
        if let answer = try? APIClient.decoder.decode(Revision.self, from: body) {
            return answer.revision
        }
        // The ETag carries the same revision, quoted.
        let tag = response.value(forHTTPHeaderField: "ETag") ?? ""
        return tag.replacing("W/", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }

    /// `POST /api/library/documents/{id}/revisions/{commit}/revert`.
    func revert(commit: String) async throws -> (revision: String, commit: String) {
        struct Answer: Decodable {
            let revision: String
            let commit: String
        }
        let (body, _) = try await api.data(for: api.request("POST", "\(control)/revisions/\(commit)/revert"))
        let answer = try APIClient.decoder.decode(Answer.self, from: body)
        return (answer.revision, answer.commit)
    }

    /// `POST /api/library/images`: `document_id` and `file` as multipart, streamed from disk.
    /// The answer's `path` is `figures/img-….png` (or `.jpg`), the line's target.
    func uploadImage(file: URL, filename: String, mediaType: String) async throws -> String {
        struct Answer: Decodable {
            let path: String
        }
        let (body, contentType) = try await Multipart.body(
            fields: [("document_id", String(documentID))], file: file, filename: filename, mediaType: mediaType
        )
        defer { try? FileManager.default.removeItem(at: body) }
        var request = api.request("POST", "/api/library/images")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (answer, _) = try await api.upload(request, fromFile: body)
        return try APIClient.decoder.decode(Answer.self, from: answer).path
    }

    /// `GET /api/skills`, the user-invocable ones.
    func skills() async throws -> [EditorSkill] {
        struct Answer: Decodable {
            let skills: [EditorSkill]
        }
        let answer: Answer = try await api.get("/api/skills")
        return answer.skills.filter(\.userInvocable)
    }

    /// A figure's crop or an inserted image, from the data plane.
    func picture(_ path: String) async throws -> Data {
        try await api.data(for: api.request("GET", path)).0
    }

    /// The data-plane path of a figure placeholder's crop.
    func figurePath(page: Int, bbox: [Int]) -> String {
        "\(data)/figures/\(page)/\(bbox.map(String.init).joined(separator: ","))"
    }

    /// The data-plane path of an inserted image; only `img-<16 hex>.png|jpg` is one.
    func imagePath(_ name: String) -> String? {
        guard name.wholeMatch(of: /img-[0-9a-f]{16}\.(png|jpg)/) != nil else { return nil }
        return "\(data)/images/\(name)"
    }
}
