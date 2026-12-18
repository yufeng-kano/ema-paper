# The app's reader and editor

The native document view of the iOS app and the Mac app ([ios.md](./ios.md), [mac.md](./mac.md) § Screens, *Document*): a document's text and its notes, read and edited in place, in SwiftUI and TextKit 2. It is the web's result viewer ([web.md](./web.md) § Result viewer) brought to the app, and reads and writes the same files by the same rules. Where this doc says nothing, the web's rule holds; where the app differs, this doc says how and why.

Code: `apps/ios/EmaPaper/Editor/`, routes in `apps/ios/EmaPaper/API/EditorAPI.swift`.

## One parser, the web's

The document is read with the web's own rules, ported line for line into Swift (`Editor/Markdown/`), so the app and the browser never disagree about what a line is.

| Swift | Web | What |
|---|---|---|
| `Blocks.swift` | `app/lib/markdown.ts` | `parseResultMarkdown`, `serializeDocument`, `replaceBlockSources`, `appendBlockSource`, `moveBlocks`, `insertBlocks`, `placeNear`/`findPlace`, `locateSources`, the outline, slugs, `sectionExtent`, `sectionSource`, block anchors |
| `Inline.swift` | `app/lib/markdown.ts` | `parseInline` with the math rules, `mathSpanAt`, `inlinePlain`, `blockPlain`, `firstWords`, `passageKey` |
| `Canonical.swift` | `app/lib/richdoc.ts` | the canonical serializer of an edited block, `escapeText`, `escapeLineStart`, `captionLine`, `quoteLines`/`unquoted`, `convertBlock` |
| `BlockRules.swift` | `app/lib/blocks.ts`, `app/lib/slash.ts` | `blockName`, `askKind`, `translatable`, the kinds *Turn into* names, the folds a collapsed heading makes, the slash menu's conversions and keywords |
| `Excerpts.swift` | `app/lib/excerpts.ts` | `excerptPassage`, `excerptMarkdown`, `appendExcerpt`, `matchExcerpts`, `locatePassage`, `sectionOf` |
| `UndoHistory.swift` | `app/lib/blocks.ts` | `diffSpans` and the block actions' undo stack |

- Every block keeps `src`, the exact lines it was read from. A parse and a serialize give the same bytes for every shape, laid out as a parse writes it ([web.md](./web.md) § Editing, *Writing back and saving*). The web's own fixtures are the app's round-trip tests.
- Offsets are counted in UTF-16 code units, as JavaScript counts them, so a span the undo stack keeps is the same span on both clients.
- The web's regular expressions are kept as written and run through ICU, with these constructs rewritten to JavaScript's meaning: `\s` and `trim()` count U+FEFF but not U+0085 or U+200B, `\d` is ASCII `0-9`, `.` stops only at `\n`, `\r`, U+2028 and U+2029, and `^` and `$` see the same four as line ends, with `$` never matching before a final line break. The `i` flag is still ICU's, which folds case across Unicode: `ſ` (U+017F) matches `s` and the Kelvin sign matches `k`, where the web's `/i` does not.
- Math follows the web's rules: `$…$` closes on the first `$` at brace depth zero, never before a digit and never on a space; `\( … \)` is inline math; `\[ … \]` inside a line is math only around TeX, so `\[87\]` stays the reference `[87]`; `$$` and `\[` open display math by `mathFence`'s rule; an escaped `\$` or `\\(` opens nothing.

## Reading

- The document is a `LazyVStack` of blocks in a `ScrollView`, so a book of thousands of blocks lays out only what shows.
- Prose (a paragraph, a heading, a list, a caption, a table cell) is a TextKit 2 `UITextView`, not editable, selectable, sized to its text. Its attributed string is built from `parseInline`: `**strong**`, `*em*`, `` `code` ``, `<sup>`, `<sub>` and `<br>` as styles, each formula as a picture.
- **Math is typeset by SwiftMath** (MIT, pinned in `project.yml`; § Stack in [ios.md](./ios.md)). An inline formula is an attachment on the text's baseline; a display formula is centred in a box that scrolls sideways only.
  - A trailing `\tag{…}` is drawn beside the formula, at the right, since SwiftMath typesets none.
  - A formula SwiftMath refuses is tried again with the web's repairs (`app/lib/math.ts`): braces round a bare command used as a script (`V^\boldsymbol{\pi}`), and null delimiters for an unmatched `\left` or `\right`. Only a formula that failed is repaired.
  - One that still fails shows its source: inline as the TeX in the text face, a display block verbatim in mono, since wrong glyphs are worse than visible TeX.
  - The pictures are cached by TeX, size and colour.
- Two heading sizes in the document (`#`–`##` and `###`–`######`); three in the notes, as the web's side columns draw them.
- **Figures and inserted images** are read from `…/figures/{page}/{bbox}` and `…/images/{name}` of the data plane (`/v1/library/documents/{id}/…`) with the reader's token, through `APIClient`, and kept in the account's cache folder under the document's media folder (ios.md § Caches), which a changed text drops. A figure keeps its own page. A crop that is not there draws the dashed frame in its place. The caption is the line under the placeholder and nothing else. Only `sightread://` placeholders and `figures/img-<16 hex>.png|jpg` are fetched; nothing else in the text is ever a URL.
- A table scrolls sideways in its own box; a code block keeps its lines and scrolls sideways; a contents run keeps a row per line with the leader drawn; a rule is a short hairline; a comment draws nothing.
- **Body margins** follow `@AppStorage("reader.margins")`, written by Settings: `none`, `narrow`, `standard`, `wide`, `widest` give the column 100, 85, 70, 55 and 40 % of the pane ([web.md](./web.md) § Body margins); any other value is `standard`. On iPhone and iPad a pane 900 pt wide or less gives the text its whole width; the Mac keeps the step there, down to a least column (mac.md § Screens, *Document*). The side padding is 20 pt on an iPhone and 32 pt elsewhere, the room a handle needs.

## The outline, folds and the way back

- **The outline** is a toolbar button, *Outline* (`list.bullet.indent`, ⌃⌘O), shown while the document has two headings or more. It opens a list of the headings, indented by level, the current section marked: the last heading at or above the first block that shows. A row jumps there. Each row's context menu holds *Add to the Agent's context* and, when the reader has a user-invocable `translate` skill, *Translate this section*. The ticks the web floats in the gutter are not drawn: the app has the button in every layout.
- **Collapsing a section.** A heading has a chevron before its text, and the block menu *Collapse section* / *Expand section*. A collapsed heading hides the blocks to the next heading of its level or higher, across page markers, and draws a fold note, *4 blocks collapsed*, which expands it. The folds are remembered per document by their slugs in the app's settings (`editor.folds`), the most recent 100 documents, and follow their heading through an edit by its source.
- A find hit, an outline row, a locate and a block that lands in a fold open the section on screen and leave the remembered folds as they were.
- **The way back.** After a jump (an outline row, a locate, a section link), a pill at the bottom, *Back to “1 Introduction”* or *Back to the top*, returns to the block that was at the top, with ⌘[. A later jump replaces it; scrolling back to that block hides it.

## Find and copy

- *Find* (⌘F) opens a bar over the document, which never moves the text. Return and ⇧Return step through the hits, the counter reads `n / total`, Escape closes it. Hits are matched in the text the blocks show, case and width ignored, formulas left out as the web leaves KaTeX out. A hit in a collapsed section opens it when it becomes the current one. Every hit takes a wash, the current one a stronger one.
- **Copy** of a text selection hands back markdown: a formula as `$tex$`, a style as its markers, a list's items with their markers. The block menu's *Copy as Markdown* (⌘⇧C) copies the blocks' source, a figure's placeholder and caption included.
- A selection lies inside one block: each block is its own text view, so a drag cannot select across two. *Copy as Markdown* and the keyboard's block selection cover a run.

## Editing

The copy is editable once `GET /api/library/documents/{id}/content` has answered; until then the view is read-only, from the cache.

- **In place.** A click on a block (on a Mac) or a second tap on a selected block (on a touch screen; the first selects it, as the web's *Two taps to edit*) opens it in an editor drawn as it was read, the caret where the click landed. One block is open at a time. Escape, ⌘↩ or a tap elsewhere closes it and writes it back.
- **The editor** is a TextKit 2 `UITextView` over lines: paragraphs, headings, list items, quote lines and atoms.
  - `# ` to `###### ` make a heading, `- ` or `* ` a bulleted item (drawn `•`), `1. ` a numbered one, `> ` a quote; `$x$` becomes a formula as its closing dollar is typed; ⌘B, ⌘I, ⌘E, ⌘. and ⌘, toggle bold, italic, code, superscript and subscript. Return in a heading starts a paragraph, Return on an empty item ends the list, Backspace at a quote line's start lifts it out.
  - A display formula opens a TeX field over a live preview; ⌘↩ finishes. Code opens a plain monospaced field; a table a grid of its cells' markdown with a row and a column to add; a figure or an image its caption.
  - A block with no editor of its own (a contents run, a quote holding a formula, code or a table) opens as its source, byte for byte.
  - **Only changed blocks are rewritten.** The editor's content is serialized in the web's canonical form; when that equals the canonical form of the block as opened, the block's own bytes are written back. A block emptied is deleted. Enter makes new blocks, written as blocks of their own.
- **Saving.** 1.2 s after the last change, `PUT /api/library/documents/{id}/content` with `{markdown, base_revision}`. A block action is saved at once.
  - Silent while saves succeed: only *Not saved* is drawn, beside the title, with the reason on a pill at the foot of the pane.
  - **409 `revision_conflict`**: the content is read again, an open editor is closed and its draft dropped, the undo steps on the document go, and the status note says *The document changed underneath you*.
  - Any other failure keeps the text as unsaved work: the next edit retries it, and leaving the document retries it once more.
  - One save is out at a time. A save asked for meanwhile (a pause in typing, a block action, leaving) waits for it, then sends the text as it is then, even when that save failed; the text that just failed is not sent again at once.
  - **A reload while a save is out** (the agent's `edit`, a pull to refresh) is noted and run once the save has settled, so the app never keeps a revision the next save would 409 against without having shown the change. A reload replaces only what is saved: unsaved text stays, and its next save meets the 409. A read begun before a save settled answers the copy from before it, and replaces neither the saved text nor its revision: a block action, or the Mac Agent's *Add to Notes*, can save while the read after the agent's edit is out.
  - **No editor opens while a close's save is out**: one opened on the text as it was would write back over the block action, Undo or Redo the close was made for. A click in that time opens nothing.
- **The block menu** is each block's context menu (a long press, a secondary click), and on a pointer a handle in the gutter beside the block under it. Its groups are the web's: *Ask the Agent* and *Translate*; *Quote in notes*, *See the excerpt in notes*, *Copy as Markdown*, *Copy link to block*, *Show in original*; *Turn into…*, *Move up*, *Move down*, *Collapse*/*Expand section*; *Delete*. Labels name the block's kind (*Ask the Agent about this paragraph*, *…this section*, *…this formula*, *…this block*, *…these blocks*). *Translate* only where `translatable` says, and only while the reader's skills hold a user-invocable `translate`. *Show in original* is absent on a markdown document and disabled without an original.
- **Turn into** is `convertBlock`, with the eight kinds and the current one checked; a selection turns each block it can.
- **Moving.** *Move up* / *Move down* (⌘⇧↑ / ⌘⇧↓) step over one visible item, a collapsed section being one; a drag of a block (or of the selection holding it) onto another block's upper or lower half moves it there. A drag carries the blocks' markdown as text, so a drop on another app or on the composer pastes it. Everything is `moveBlocks`: a splice, the rest kept byte for byte.
- **Keyboard block selection** (a hardware keyboard): Escape in an editor selects its block; ↑ ↓ select, ⇧↑ ⇧↓ extend, ⌘⇧↑ ⌘⇧↓ move, Return opens, Delete deletes, ⌘⇧C copies, ⌘Z and ⇧⌘Z undo and redo block actions, Escape clears.
- **The slash menu.** `/` (or `／`) alone in an empty paragraph of an open editor lists the conversions — and the skills, *Run on this block*, in the document — filtered by what follows by the web's keywords in either language; Return applies, Escape closes it.
- **The selection's menu** (the system's edit menu over a selection, read-only or in an editor) adds *Ask the Agent*, *Quote in notes*, *Copy as Markdown* and a *Skills* submenu of the user-invocable skills.
- **Images.** The slash menu's *Image* and the block menu's *Insert image…* open the photo and file pickers; each file is checked against `limits.image_max_bytes` (when `GET /api/me` gives it), uploaded with `POST /api/library/images` (`document_id`, `file`), and lands as `![name](figures/img-….png)` where it was put, its place held by the neighbouring blocks' markdown (`placeNear`, `findPlace`).
- **Undo.** The editor's typing has the text view's own undo. Block actions (move, delete, turn into, quote in notes, image) have the web's stack: at most 50 steps of spans and hashes; a step undoes only while its file is exactly what the action left; typing, a reload or a 409 clears the steps on that file. ⌘Z / ⇧⌘Z with no editor open, and the status note's *Undo*, which stays 8 s on a touch screen.
- **The status note** says *Copied*, *Link copied*, *Moved · Undo*, *Turned into Heading · Undo*, *3 blocks deleted · Undo*, *Already in notes*, *Undone*, *Redone*, *Couldn't copy*, *Uploading image…*.
- **Revisions.** The API lists no revisions; the one route is `POST /api/library/documents/{id}/revisions/{commit}/revert`, taken where a commit is known: the agent's diff cards ([ios-agent.md](./ios-agent.md)). `EditorAPI.revert` makes it, and the document reloads after it, as after any agent edit.

## Asking the agent

The editor asks through one value, `AgentAsk { selection, section, command, send }` (`Agent/AgentAsk.swift`, the Agent part's), handed to `onAsk`. A heading's ask carries its section `{id: slug, title}`; any other block's or selection's carries its markdown; *Translate* adds `command: "translate", send: true`. The document view opens the agent with it.

## Notes

- The notes are the same parser and the same editor, the side columns' three heading levels; a notes block opens with one tap, a touch screen included. An empty file shows a faint line, which starts the first paragraph; a tap below the last block of either file starts a new one there. They are read with the content (`notes`, `notes_revision`) and saved 1.2 s after the last change with `PUT /v1/library/documents/{id}/notes.md`, `If-Match: "<notes_revision>"`, as the app has saved them; **409** offers both copies, as before ([ios.md](./ios.md) § The document view).
- Unchanged blocks keep their bytes: each line knows the block it came from, and a block whose canonical form did not change is written as it was.
- **Excerpts.** *Quote in notes* appends the passage as a quote with its section link under the *Excerpts* section (`## Excerpts`, or `## 摘錄`, in either language), never twice: *Already in notes* scrolls to the one there.
- **Section links** are drawn as chips. A tap on an excerpt's chip **locates**: the document scrolls to the passage, found by its text within the section first, washes its block, and sets the way back; a passage gone leads to its heading.
- **Backlink markers.** A document block holding a quoted passage carries a `quote` button at its trailing edge; it opens the notes at the excerpt. The block menu's *See the excerpt in notes* does the same.
- **A block dragged onto the notes** lands as blocks, a figure whole, at the line it was dropped on.

## Layout

- **iPhone**: the switch between *Document*, *Notes* and *Original* (ios.md § Screens).
- **iPad and Mac**: the same switch, and the notes may stand as a column beside the document (*Show Notes Beside*, ⌥⌘N in the toolbar's menu). The column is resized by its grip: 320 pt until dragged, 240–560 pt, the document keeping 360 pt; dragged under 120 pt it hides; a double click resets it. The width and whether it shows are kept in the app's settings (`editor.notes.width`, `editor.notes.beside`).
- *Locate in original* is the Originals part's: the editor calls `onReveal(page, box)` with the block's page and, for a figure, its `yxyx_norm1000` box ([parsing.md](./parsing.md) § Coordinate contract), an empty box for any other block; a block's page is the page marker it sits under, a figure's the page its placeholder names. Until the Originals part takes it, the document view opens *Original*.

## Routes

| Route | Use |
|---|---|
| `GET /v1/library/documents/{id}/doc.md`, `…/notes.md` | the text and the notes, each with its revision as the `ETag` |
| `PUT /v1/library/documents/{id}/doc.md`, `…/notes.md` | the text or the notes, `If-Match` the revision they were made from → `{revision}` |
| `POST /api/library/images` | multipart `document_id`, `file` → `{path}` |
| `POST /api/library/documents/{id}/revisions/{commit}/revert` | → `{revision, commit}` |
| `GET /api/skills` | the user-invocable skills of the menus; a refusal leaves the menus without skills |
| `GET /v1/library/documents/{id}/figures/…`, `…/images/{name}` | pictures |

The text and the notes go through the data plane, which takes the app's token on every deployment the app has shipped against; a server that has not yet taken the app's token on the control plane still opens and saves documents. The other control-plane routes take the app's token (api.md § The app's bearer, the Backend part's).

A read that fails never leaves a blank pane: with no copy to show, the pane says why and offers *Try again*; with a cached copy, that copy shows read-only under the same line.

## Strings

New copy is in `apps/ios/l10n/editor.json`, en and zh-TW, merged into `Localizable.xcstrings` when the parts are joined.

## Tests

Swift Testing (`apps/shared/EmaCoreTests/Editor*.swift`, run by both apps): the round trip over the web's fixtures, the block shapes, the math delimiter rules, the canonical serializer and `convertBlock`, moves, excerpts, the undo stack, and the save flow on a stub `URLProtocol` (the base revision sent, a 409 reloading, a failure kept as unsaved work, a reload during a save repeated after it).

## Not yet

- A selection across blocks, and the editor holding several blocks at once.
- The outline's floating ticks, the hint bar, the drop line's live announcement.
- Notes units with handles of their own, and a block reference pasted into the notes rewritten as a chip.
- Folds follow a heading by its source alone, not by the web's full `followBlocks` pairing.
- `$$ ` and ```` ``` ```` typed at a line's start: the slash menu's *Formula block* and *Code* do it.
- The text view's own undo does not cover a line's kind changed by a shortcut, Return or Backspace, nor a style toggled over a selection.
- The *Two taps to edit* hint, and the status note's *View* on a phone.
- A table cell edited in place as rich text: the grid edits each cell's markdown.
- Formula pictures are drawn in the colours of the moment: a switch between light and dark draws the formulas already laid out in the old ones until they are drawn again.
- `AgentAsk.command` and `send` reach the agent once the Agent part's view takes an `AgentAsk`; until then the document view hands it the passage (a section as its markdown).
