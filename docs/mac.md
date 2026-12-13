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
    Settings/            # the settings' models and store, the theme and the reader's margins
    Core.xcstrings       # the strings the models produce
  shared/EmaCoreTests/   # EmaCore's tests and the fixtures they share, compiled into both test targets
  ios/                   # the iPhone and iPad app (ios.md)
  macos/
    project.yml          # XcodeGen's input
    EmaPaperMac.xcodeproj
    Config/App.xcconfig  # the deployment's values, placeholders; Local.xcconfig (gitignored) overrides
    EmaPaperMac/
      App/               # the app: its scenes, the root view
      SignIn/            # the sign-in window
      Main/              # the main window: the split view, the sidebar, the window's state
      Files/             # the Files table, Recently Deleted, the parse sheets
      Document/          # the document's screen, its toolbar, the notes beside and its own window
      Editor/            # the editor: one NSTextView on TextKit 2, its blocks, gutter, menus, math and pictures
      Originals/         # the Original pane: PDFKit, the image view, the player, text, Quick Look
      Agent/             # the Agent column: the thread, the answers, the composer, the conversation list
      Settings/          # the Settings scene
      Account/           # the AI data notice
      Commands/          # the menu bar
      Resources/         # Localizable.xcstrings, the asset catalog, the privacy manifest, ThirdPartyNotices.txt
    EmaPaperMacTests/    # the screen tests, one file per part, the review fixes' tests, and the window state's
```

- A file moves into `EmaCore` when it compiles on both platforms without a view. A file that needs a platform type keeps it behind `#if canImport(UIKit)` / `#if canImport(AppKit)` only for a small value such as a colour or an image; anything larger stays in its app.
- `EmaCore` is a folder both XcodeGen projects compile, not a Swift package, so its declarations keep internal access.
- Each app keeps its own `Localizable.xcstrings`. Strings `EmaCore` produces (an error's sentence) live in `EmaCore/Core.xcstrings`, which both apps bundle and read with `table: "Core"`.
- The zh-TW copy takes the system's words where the system has one: Undo is 還原 and Undone 已還原 in both apps and in `Core.xcstrings`, as the Mac's Edit menu and iOS's shake to undo say it. The web keeps 復原 (web.md § Files — the library, *Undo*).
- The Mac target's product is *Ema Paper* and its module `EmaPaper`, the iOS app's, so the shared tests' `@testable import EmaPaper` reaches either app.
- Third-party code: SwiftMath (MIT), for math, as on iOS ([ios-editor.md](./ios-editor.md)). Nothing else.
- `Resources/ThirdPartyNotices.txt` carries the notices of what the Mac app bundles from others, which Account › *Acknowledgements…* shows: SwiftMath's, iosMath's (SwiftMath is its port), and those of SwiftMath's math fonts, under the SIL Open Font License 1.1 and the GUST Font License. Its licence texts are SwiftMath's own files (`LICENSE`, and `LICENSE`, `OFL.txt` and `GUST-FONT-LICENSE.txt` of its `mathFonts.bundle`), copied unchanged, and each font's notice is the copyright its file's name table states. A `# ` line opens a section and names it by the package or the licence, in the system font. The file holds no words of the app's: what the sheet says of its own is in the string catalog. A new SwiftMath version, or another package, means the file is made again the same way from the new checkout. The repository's `THIRD_PARTY_NOTICES`, the web viewer's and the iOS app's, is not bundled.
- A screen's search field is AppKit's search field in a toolbar item of the screen's own, not `.searchable`: SwiftUI gives every search field of a window the one toolbar identifier `com.apple.SwiftUI.search`, and its toolbar stops the app when the next screen's field goes in before the last one is out. Opening a document from the files list and turning a PDF's Original to its Document pane both did in the signed app.

## Platform and App Store

- macOS 26, Apple silicon and Intel.
- The bundle identifier is the iOS app's, so one App Store record sells both (universal purchase), one Sign in with Apple App ID serves both, and Google's iOS client serves the Mac too.
- Sign-in is the iOS app's flow ([ios.md](./ios.md) § Signing in): Apple's `ASAuthorizationController` sheet, Google's page in `ASWebAuthenticationSession`, the token exchange, the tokens in the Keychain.
- The sandbox: `com.apple.security.app-sandbox`, `network.client`, `files.user-selected.read-write`, `files.downloads.read-write`, Sign in with Apple. Hardened runtime on.
- No purchase and no way to one (guideline 3.1.1 and 3.1.3): no plans to buy, no checkout, no portal, no *Upgrade*, no price, no redeem code. Usage shows the plan, the credits and the limits as facts. The app cannot create an API key; it lists and revokes them ([api.md](./api.md) § The app's bearer).
- No link to the web app; the legal pages are the only web links.
- `LSApplicationCategoryType` `public.app-category.productivity`.
- The privacy manifest is the iOS app's (`PrivacyInfo.xcprivacy`): the email address and the reader's content, linked and for the app's function, no tracking; `UserDefaults` read for the app's own settings.
- Account deletion and the AI data notice are the iOS app's ([ios.md](./ios.md) § Screens).

## Design

The Mac app is a library of papers that are read: a file converted to a document, read beside its original, with the reader's notes and the agent at hand. Its look is the app's own, the web's (web.md § Design system — light glass: Apple's look held back, glass only on the controls that float, solid content, one accent), drawn with the Mac's own controls. Its layout is the work's: places at the left, the document in the middle, the notes and the agent beside it.

- **Places, then work.** The sidebar lists places alone: the library's folders and Recently Deleted, as Finder's does. What acts is the toolbar's and the menu bar's: New Document, New Folder and Upload… in the Files toolbar and the File menu, search in the toolbar's field and ⌘K. The documents last opened are File › Open Recent and the ⌘K palette's empty state, not a list in the sidebar.
- **Reading first.** A document opened in the main window from a folder or the Trash puts the library's sidebar away, as the web's viewer fills its window: the document takes the middle, the notes at its left and the Agent at its right when they are asked for, as on the web (web.md § Column widths). A document opened from another keeps the sidebar as the reader left it. Going back to a folder or the Trash brings back a sidebar a document put away, unless the reader showed or hid it meanwhile; one the reader hid before the document stays hidden. ⌃⌘S shows it at any time.
- **The toolbar** is the system's, its items in the system's glass groups, as the web's toolbar capsules are. Each place's items are listed under § Windows and menus. A toggle that is on shows the system's on state.
- **Type.** The system font. UI text 13 pt, secondary 11–12 pt, section headers 11 pt semibold in the secondary colour, an empty state's title 17 pt semibold. The reader's prose at the web's sizes (web.md § Result viewer).
  - A sheet that asks before it acts is 460 pt wide: its title 17 pt semibold, its text 13 pt in the label colour, a paragraph to a block, the buttons at the right of its foot. The AI notice and the parse sheet that may follow it (retry, re-convert, convert) share it, so the two read as one step; the retry's pages and the model come between the document and the note (§ Screens, *Files*).
- **Colour.** The system's label, background, separator and fill colours, and the accent.
  - Four colour sets in the asset catalog, the neutral grays of the web's fills, each with dark and increased-contrast variants: `RowHover` (a row under the pointer), `RowSelected` (a selected or pressed row in a list of SwiftUI rows: the palette, the outline, the composer's commands), `Bubble` (the reader's own message in the Agent: the web's `--rail` gray, neutral where the web's own bubble takes the accent) and `Chip` (an attachment, the composer's scope, a tag, a parse's state, inline code in the reader's text).
  - The accent marks what is chosen or about to act, as on the web: the selection of a focused list, the sidebar's glyphs, links, Upload…, Send, focus. Never a heading or body text.
  - Status has its own hues and always a word with them: red for a failed parse, the secondary colour for one on its way.
- **The Files list** is Finder's list view: each row's icon is the system's for its type (the folder, a PDF, an image, a Markdown document, any other file's own), at 16 pt, the four columns, the parse's state as a chip after the name. The parse sheet's document and the Trash's Original Location show the same icons. Its sidebar is Finder's too: the glyphs in the accent.
- **Rows.** 13 pt text, a rounded highlight (6 pt radius), hover shown with `RowHover`. The sidebar and the Files `Table` keep the system's selection, which takes the accent while the list has focus.
  - The Files and Trash tables keep the system's hairline under each row, where the web's rows have none (web.md § Design system, `DataTable`). Nothing tried hides it: `listRowSeparator(.hidden)` and `listRowSeparatorTint(.clear)` on the cells or the table, `alternatingRowBackgrounds(.disabled)`, the inset and bordered table styles, and AppKit's `.plain` and `.fullWidth` styles set on the table underneath all still draw it. Clearing the AppKit table's grid colour leaves the rows already drawn as they were, and the row views made after it raise an exception inside SwiftUI.
- **Reading and conversation columns** are centred at the reader's measure with room between lines, and draw no boxes around the text.
- **Controls.** The system's at regular size: segmented controls, `Table`, the source list, popovers, sheets, menus. No iOS-sized hit targets, no bottom bar, no floating circles over content.
- **Hover and pointer.** Rows show hover; links take the pointing hand. The Files path's steps are links in the secondary colour that turn primary under the pointer.
- **The reader's text.** A link, a section link included, is the accent alone, with no fill behind it. Inline code sits on a `Chip` with rounded corners (4 pt) and 4 pt of room on either side of its glyphs, as the web's code span; code that opens a paragraph is indented by that room. Where a code span starts a line it wrapped onto, or goes on past a line's end, its chip is flush with its text on that side, inside the column. In a table cell, inline code is a square `Chip` fill with no room, as a cell is drawn as one string. Emphasis in a script the system italic does not cover (CJK, whose face has no italic) is that face slanted, as a browser slants it. A find hit's box spans its word's glyphs, from the ascender to the descender, on any line; the room beside inline code is not part of it.
- Light and dark follow the system or the reader's *Theme*. A screen is checked in both, side by side with its shot from before the change, before it is done.

## Windows and menus

- **The main window.** A `NavigationSplitView`:
  - the sidebar, a source list of places: *Library*, All Files with the folder tree under it, then Recently Deleted with its count. At its foot the account row, the web's (web.md § The account menu): the avatar and the name, whose menu holds the address, Usage, Settings… and Sign Out. An account with no name shows its address before the `@`. The plan is Usage's, not the row's.
  - the content: the open folder, the Trash, or the open document.
  - The documents last opened on this Mac, newest first, at most eight, are File › Open Recent and the search palette's empty state. The list is the app's, kept per account in its defaults and forgotten at sign-out; a document no longer in the library drops out of it.
  - Minimum size 900 × 600 pt; the frame is restored.
- **Search** (⌘K, Go › Search Library…) opens a palette over the window: a field, and under it the library's folders and documents whose name holds the query, folders first, at most 50. With the query empty it lists the recent documents. Each row has the Files list's icon for its type, and the folder it is in at the right; VoiceOver reads its kind, as the Files list's Kind column says it, and says the name of the row the arrows reach while the caret stays in the field. The arrows move, Return opens the row, Escape or a click outside closes. Opening a folder goes to it; a document opens in the window. Any move of the window closes the palette, File › Open Recent and Back included. The Files search field still filters the open folder's rows.
- **The Files toolbar**: Back and Forward; the folder's path from *All Files*, each step a link, the item count after it. With more than one row selected the count reads *3 of 12 selected* (*已選取 3 個，共 12 個項目*), counting the selected rows the list shows. In a narrow window the folder names truncate before the item count, each whole in its help tag; the selection's count stays whole instead, and the path gives way step by step: the ancestors first, then the folder's own name, until the count stands alone; where that does not fit either, as at the window's minimum width in Chinese, the selected number stands alone: *3 selected* (*已選取 3 個*). At the right New Document and New Folder as one group, Upload… with its title and an upload glyph in the accent, the one control that says Upload, then the search field, 200 pt and 160 pt beside the Agent, and the Agent toggle. The field narrows and widens as the column opens and closes. Refresh is View › Refresh ⌘R and the list's own context menu. On the Trash: the title, the count (*N of M selected* likewise, M the Trash's total) and the retention line, Empty Trash and the Agent toggle at the right; View › Refresh ⌘R reads the Trash again.
- **A document** opens in the main window's content, and in a window of its own on *Open in New Window*.
  - Its toolbar: Back and Forward (not in a document's own window), the name with *Not saved* after it in the secondary colour while a save fails, the pane switch *Document · Notes · Original* as a segmented control after the name; at the right the original's zoom (out, the level and in, as one group), the toggles Outline, Notes Beside (Thumbnails on a PDF) and the Agent as one group, More, and the find field.
  - In a narrow window the toolbar gives up its middle first, the pane switch and the zoom going to its overflow menu: the name, the side toggles (Outline, Notes Beside or Thumbnails, the Agent), More and the find field stay to the last. That order is set on macOS 26.1 and later; on 26.0 the toolbar gives way in the system's default order.
  - The notes beside stand at the document's left, as on the web, under a slim head with their name, a section header in line with their text, with a grip: 240–560 pt wide, holding at those bounds while it is dragged, 320 at first and on a double-click on the grip, hidden when dragged under 120 pt. The toolbar's Notes Beside and ⌃⌘N show and hide them; its glyph is a note's, the sidebar's being the library's and the thumbnails'. The toolbar stays one surface over the notes and the document.
  - Find is the document's and a PDF original's; the notes alone have none, as on iOS, nor has any other original. The field reads *Find in document…* or *Find in original…*; while a query is in, the count and the steps up and down stand before it, in its glass. The count reads *No matches* when nothing matches, over the document and the PDF alike, as on the web.
  - A parse on its way shows its empty state, the pages done centred under the bar. A document no longer in the library, trashed or deleted for good, shows that it may be in Recently Deleted, under the name last known: *Go to Recently Deleted* in the main window, *Close* in a document's own window. Its toolbar keeps the Agent toggle, and View › Show Agent ⌥⌘A works in either window: the Agent column stays as it was, with the Undo of a trash the Agent made.
  - More holds the facts, *Convert to Markdown…* on a file kept as a file, and Export Original…; retry and re-convert are the Files list's, as on the web.
  - A document's own window publishes no window state, so Go, New Chat and the Files items are disabled while it is in front, and File › Open Recent opens a document in a window of its own. Signing out closes it. The library is read every 2 s while a parse is on its way, by the app and not a window, so a document window alone still sees its parse finish.
- **The Agent** is a trailing column (`inspector`) beside the Files list or the document, resizable, remembered per window.
  - Its conversations are the open document's on a document and the library's on a folder; the Trash keeps the last folder's. The column's models outlive its closing, and a New Chat made while it is closed holds.
  - Its items are declared in the column and stand in the window's toolbar: the conversation's title with a chevron, which opens the conversation list as a popover (rename inline, delete with a confirmation, New), and New Conversation.
    - In a document's own window they stand over the column, in the toolbar's part for the inspector.
    - In the main window the inspector is inside the split view's detail, so they follow the detail's own items, after the Agent toggle at the toolbar's end. The search field narrows beside the column, and can still reach over its edge in a wide window.
    - The column has no head row and no close button of its own: the toolbar's Agent toggle and View › Show Agent ⌥⌘A show and hide it, and its items go with it.
    - At the Files window's minimum size these two are the items that go to the toolbar's overflow, never the Files toolbar's own. There the title is *Conversations*, and it opens the list from the column; New Conversation starts one.
  - Answers are drawn natively from the editor's markdown parser and SwiftMath: text, formulas, tables, code and quotes; a figure shows its caption. A library link moves the window, a web link opens the browser. In a document's own window, a link to another document opens it in a window of its own and a folder link is not followed: the folders are the main window's.
  - The reader's messages stand in a neutral `Bubble` at the right; the answers are plain text across the column. A turn's room is before the reader's message, and its answer follows close under it. A step's mark stands at the trailing edge of its row, a library step's Undo before it; its detail (where items went, which lines were read) is in the secondary colour.
  - The composer is one rounded field pinned at the foot: the chips and the text on top, and in its foot Attach (+) and Commands (/) at the left, then the scope as a `Chip`; at the right the model and its effort as a small text menu, the level named as an effort (`agent.model.effort`), so a level of one character is not read as a language, the context ring, and a round Send.
    - The chip is the one thing that names where the message goes: the Trash keeps the last folder's conversations, and attachments hold the old folder, while the window shows another place.
    - When the foot is short of room, as at the column's default width once the ring shows its percentage, the model's name is cut short first, down to 56 pt, then the chip's name, down to 64 pt; only below that, as at the minimum width, does the chip keep its glyph alone. Never the icons, the effort, the ring or Send. A name cut to its first word may not tell two models of one family apart; the menu lists them whole.
  - The context ring shows once the conversation holds context: a pie on a visible track, so it never reads as a spinner, with the percentage beside it past 70 %, where its hue turns orange, then red past 90 %.
  - A turn's credits are in the secondary colour, not the accent iOS gives them ([ios-agent.md](./ios-agent.md) § The thread): on the Mac the accent is kept for what acts (§ Design).
  - The composer is a text view of two to eight lines: Return and ⌘↩ send, ⇧↩ breaks the line, a Return that confirms an input method's composition is the input method's, and Send waits for it; ⌘. stops. Files attach by the picker, a paste or a drop on the column.
  - A send asks the AI notice first, as the Files list's convert does. Errors are a line above the composer.
  - Beside a document, an asked section goes with its text, an answer's section link, the scope glyph and the title in the accent as one link, scrolls the document to it, and an edit by the agent reads the document again, as on iOS.
  - The section link's glyph never ends a line alone, and a title of up to 16 characters never breaks across lines. A longer title wraps at its own breaks. A short title copies with the invisible joiners that hold it together, so a search for the copy finds no match.
  - Not yet: the document's live selection as the composer's chip (`reading`). A passage goes with *Ask the Agent*; the iOS app passes no live selection either.
- **Settings** is the app's `Settings` scene (⌘,), the system's settings window with a toolbar tab per section: General, Preferences, Account, Usage, Agent, API Keys, MCP. The seven tabs stand in its toolbar, each a glyph over its name, and the window takes the open tab's name as its title.
  - Not yet seen in the signed app: the seven tabs all shown in its toolbar, and the title following the tab, in English and Chinese. A stand-in `Settings` scene with the same tabs at 680 pt showed both; the test window cannot (§ Tests).
  - Each tab is a grouped form 680 pt wide. The account menu's Usage and Settings… open Usage and General, in an open window too; ⌘, opens the tab last shown, which is not kept across launches.
  - *Language* opens System Settings › Language & Region, which sets a Mac app's language. A row that leaves the app, *Language* and the legal pages, ends in one glyph, `arrow.up.forward.app`.
  - The theme is the account's: signed out, or signed in before the account is read, *Theme* is the system's and disabled, and the group's foot says why: to sign in, or that it waits for the account.
  - Account has three groups: *Account*, the avatar, the name and the address with Sign Out at the right, the plan and the credits left; *Legal*, the privacy policy, the terms and *Acknowledgements…*, which opens the notices in a sheet; and Delete Account… alone in the last group, with a line under it on what it removes. The Delete Account sheet names the address to type, which is also the field's placeholder.
  - Usage's plan row says the subscription's state at its right, *Cancelled · ends {date}* or *Renews {date}*; what that means stays under the group. Every row title of the form is in the regular weight. A pack's state is a word with its dot at the row's right: what is left, the dot lit, or *Refunded* or *Expired*; what is left reads in the primary colour, granted and spent in the secondary. *See all* opens a sheet as tall as its packs, up to a height it then scrolls in.
  - The Agent tab switches *Parse · Chat*. Its prompts, the context, memories, skills and subagents are edited in sheets; the instructions and the memory file inline with Cancel and Save, as on the web. Where it parts from the web:
    - Parse's model and the coordinate format the pipeline asks it for are two labelled rows; the web shows the format under the model on hover. With no fallback model, *Failed pages* drops its line about the fallback.
    - Tools are read-only rows: each tool's name, then its id monospaced in the secondary colour, as the subagent editor names them; the web draws mono chips.
    - Add Memory, New Skill and New Subagent are bordered buttons at the foot of their groups, not in the headers.
    - The memory search is AppKit's search field. A pinned memory's pin stands after its kind, in the secondary colour, so every memory's text starts at the same edge.
    - An editor's count stands at the right directly under its box; its Cancel and Save, where it has them, on the row below. The check's instructions apply from the next conversion, the chat agent's from the next turn.
    - A prompt's tokens and the skill's `$ARGUMENTS` are small bordered buttons with a plus. The tokens wrap onto further lines when they don't fit the sheet's width, as the chat agent's five do.
    - The sheets are as tall as their content: only their editors scroll. *What the Agent Receives* grows as its rows open, up to a height past which its list scrolls. A built-in skill's or subagent's name is plain text, not a disabled field, and every editor's Save, the memory editor's too, waits for a change.
  - Usage has a Refresh button, small and bordered, at the right of the *Last updated* line; the other tabs read again when opened. A key is revoked, and a memory acted on, by its button or its context menu.
  - Signed out, the tabs that read the account say *Sign in to see these settings.* and send nothing.
- **The menu bar** (`.commands`):
  - **File**: New Window (the main window), New Document ⌘N, New Folder ⇧⌘N, Upload… ⌘O, New Chat ⌥⌘N, Open in New Window, Open Recent (the documents last opened: in the main window in front, else in a window of its own), Close ⌘W, Export Original…
  - **Edit**: Undo, Redo, Cut, Copy, Paste, Move Here ⌥⌘V, Duplicate ⌘D, Rename, Move to Trash ⌘⌫, Select All, Find ⌘F, Find Next ⌘G, Find Previous ⇧⌘G. While the Trash shows, Put Back ⌘⌫ and Delete Immediately… ⌥⌘⌫ stand in place of Move to Trash.
  - **View**: Document ⌘1, Notes ⌘2, Original ⌘3, Show Outline ⌃⌘O, Show Notes Beside ⌃⌘N, Show Agent ⌥⌘A, Show Sidebar ⌃⌘S, Zoom In ⌘+, Zoom Out ⌘−, Actual Size ⌘0 for the original, Refresh ⌘R.
  - **Go**: Back ⌘[, Forward ⌘], Enclosing Folder ⌘↑, Open ⌘↓, Recently Deleted ⌥⌘L, Search Library… ⌘K.
  - **Window** and **Help**: the system's.
- The keys of web.md § Files — the library, *The keyboard is Finder's*, hold in the Files list: arrows, ⇧-arrows, type-ahead, ↩ to rename, ⌘↓ to open, ⌘⌫ to trash. In the Trash, as in Finder's, ⌘⌫ puts the selection back and ⌥⌘⌫ deletes it for good once the confirmation is answered.

## Screens

Each screen has the web's behaviour. Its contract is the web's section, and the iOS part doc where `EmaCore` already implements the rule.

- **Files** — web.md § Files — the library. A `Table` with the web's four columns: Name (icon and name, a parse's state after it), Kind, Size and Date Added, Size and the date aligned right with their headers; Kind in the web's words (*PDF document*, *PNG image*, *Markdown document*, and the system's name for any other file's type); the web's Size (a folder shows none); the date with its time and without its year in the current year, and of an earlier year the day and year alone (the web keeps the time there too; with it the date would not fit its column at the minimum); folders first; sorting, multiple selection, context menus acting on the selection, drag and drop (Finder → upload, rows → a folder or the sidebar, rows → Finder exports the original), spring-loaded folders, inline rename, the parse states and progress, retry, re-convert, convert, Download Original.
  - The columns' minimums fit the list beside the Agent in the default window, 564 pt, and still show an English kind and any date in either language whole. The Trash's columns follow the same rule: their minimums fit that list too, its date column's the same as Date Added's, and their ideals fit the list of the minimum window. The minimums are the one width every layout keeps: past them, a table first laid out at its size gives the rest to Name, and one resized since spreads it over every column up to the others' maximums.
  - The status note stands at the list's foot on the list's own background, in light and dark alike; rows scroll under it behind the system's scroll edge effect.
  - The parse sheets are web.md § Parse states' dialogs, laid out as § Design, *Type*. A row's menu says *Retry Failed Pages…* when the parse, or the failed re-convert, it retries has a page missing, and *Retry…* when none is; the sheet's title and note follow the same count. A failed re-convert's retry counts, lists and picks from the re-convert's pages, error and model.
    - A retry that sends pages reads them (`GET …/pages`) and shows each as a tile, four to a row in a well a row and a half tall that scrolls the rest: the page as the original shows it (`…/pages/{n}/image`), its number, why it failed in red and the model that failed it; twelve at most, then a count. Above them, the job's own error when no page carries one. Under them the Model pop-up, on the web's default (the fallback, else a failed page's model or the job's while the catalog lists it, else the parse agent's own; *Default model*, the server's choice, when there is none), and the button reads *Retry Page N* or *Retry N Pages*. A retry that sends no page reads none, shows no model and names none.
    - *Re-convert…* has the Model pop-up with the parse agent's own selected (*Default model* when it has none).
    - The send waits for what the sheet reads, and Cancel waits for the send. A failure shows inside the sheet that asked and leaves the footer; an older error of the library stays in the footer and never shows in a sheet.
    - Not yet: the note for a retry that sends no page while the format check is on (web.md, *the document is checked again*), and a failed format check's reason in the reader's words; the sheet shows the job's error as the API wrote it, as iOS does.
  - An empty folder and the empty Trash show a quiet symbol and say they are empty, and stop there: a state, not a tutorial (web.md § Files — the library, *No instructions anywhere on this screen*). A search that finds nothing adds a line with the query.
  - Not yet: dropping columns in a narrow list (web.md § Files, *A narrow list drops columns*). A table narrower than its columns' minimums scrolls sideways; spring-loaded folders and a name's tooltip are built.
  - Each main window keeps the library steps made in it on its own undo manager: ⌘Z in a window takes back that window's last step, even under another window's ([ios.md](./ios.md) § Screens, *Files*, *Undo*).
- **Recently Deleted** — the Trash: Name, Original Location (the folder's icon and path), Size and Date Trashed; Put Back (⌘⌫) and Delete Immediately (⌥⌘⌫) in the rows' menu, Empty Trash in the toolbar and in the list's own menu (a right-click on no row), the retention line beside the count.
- **Document** — web.md § Result viewer and [ios-editor.md](./ios-editor.md): the document at the web's measure, math, figures, outline, folds, find, block editing with the handle, slash menu and selection toolbar, saving with the revision; the notes beside or in their pane, with excerpts and backlinks. The editor's text is an `NSTextView` on TextKit 2.
  - As built: the selection's actions are its context menu, not a toolbar; typing is undone by the editor's own undo and a block action by the window's; the way back has no key, ⌘[ being Go Back; page markers draw nothing; a section link is the accent link of § Design, not the web's chip with its locate glyph (web.md § Notes); a line whose inline formula reaches deeper than the text is that much taller, as TextKit 2 lays out an attachment.
  - An open block is written back before anything else touches the file: a block action, Undo and Redo, the status note's Undo, and leaving the pane write it back and close it. A redraw (the theme, the type, the notes' width) keeps what is typed and the caret, and holds the reading place for 1.5 s as a jump's landing does.
  - A block action acts on the blocks it was chosen on: a menu's when it opened, a drag's when it began (taken as it lands, before the open block is written back), a picture's place before its panel. When the server's copy replaced that file meanwhile (a 409 while the open block was written back, or a reload as a save settled), the action is dropped and the note says the document changed; a picture's panel then does not open. A copy of the other file replaced meanwhile leaves the action be.
  - A notes save the server refused opens a sheet with both copies side by side, *The saved copy* and *Your copy*, and the two choices together at its foot. Return takes the saved copy, so nothing is overwritten on a reflex; saving one's own copy over it is a click. Not yet: the lines that differ marked.
  - The gutter's controls (the handle, a heading's chevron, the backlink marker) are placed again whenever the text is laid out anew, so a marker never stays where its block was before a picture came or the measure changed.
  - A picture that failed is asked for again once the file is read or saved anew with no block open, not at the saves made at each pause in the typing.
  - A failed parse whose original was not kept (`original: false`) has no pane to show: its empty state reads *The conversion failed* and that the original was not kept, and promises no retry, which the server refuses for it (jobs.md § Retrying failed pages).
- **Original** — [ios-originals.md](./ios-originals.md) and media-viewer.md: PDFKit's `PDFView` with thumbnails, find and the jump from a block; the image view; `AVPlayerView`; text; Quick Look for the rest.
  - The thumbnails' column is 120 pt on the pages' grey. Its scroller overlays the thumbnails whatever *Show scroll bars* says, so a legacy scroller's lane never narrows the column or moves the thumbnails off its centre.
  - A failed parse's line over its original (ios-originals.md § Loading and failure) is its status and then what still works: *The conversion failed* in red with its glyph, as the Files list's chip has it, then *The original can still be read and exported.* in the secondary colour.
  - A PDF or an image whose download failed is titled *The original can't be loaded*, its cause under it, and Retry unless the reader is signed out; *The original is not available* is kept for a file gone and a parse whose original was not kept. Text, audio, video and a file with no preview keep their own titles.
- **Agent** — web.md § The agent panel and [ios-agent.md](./ios-agent.md).
- **Settings** — web.md § The settings dialog and [ios-settings.md](./ios-settings.md), without purchase.
- **Sign in** — the window's content alone, without the sidebar: the mark, the name, a sentence, and Sign in with Apple and Sign in with Google centred in a column 320 pt wide.
  - Apple's button is the system's, black, or white in the dark. Google's is its branding guidelines' neutral theme in both: the G on a light grey fill (`#F2F2F2`), no border, the label in `#1F1F1F`. It is as tall and as round as Apple's, and its label is at the size and weight of Apple's. The guidelines keep the G's size fixed to the button's; here it is drawn smaller, near Apple's logo, so the two buttons read as one pair.

## Tests

- Swift Testing on stub `URLProtocol`s, as on iOS; no test reaches a network or a paid model.
- `EmaCore`'s tests run in both test targets.
- Each screen is laid out on fixture answers, light and dark, and written as a PNG under `TEST_RUNNER_EMA_SNAPSHOT_DIR` when it is set (`EmaPaperMacTests/ScreenTests.swift`). The Files and Trash selections beside the Agent are laid out only then: `AgentScreenTests.returnSendsOnlyAfterTheNotice`, run alongside, takes the composer of any window on screen for its own.
  - The Settings window is not drawn whole. A test window is not a Settings scene, and its tab view draws the seven tabs as a toolbar item cut short to `>>`, which the app never shows. Each pane is drawn on its own, and the window is mounted without a PNG for what it does: the tab it opens on, and no read while signed out.
  - The PNG is the window's view hierarchy drawn offscreen. What the window server composes is missing from it: the sidebar's and the toolbar's glass, a selected row's highlight, and likewise a PDF view, a player or a web view. The sidebar is therefore also drawn on its own, and those views are checked by their models' state.
  - With `TEST_RUNNER_EMA_SNAPSHOT_HOLD=<seconds>` each window stays in front that long after its PNG, and `<name>.window` beside the PNG holds its window number, for `screencapture -l` of the composed window; the window then stays until that file is taken away, the capture's sign that it is done, at most 30 s. The window is made key, which takes the keyboard from the app in front, only with `TEST_RUNNER_EMA_SNAPSHOT_ACTIVATE=1`.
- A closed window's Agent store and models are checked to go with its toolbar items in the toolbar (`AgentFixTests.aClosedWindowsStoreGoes`). The test's window is made by hand, and such a window keeps its toolbar, and the toolbar its SwiftUI content, past its closing, so the test drops the toolbar itself. Whether a scene's window lets its toolbar go is not covered.
- The test host is built unsigned. It has no application identifier, so the data protection keychain refuses it and the Keychain's test is skipped; a signed run takes it.
