import Foundation
import Testing
@testable import EmaPaper

/// What a real server answered, read by the app's own types. The payloads were recorded
/// from a local API run on this code (docs/ios.md § Tests), with only the address changed.
@Suite struct RecordedPayloadTests {
    private func read<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try APIClient.decoder.decode(type, from: Data(json.utf8))
    }

    @Test func me() throws {
        let me = try read(Me.self, #"{"user":{"id":1,"email":"reader@example.invalid","name":"Local Developer","picture":null},"plan":"free","credits_remaining":150,"period_end":"2027-01-01T00:00:00+00:00","chat_min_credits":1,"pack_checkout_available":false,"auto_convert":false,"default_view":"markdown","console":false,"limits":{"upload_max_bytes":134217728,"accepted_media_types":["application/pdf","image/jpeg","image/png","image/webp","image/heic","image/heif","text/markdown"],"accepted_extensions":[".pdf",".heic",".jpg",".png",".webp",".md",".markdown"],"markdown_media_types":["text/markdown"],"markdown_extensions":[".md",".markdown"],"markdown_max_bytes":8388608,"image_media_types":["image/png","image/jpeg","image/webp","image/gif","image/heic","image/heif"],"image_max_bytes":20971520,"prompt_max_chars":16000,"attachment_max_bytes":20971520,"attachments_per_message":8,"attachment_extensions":[".bib",".csv",".gif",".heic",".heif",".htm",".html",".jpeg",".jpg",".js",".json",".jsonl",".log",".markdown",".md",".pdf",".png",".py",".r",".rst",".sql",".tex",".toml",".ts",".tsv",".txt",".webp",".xml",".yaml",".yml"],"instructions_max_chars":8000,"memory_max_chars":500,"sections_per_message":4,"section_heading_max_chars":512,"selection_max_chars":16000,"conversation_title_max_chars":80,"idle_compact_lead_seconds":360,"trash_retention_days":30,"file_max_bytes":2000000000}}"#)
        #expect(me.user.id == 1)
        #expect(me.creditsRemaining == 150)
        #expect(me.chatMinCredits == 1)
        #expect(me.defaultView == "markdown")
        #expect(me.limits.selectionMaxChars == 16000)
        #expect(me.limits.attachmentExtensions.contains(".pdf"))
    }

    @Test func library() throws {
        #expect(try read(Library.self, #"{"folders":[],"documents":[]}"#).folders.isEmpty)
        let library = try read(Library.self, #"{"folders":[{"id":1,"parent_id":null,"name":"iOS renamed","path":"iOS renamed"}],"documents":[]}"#)
        #expect(library.folders.map(\.name) == ["iOS renamed"])
        #expect(library.folders.first?.parentID == nil)
    }

    @Test func trash() throws {
        let trash = try read(Trash.self, #"{"trash":[{"id":1,"kind":"folder","name":"iOS renamed","path":"iOS renamed","trashed_at":"2026-12-06T12:43:29.382016+00:00"}]}"#)
        #expect(trash.trash.map(\.name) == ["iOS renamed"])
        #expect(try read(Trash.self, #"{"trash":[]}"#).trash.isEmpty)
    }

    @Test func organized() throws {
        let made = try read(Organized.self, #"{"result":"Made the folder iOS test (folder 1).","done":1,"failed":0,"undo":{"type":"appear","items":[{"kind":"folder","id":1}]}}"#)
        #expect(made.undo?["type"]?.string == "appear")
        let renamed = try read(Organized.self, #"{"result":"Renamed iOS test (folder 1) to iOS renamed.","done":1,"failed":0,"undo":{"type":"rename","item":{"kind":"folder","id":1},"from":"iOS test","to":"iOS renamed"}}"#)
        #expect(renamed.undo?["from"]?.string == "iOS test")
        let trashed = try read(Organized.self, #"{"result":"Moved iOS renamed (folder 1) to the Trash.","done":1,"failed":0,"undo":{"type":"trash","items":[{"kind":"folder","id":1}]}}"#)
        // The record goes back as it came (LibraryModel.undo).
        let body = try JSONEncoder().encode(["step": #require(trashed.undo)])
        #expect(try JSONDecoder().decode([String: JSONValue].self, from: body)["step"] == trashed.undo)
        let undone = try read(Organized.self, #"{"result":"Put back iOS renamed (folder 1): it is at iOS renamed.","done":1,"failed":0,"undo":null}"#)
        #expect(undone.undo == nil || undone.undo?.isNull == true)
    }

    @Test func conversations() throws {
        #expect(try read(ConversationList.self, #"{"conversations":[]}"#).conversations.isEmpty)
    }
}
