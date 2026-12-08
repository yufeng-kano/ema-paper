import Foundation

struct SSEEvent: Equatable, Sendable {
    var id: String?
    var event: String
    var data: String
}

/// Reads a `text/event-stream` body from raw bytes, however the transport cut them: a frame,
/// a line or one character may arrive in pieces. Lines end with LF or CRLF, as the API
/// writes them.
struct SSEParser {
    private var line: [UInt8] = []
    private var id: String?
    private var event = ""
    private var data: [String] = []

    mutating func feed(_ bytes: some Sequence<UInt8>) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in bytes {
            if byte != UInt8(ascii: "\n") {
                line.append(byte)
                continue
            }
            if line.last == UInt8(ascii: "\r") {
                line.removeLast()
            }
            // Decoded a whole line at a time, so a character split across chunks is whole.
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            if text.isEmpty {
                if !data.isEmpty {
                    events.append(SSEEvent(id: id, event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n")))
                }
                event = ""
                data = []
                continue
            }
            if text.hasPrefix(":") {
                continue  // a comment: the keepalive
            }
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let field = String(parts[0])
            var value = parts.count > 1 ? String(parts[1]) : ""
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
            switch field {
            case "id": id = value
            case "event": event = value
            case "data": data.append(value)
            default: break
            }
        }
        return events
    }
}
