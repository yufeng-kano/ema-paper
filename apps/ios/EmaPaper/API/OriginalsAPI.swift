import Foundation

// The Originals part's routes (docs/ios-originals.md): converting a kept file, and the
// first bytes of a text file.

/// `POST /api/library/documents/{id}/convert`'s body.
struct ConvertRequest: Encodable, Sendable {
    /// `markdown`: the document opens on its text once the parse succeeds.
    let view: String?
}

/// The first bytes of a file, and whether there is more of it.
struct FilePrefix: Equatable, Sendable {
    let data: Data
    /// The file's whole length, when the answer says it.
    let total: Int64?
    let isCut: Bool
}

extension APIClient {
    /// Converts a kept PDF or image into a parsed document (docs/api.md
    /// `POST /api/library/documents/{id}/convert`). The answer's row is not read: the caller
    /// reads the document and the library again.
    func convert(documentID: Int, view: String?) async throws {
        var request = request("POST", "/api/library/documents/\(documentID)/convert")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ConvertRequest(view: view))
        try await data(for: request)
    }

    /// At most `limit` bytes from the start of `path`, read with one `Range` request; a
    /// server that answers the whole file is read only that far. A 416 is an empty file.
    func prefix(_ path: String, limit: Int) async throws -> FilePrefix {
        var request = request("GET", path)
        request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        let (chunks, response) = try await chunks(for: request)
        if response.statusCode == 416 {
            return FilePrefix(data: Data(), total: 0, isCut: false)
        }
        var body = Data()
        guard (200..<300).contains(response.statusCode) else {
            for try await chunk in chunks where body.count < 65536 {
                body.append(chunk)
            }
            throw APIError(status: response.statusCode, body: body)
        }
        for try await chunk in chunks {
            body.append(chunk)
            // Dropping the stream here cancels the rest of a whole-file answer.
            if body.count >= limit {
                break
            }
        }
        let total: Int64? = if response.statusCode == 206 {
            response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
        } else {
            response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        }
        let isCut = total.map { $0 > Int64(limit) } ?? (body.count > limit)
        return FilePrefix(data: body.prefix(limit), total: total, isCut: isCut)
    }
}
