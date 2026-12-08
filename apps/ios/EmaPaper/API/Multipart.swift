import Foundation

/// A `multipart/form-data` body written to a file, so an upload never holds the file in
/// memory (docs/ios.md § The API client).
enum Multipart {
    /// Writes the text `fields` and then `file` as the part `file`, and returns the body's
    /// file and the `Content-Type` to send it with. The caller deletes the body.
    static func body(fields: [(name: String, value: String)], file: URL, filename: String, mediaType: String) async throws -> (body: URL, contentType: String) {
        let boundary = "ema-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).multipart")
        FileManager.default.createFile(atPath: body.path(percentEncoded: false), contents: nil)
        let output = try FileHandle(forWritingTo: body)
        defer { try? output.close() }
        for field in fields {
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n\(field.value)\r\n".utf8))
        }
        // A quote or a line break in the name would end the header early.
        let safeName = filename.replacing(/["\r\n]/, with: "_")
        try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(mediaType)\r\n\r\n".utf8))
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, "multipart/form-data; boundary=\(boundary)")
    }
}
