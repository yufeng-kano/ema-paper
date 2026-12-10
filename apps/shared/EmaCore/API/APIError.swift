import Foundation

/// The API's one error shape, `{"error": {"type", "message"}}` (docs/api.md § Errors).
struct APIError: Error, Equatable, Sendable {
    let status: Int
    let type: String
    let message: String

    private struct Envelope: Decodable {
        struct Body: Decodable {
            let type: String
            let message: String
        }
        let error: Body
    }

    init(status: Int, type: String, message: String) {
        self.status = status
        self.type = type
        self.message = message
    }

    /// An answer that is not the envelope (a proxy's page, an empty body) is `internal`
    /// with no message, and the app shows its own copy.
    init(status: Int, body: Data) {
        let envelope = try? JSONDecoder().decode(Envelope.self, from: body)
        self.init(
            status: status,
            type: envelope?.error.type ?? "internal",
            message: envelope?.error.message ?? ""
        )
    }
}

extension APIError: LocalizedError {
    /// The app's own copy for the types it has some for, else the server's `message`
    /// (docs/ios.md § The API client).
    var errorDescription: String? {
        switch type {
        case "insufficient_credits": String(localized: "error.insufficient_credits", table: "Core")
        case "storage_full": String(localized: "error.storage_full", table: "Core")
        case "rate_limit": String(localized: "error.rate_limit", table: "Core")
        case "context_full": String(localized: "error.context_full", table: "Core")
        default: message.isEmpty ? String(localized: "error.generic", table: "Core") : message
        }
    }
}

/// The reader has no usable grant: there are no tokens, or a refresh was refused.
struct SignedOutError: LocalizedError {
    var errorDescription: String? { String(localized: "error.signed_out", table: "Core") }
}
