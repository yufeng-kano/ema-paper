import Foundation
import Testing
@testable import EmaPaper

@Test func configReadsTheBundle() {
    let config = AppConfig(bundle: .main)
    #expect(config.apiURL.scheme == "https")
    #expect(config.redirectURI.contains("://"))
}
