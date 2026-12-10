import Foundation

/// Answers more than one suite reads, in either app's tests.
enum Fixtures {
    /// `GET /api/me` of a Free account with a 30-day Trash.
    static let me = """
        {"user": {"id": 7, "email": "reader@example.invalid", "name": "Reader", "picture": null},
         "plan": "free", "credits_remaining": 3.5, "period_end": "2027-01-01T00:00:00Z", "chat_min_credits": 5,
         "pack_checkout_available": false, "auto_convert": true, "default_view": "markdown", "console": false,
         "limits": {"upload_max_bytes": 134217728, "accepted_media_types": ["application/pdf", "image/png", "image/jpeg", "text/markdown"],
                    "markdown_media_types": ["text/markdown"], "attachment_max_bytes": 20971520, "attachments_per_message": 8,
                    "attachment_extensions": [".png", ".jpg", ".pdf", ".txt"], "selection_max_chars": 20000, "trash_retention_days": 30}}
        """
}
