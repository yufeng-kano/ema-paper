import Foundation
import Testing
@testable import EmaPaper

/// The iPad keyboard's command router (docs/ios.md § Keyboard and commands).
@Suite struct CommandRouterTests {
    @Test @MainActor func theLastClaimWinsAndAClaimLeavesWithItsScreen() {
        let router = CommandRouter()
        let performed = Locked<[String]>([])
        let folder = UUID()
        let document = UUID()
        #expect(!router.canPerform(.find))
        router.claim([.find, .newFolder], owner: folder) { command in performed.withLock { $0.append("folder \(command)") } }
        router.claim([.find], owner: document, isEnabled: { _ in true }) { command in performed.withLock { $0.append("document \(command)") } }
        router.perform(.find)
        router.perform(.newFolder)
        router.release(document)
        router.perform(.find)
        #expect(performed.withLock { $0 } == ["document find", "folder newFolder", "folder find"])
        router.claim([.duplicate], owner: folder, isEnabled: { _ in false }) { _ in performed.withLock { $0.append("never") } }
        #expect(!router.canPerform(.duplicate))
        router.perform(.duplicate)
        #expect(!performed.withLock { $0 }.contains("never"))
        // A claim replaces the same owner's earlier one.
        #expect(!router.canPerform(.newFolder))
    }
}
