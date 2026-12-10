# Mac app and web parity

The Mac app is the iOS app ([ios.md](./ios.md)) built for Mac Catalyst from the same target. It brings the app to the web app's features ([web.md](./web.md)), except buying, and the iPhone and iPad get each feature too unless a section here says otherwise.

This doc is the plan and the contract between the parts of that work. Each part's behaviour lives in its own doc, listed under § Parts.

## Platform

- Mac Catalyst, interface *Optimize for Mac* (`TARGETED_DEVICE_FAMILY = 1,2,6`), deployment target macOS 26.
- `SUPPORTS_MACCATALYST = YES`, `DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER = NO`: the Mac app has the iOS bundle identifier, so one App Store record, one Sign in with Apple App ID and one Google iOS client serve both.
- `SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD = NO`: the iPad binary is not offered on Apple silicon Macs, the Catalyst one is.
- Code that differs on the Mac is fenced with `#if targetEnvironment(macCatalyst)`, never a runtime idiom check, so a missing API is a compile error and not a crash.
- What the Mac has no API for:
  - the document scanner (VisionKit's camera): not offered;
  - `SFSafariViewController`: a web link opens in the default browser through `openURL`;
  - shake to undo: ⌘Z and the Edit menu's Undo;
  - haptics: none.

## App Store

The Mac App Store's rules on top of the iOS app's ([ios.md](./ios.md) § Scope):

- **The sandbox.** `EmaPaper-mac.entitlements`, applied for the Mac SDK alone (`CODE_SIGN_ENTITLEMENTS[sdk=macosx*]`): `com.apple.security.app-sandbox`, `network.client`, `files.user-selected.read-write`, `files.downloads.read-write`, `device.camera` off, and Sign in with Apple. Nothing else.
- **Hardened runtime** on (`ENABLE_HARDENED_RUNTIME = YES`).
- **No purchase and no way to one** (guideline 3.1.1 and 3.1.3): no plans to buy, no checkout, no customer portal, no *Upgrade*, no price, no redeem codes (a code that adds credits is an unlock outside In-App Purchase). The Usage section shows the plan, the credits and the limits the API reports, as facts.
- **No link to the web app**, as on iOS; the legal pages are the only web links.
- `LSApplicationCategoryType` `public.app-category.productivity`.
- The app icon's Mac sizes come from the single 1024 px source in the asset catalog.
- A menu bar with the standard menus (§ The Mac shell), a resizable window with a minimum size, and keyboard access to every action (guideline 4, *Mac apps*).
- Account deletion and the AI data notice are the iOS app's.

## The Mac shell

- One window group; the window has a minimum size of 900 × 600 pt (the scene's `sizeRestrictions`, and the root's own minimum frame). The settings open in a window group of their own, `settings`, which is the one reason the Mac build supports multiple scenes (`UIApplicationSupportsMultipleScenes`, YES for the Mac SDK alone).
- The layout is the iPad's split view: the sidebar (Files, the folder tree, the Agent, the Trash, Settings), the content and, beside a document, the Agent column.
  - The sidebar's folders and its Trash are drop targets: rows dropped on a folder move there, on the Trash go to it.
  - *Settings* in the sidebar opens the settings window on the Mac and a sheet on an iPad; on an iPhone it is the third tab. All three show `SettingsView` as it is, which brings its own navigation (§ Parts, *Settings*).
- The toolbar is the window's: `.toolbar` with the title in the window bar, and the scene's titlebar set to the unified style (`UITitlebar.toolbarStyle`, the Catalyst spelling of `.windowToolbarStyle(.unified)`, which Catalyst does not have).
- The menu bar (SwiftUI `.commands`):
  - **File**: New Document ⌘N, New Folder ⌥⌘N, Upload… ⌘O, New Chat ⇧⌘N, and the system's Close ⌘W.
  - **Edit**: the system's Undo/Redo; Cut, Copy, Paste and Select All, which go to the first responder (a text field, the reader) and reach the library's rows when nothing there takes them; then Find ⌘F, Rename, Duplicate ⌘D, Move to Trash ⌘⌫ and Move Items Here ⌥⌘V (Files).
  - **View**: Document ⌘1, Notes ⌘2, Original ⌘3, Show Outline ⌃⌘O, Show Agent ⌥⌘A, Refresh ⌘R.
  - **Go**: Enclosing Folder ⌘↑, Open ⌘↓, Back ⌘[, Forward ⌘].
  - **Ema Paper**: Settings… ⌘, opens the settings window.
- **The command router.** Each window has one `CommandRouter`, published to the menu bar as a focused scene value. A screen claims the commands it answers while it shows (`.commandTarget`) and lets them go when it leaves; the last claim of a command wins, so a document pushed over a folder takes Find from it, and a menu item with no claim, or whose claim says it does not apply now, is disabled. The Files screen claims File, Edit's file items, Refresh and Go; the document, its views and the Agent claim theirs (§ Parts).
- **Text keeps its keys.** While a text field or a text view is being edited, the commands whose keys text editing uses (Move to Trash ⌘⌫, Enclosing Folder ⌘↑, Open ⌘↓, Back and Forward, and the library's Copy, Paste and Select All) stand down, so ⌘⌫ deletes to the line's start in the composer and never trashes the rows still selected beside it. Rename is the bare Return key of a focused list, not a menu key equivalent, for the same reason.
- Drag and drop: files dragged from Finder onto a folder or the list upload there; rows dragged onto a folder move there; a row dragged out to Finder exports the original (a kept file's bytes, a parse's original, a markdown document's text).
- Keyboard selection in lists follows web.md § Files — the library, *The keyboard is Finder's*: a click selects, ⌘-click and ⇧-click add to it, a double click opens; ↑ and ↓ are the list's own; Return renames, Esc goes to the enclosing folder, and typing a name's first letters selects the first row starting with them.
- Undo is the window's `UndoManager`, so the Edit menu's Undo and Redo, ⌘Z and ⇧⌘Z (and on an iPhone, shake) reach the library's own stack (ios.md § Screens, *Files*).

## Parts

Each part is written in parallel by its own worker, on its own branch, and merged into this branch. A part owns the files listed for it and the doc it writes.

| Part | Doc | Owns |
|------|-----|------|
| **Backend** | [api.md](./api.md) § The app's bearer, [auth.md](./auth.md) | `apps/api`: the app's token on every control-plane route the parts need, never billing's checkout, portal or redeem, and never `/api/admin` |
| **Shell and Files** | this doc § The Mac shell, [ios.md](./ios.md) § Screens | `project.yml`, `Config/`, entitlements, `EmaPaperApp.swift`, `Files/`, `Mac/` |
| **Settings** | [ios-settings.md](./ios-settings.md) | `Settings/`: General, Preferences, Account, Usage (no purchase), Agent (parse and chat settings, instructions, memory, skills, subagents), API keys, MCP connector |
| **Reader and editor** | [ios-editor.md](./ios-editor.md) | `Editor/`: the native markdown document — blocks, math, figures, outline, collapse, find, copy, block editing, slash menu, turn into, move, images, undo, saving with the revision, revisions and revert, and the notes with excerpts, quotes, backlinks and locate |
| **Originals** | [ios-originals.md](./ios-originals.md) | `Originals/`: the PDF (find, page indicator, jump from a block to its place), image, media and text viewers, the More menu, download |
| **Agent** | [ios-agent.md](./ios-agent.md) | `Agent/`: step groups, the diff card and revert, subagent cards, commands and skills, editing a sent message and its versions, context chips, the model pill and the context ring, credits, conversation rename and delete |

### Rules for every part

- Swift 6, strict concurrency, SwiftUI first; UIKit through a representable only where SwiftUI has no control (TextKit editing).
- Third-party code: only SwiftMath (MIT, Swift Package Manager, pinned), for the editor's math (§ Parts, *Reader and editor*). KaTeX stays for the agent's answers until the editor's renderer replaces it.
- New files only under the folders the part owns. A change to a shared file (`API/Models.swift`, `API/APIClient.swift`, `AppModel.swift`, `Files/FilesView.swift`) is the smallest that works and is listed in the part's report.
- Routes go through `APIClient`; a part's routes and payloads sit in `API/<Part>API.swift`.
- New strings go to `apps/ios/l10n/<part>.json` as `{"key": {"en": "…", "zh-TW": "…"}}`, and are merged into `Localizable.xcstrings` when the parts are joined. zh-TW uses Taiwan's words.
- `EmaPaper.xcodeproj` is never edited by hand: `xcodegen generate` makes it when the parts are joined.
- Tests are Swift Testing on stub `URLProtocol`s (ios.md § Tests). No test reaches a network or a paid model.
- Real data only: every figure, model and setting shown is the API's.
