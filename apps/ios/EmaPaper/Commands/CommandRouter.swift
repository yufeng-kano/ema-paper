import SwiftUI
import UIKit

/// What an iPad's keyboard shortcuts can ask of a window (docs/ios.md § Keyboard and
/// commands).
enum AppCommand: Hashable, Sendable {
    // File
    case newDocument, newFolder, upload, newChat
    // Edit, past the system's own
    case copy, paste, selectAll, moveHere, find, rename, duplicate, moveToTrash
    // View
    case showDocument, showNotes, showOriginal, showOutline, showAgent, refresh
    // Go
    case enclosingFolder, open, back, forward
    // The app menu
    case settings

    /// The commands whose keys text editing uses: they stand down while a text field or a
    /// text view is being edited, so ⌘⌫ deletes to the line's start in the composer.
    var yieldsToText: Bool {
        switch self {
        case .copy, .paste, .selectAll, .moveHere, .moveToTrash, .enclosingFolder, .open, .back, .forward, .rename, .duplicate: true
        default: false
        }
    }
}

/// One window's commands: each screen claims the ones it answers while it shows, and the
/// last claim of a command wins (docs/ios.md § Keyboard and commands, *The command router*).
@MainActor
@Observable
final class CommandRouter {
    struct Claim {
        let owner: UUID
        let commands: Set<AppCommand>
        let isEnabled: @MainActor (AppCommand) -> Bool
        let perform: @MainActor (AppCommand) -> Void
    }

    private var claims: [Claim] = []

    func claim(_ commands: Set<AppCommand>, owner: UUID, isEnabled: @escaping @MainActor (AppCommand) -> Bool = { _ in true }, perform: @escaping @MainActor (AppCommand) -> Void) {
        claims.removeAll { $0.owner == owner }
        claims.append(Claim(owner: owner, commands: commands, isEnabled: isEnabled, perform: perform))
    }

    func release(_ owner: UUID) {
        claims.removeAll { $0.owner == owner }
    }

    private func claim(for command: AppCommand) -> Claim? {
        claims.last { $0.commands.contains(command) }
    }

    func canPerform(_ command: AppCommand) -> Bool {
        if command.yieldsToText, TextEditingMonitor.shared.isEditing {
            return false
        }
        guard let claim = claim(for: command) else { return false }
        return claim.isEnabled(command)
    }

    func perform(_ command: AppCommand) {
        guard canPerform(command), let claim = claim(for: command) else { return }
        claim.perform(command)
    }
}

/// Whether a text field or a text view is being edited anywhere in the app: the commands
/// whose keys text uses stand down meanwhile (docs/ios.md § Keyboard and commands, *Text
/// keeps its keys*).
@MainActor
@Observable
final class TextEditingMonitor {
    static let shared = TextEditingMonitor()

    private(set) var isEditing = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let begins: [Notification.Name] = [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification]
        let ends: [Notification.Name] = [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification]
        for name in begins {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TextEditingMonitor.shared.isEditing = true }
            })
        }
        for name in ends {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TextEditingMonitor.shared.isEditing = false }
            })
        }
    }
}

extension FocusedValues {
    /// The focused window's router, which the menu bar sends its commands to.
    @Entry var commandRouter: CommandRouter?
}

extension View {
    /// Claims `commands` on the window's router while this view shows. `isEnabled` says
    /// whether one applies now; it is read as the menu is drawn, so what it reads should
    /// be observable.
    func commandTarget(_ commands: Set<AppCommand>, isEnabled: @escaping @MainActor (AppCommand) -> Bool = { _ in true }, perform: @escaping @MainActor (AppCommand) -> Void) -> some View {
        modifier(CommandTarget(commands: commands, isEnabled: isEnabled, perform: perform))
    }
}

private struct CommandTarget: ViewModifier {
    let commands: Set<AppCommand>
    let isEnabled: @MainActor (AppCommand) -> Bool
    let perform: @MainActor (AppCommand) -> Void
    @Environment(CommandRouter.self) private var router: CommandRouter?
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { claim() }
            .onDisappear { router?.release(owner) }
            // The closures read the view's latest state: claimed again as it changes.
            .onChange(of: commands) { claim() }
    }

    private func claim() {
        router?.claim(commands, owner: owner, isEnabled: isEnabled, perform: perform)
    }
}
