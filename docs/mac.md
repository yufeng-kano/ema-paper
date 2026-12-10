# Mac app

The Mac app is a native macOS app of its own: SwiftUI on macOS with AppKit where SwiftUI has no control, in `apps/macos`. It is a third client of the same API the web app and the iOS app use, and it has the web app's features except buying ([web.md](./web.md)).

It shares the iOS app's model layer and none of its views. The iOS app stays an iPhone and iPad app ([ios.md](./ios.md)); it is not built for Mac Catalyst.

## Why native and not Catalyst

- A Catalyst build is the iPad's views on a Mac: iPad-sized controls, a tab bar's habits, an iPad's lists. Restyled, it still reads as an iPad app.
- The web app's design is Apple's own look (web.md § Design system — light glass): a sidebar, a toolbar, Finder's list, solid white content. A native macOS app draws that with the system's own controls.
- The views are written for the Mac. The models, the API client, sign-in and the markdown parser are shared, so a rule is implemented once.

## Code

```text
apps/
  shared/EmaCore/        # compiled into both apps: no SwiftUI view, no UIKit, no AppKit
    App/                 # AppModel, AppConfig, AccountCaches
    API/                 # APIClient, payloads, errors, SSE, the parts' routes
    Auth/                # OAuth, PKCE, Google's flow, Apple's nonce, the Keychain, tokens
    Library/             # LibraryModel, the selection, undo history, the upload queue
    Document/            # DocumentModel, the original's loader and controller state
    Editor/              # the ported parser, the canonical serializer, excerpts, EditorModel, the saver
    Agent/               # AgentModel, the thread, steps, composer rules, AgentAsk
    Settings/            # the settings' models and store
  ios/                   # the iPhone and iPad app (ios.md)
  macos/
    project.yml          # XcodeGen's input
    EmaPaperMac.xcodeproj
    Config/App.xcconfig  # the deployment's values, placeholders; Local.xcconfig overrides
    EmaPaperMac/         # the Mac's views, its menus and windows, its AppKit bridges
    EmaPaperMacTests/
```

- A file moves into `EmaCore` when it compiles on both platforms without a view. A file that needs a platform type keeps it behind `#if canImport(UIKit)` / `#if canImport(AppKit)` only for a small value such as a colour or an image; anything larger stays in its app.
- `EmaCore` is a folder both XcodeGen projects compile, not a Swift package, so its declarations keep internal access.
- Each app keeps its own `Localizable.xcstrings`. Strings `EmaCore` produces (an error's sentence) live in `EmaCore/Core.xcstrings`, which both apps bundle.
- Third-party code: SwiftMath (MIT), for math, as on iOS ([ios-editor.md](./ios-editor.md)). Nothing else.

## Platform and App Store

- macOS 26, Apple silicon and Intel.
- The bundle identifier is the iOS app's, so one App Store record sells both (universal purchase), one Sign in with Apple App ID serves both, and Google's iOS client serves the Mac too.
- Sign-in is the iOS app's flow ([ios.md](./ios.md) § Signing in): Apple's `ASAuthorizationController` sheet, Google's page in `ASWebAuthenticationSession`, the token exchange, the tokens in the Keychain.
- The sandbox: `com.apple.security.app-sandbox`, `network.client`, `files.user-selected.read-write`, `files.downloads.read-write`, Sign in with Apple. Hardened runtime on.
- No purchase and no way to one (guideline 3.1.1 and 3.1.3): no plans to buy, no checkout, no portal, no *Upgrade*, no price, no redeem code. Usage shows the plan, the credits and the limits as facts. The app cannot create an API key; it lists and revokes them ([api.md](./api.md) § The app's bearer).
- No link to the web app; the legal pages are the only web links.
- `LSApplicationCategoryType` `public.app-category.productivity`.
- Account deletion and the AI data notice are the iOS app's ([ios.md](./ios.md) § Screens).

## Design

The web app's design (web.md § Design system — light glass) drawn with macOS's own controls, at the Mac's density.

- **Type.** The system font. Body and table text 13 pt, secondary 11–12 pt, a screen's large title 26 pt bold; the reader's prose at the web's sizes (web.md § Result viewer).
- **Colour.** The system's: window and content backgrounds, label colours, separators, the accent. The web's tokens are Apple's values, so the two match. Light and dark follow the system or the reader's *Theme*.
- **Controls.** The system's at regular size: toolbar items, segmented controls, `Table`, the source-list sidebar, popovers, sheets, menus. No iOS-sized hit targets, no bottom bar, no floating circles over content.
- **Hover and pointer.** Rows and toolbar items show hover as macOS does; links take the pointing hand.
- A screen is checked against the web app's same screen, side by side, before it is done.

## Windows and menus

- **The main window.** A `NavigationSplitView`:
  - the sidebar, a source list: Files with the folder tree under it, Recently Deleted, and at its foot the account row (avatar, name) whose menu holds the address, Usage, Settings… and Sign Out;
  - the content: the open folder, the Trash, or the open document.
  - Minimum size 900 × 600 pt; the frame is restored.
- **The Files toolbar**: Back and Forward, the folder's path as the title with its item count as the subtitle, then New Document, New Folder, Refresh, the Agent toggle, Upload… and the search field. On the Trash: Empty Trash.
- **A document** opens in the main window's content, and in a window of its own on *Open in New Window*. Its toolbar: Back, the name, the pane switch *Document · Notes · Original* as a segmented control, Outline, Find, Notes Beside, More, and the Agent toggle.
- **The Agent** is a trailing column (`inspector`) beside the Files list or the document, resizable, remembered per window.
- **Settings** is the app's `Settings` scene (⌘,), the system's settings window with a toolbar tab per section: General, Preferences, Account, Usage, Agent, API Keys, MCP.
- **The menu bar** (`.commands`):
  - **File**: New Document ⌘N, New Folder ⇧⌘N, Upload… ⌘O, New Chat ⌥⌘N, Open in New Window, Close ⌘W, Export Original…
  - **Edit**: Undo, Redo, Cut, Copy, Paste, Move Here ⌥⌘V, Duplicate ⌘D, Rename, Move to Trash ⌘⌫, Select All, Find ⌘F, Find Next ⌘G.
  - **View**: Document ⌘1, Notes ⌘2, Original ⌘3, Show Outline ⌃⌘O, Show Notes Beside ⌃⌘N, Show Agent ⌥⌘A, Show Sidebar ⌃⌘S, Zoom In ⌘+, Zoom Out ⌘−, Actual Size ⌘0 for the original, Refresh ⌘R.
  - **Go**: Back ⌘[, Forward ⌘], Enclosing Folder ⌘↑, Open ⌘↓, Recently Deleted ⌥⌘L.
  - **Window** and **Help**: the system's.
- The keys of web.md § Files — the library, *The keyboard is Finder's*, hold in the Files list: arrows, ⇧-arrows, type-ahead, ↩ to rename, ⌘↓ to open, ⌘⌫ to trash.

## Screens

Each screen has the web's behaviour. Its contract is the web's section, and the iOS part doc where `EmaCore` already implements the rule.

- **Files** — web.md § Files — the library. A `Table`: Name (icon and name, a parse's state after it), Date Modified, Kind, Size; sorting, multiple selection, context menus acting on the selection, drag and drop (Finder → upload, rows → a folder or the sidebar, rows → Finder exports the original), spring-loaded folders, inline rename, the parse states and progress, retry, re-convert, convert, Download Original.
- **Recently Deleted** — the Trash: Put Back, Delete Immediately, Empty Trash, the retention line.
- **Document** — web.md § Result viewer and [ios-editor.md](./ios-editor.md): the document at the web's measure, math, figures, outline, folds, find, block editing with the handle, slash menu and selection toolbar, saving with the revision; the notes beside or in their pane, with excerpts and backlinks. The editor's text is an `NSTextView` on TextKit 2.
- **Original** — [ios-originals.md](./ios-originals.md) and media-viewer.md: PDFKit's `PDFView` with thumbnails, find and the jump from a block; the image view; `AVPlayerView`; text; Quick Look for the rest.
- **Agent** — web.md § The agent panel and [ios-agent.md](./ios-agent.md).
- **Settings** — web.md § The settings dialog and [ios-settings.md](./ios-settings.md), without purchase.
- **Sign in** — one window with the mark, a sentence, Sign in with Apple and Sign in with Google.

## Tests

- Swift Testing on stub `URLProtocol`s, as on iOS; no test reaches a network or a paid model.
- `EmaCore`'s tests run in both test targets.
- Each screen is laid out on fixture answers, light and dark, and written as a PNG under `TEST_RUNNER_EMA_SNAPSHOT_DIR` when it is set.
