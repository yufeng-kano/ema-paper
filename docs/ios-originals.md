# The app's originals

The Original view of the native app ([ios.md](./ios.md) § The document view) on an iPhone and an iPad, and the rules the Mac app's Original follows ([mac.md](./mac.md) § Screens, *Original*): the PDF, image, player, text and no-preview views, the More menu of an original, export, and the jump from a block of the document to its place in the file.

It is the web's result viewer and file viewer ([media-viewer.md](./media-viewer.md), [pdf-viewer.md](./pdf-viewer.md)) built from the system's own parts: PDFKit, a `UIScrollView`, `AVPlayerViewController`, Quick Look and the share sheet. Where the two differ, this doc says so and why.

## Which view shows what

The view is picked from the document's row (`OriginalSource.of` in `Originals/OriginalKind.swift`), never from what is on screen:

| The row | Read from | View |
|---------|-----------|------|
| A parse (`kind` `pdf` or `image`) with `original` not `false` | `…/original` | the PDF view, or the image view |
| A file (`kind` `file`) whose type is a PDF | `…/file` | the PDF view |
| A file whose type is an image, SVG included | `…/file` | the image view |
| A file whose type is a video or an audio file | `…/file`, in ranges | the player |
| A file whose type is text | `…/file`, its first 256 KiB | the text view |
| Any other file | nothing until asked | the no-preview sheet |
| A markdown document, or a parse with `original: false` | — | no Original view |

- The type is the row's `media_type` first, else the name's extension (`OriginalKind`).
- A parse's view follows its `kind`, whatever its media type says.
- The app's routes are the data plane's (`/v1/library/documents/{id}/…`, [api.md](./api.md) § The library on the data plane). Converting is the control plane's (§ Converting), which takes the app's token ([api.md](./api.md) § The app's bearer).

## Loading and failure

Every original but a kept video, a kept audio file, a text file and a file with no preview is downloaded to a file in the temporary directory (`OriginalLoader`, [ios.md](./ios.md) § Caches) and shown from there. The last three are downloaded when the reader asks for the file (*Download*, *Export…*).

- **One loader per document**, kept by the document's `OriginalController` (§ The controller), so a switch to *Document* and back neither downloads the file again nor asks a PDF's password again.
- While it downloads: a bar once the length is known, a spinner before, and *Cancel*.
- **A download that fails is classed by its cause** (`OriginalFailure`), as the web classes its one-byte read ([media-viewer.md](./media-viewer.md) § The image view, *Failure*):
  - **Network** — the request never got an answer, or the server answered 5xx: *Could not reach the server.* with *Try Again*;
  - **Signed out** — a 401 after the refresh, or no tokens: *You have been signed out. Sign in again.*; the app's sign-out watcher shows the sign-in screen;
  - **Gone** — a 404: *This file is no longer here.*;
  - **Stopped** — the reader pressed *Cancel*: *The download stopped.* with *Try Again*;
  - anything else: the server's message ([ios.md](./ios.md) § The API client) with *Try Again*.
- Each is the **state sheet**: a glyph, a title and the cause, with the actions under it (`StateSheet`), the layout every view below uses for its own failures.
- **A failed parse** opens on its original, as on the web ([web.md](./web.md) § Files, *A failed parse opens on its original*). A note over the view says *The conversion did not finish. The original can still be read and exported.* Retrying is not in the app.

## The PDF view

PDFKit's `PDFView`, in one column that scrolls continuously (`singlePageContinuous`, vertical), pages on the system's grouped background with a gap between them. Behaviour follows [pdf-viewer.md](./pdf-viewer.md) § Stage 1 and § Stage 2 where PDFKit allows it.

### Zoom

- **100% is one point of the page per point of the screen.** The web's 96/72 is a CSS rule; the app's point is already the platform's unit.
- **Opening.** On an iPhone, at fit width. On an iPad and the Mac, at 100% when the page fits the width, else at fit width.
- **Fit width** is PDFKit's `autoScales`: it keeps following the window.
- **The range** is 25% to 500% on an iPad and the Mac; on an iPhone from fit width to five times it.
- **The ladder** is the web's: 25, 50, 75, 100, 125, 150, 200, 300, 400 and 500%, compared as whole percentages (`Zoom` in `Originals/Zoom.swift`). A fit between rungs steps to the rung above or below it.
- **The controls**, on an iPad and the Mac, in the bar: *Zoom Out*, the level, *Zoom In*. The level opens *Fit Width* and the presets 50 to 400%, the current one ticked; a fit ticks only *Fit Width*. On an iPhone the bar holds none: pinch zooms, and More holds *Fit Width*.
- **The keys**: ⌘+ (and ⌘=) zooms in, ⌘− zooms out, ⌘0 goes to 100%. *Fit Width* has no key.
- Pinch and a trackpad's pinch are PDFKit's own.
- **A switch to *Document* and back** returns to the same page and zoom: the controller keeps them.

### The page indicator

- A pill at the pane's foot reads *3 / 14*, the current page being PDFKit's `currentPage`.
- It shows on a scroll and fades 2 s after the last one; it stays while its field is open.
- **Pressing it opens the page field**, holding the current number selected. Return, *Done* and leaving the field commit: a number goes to that page, clamped to 1…N; a blank or non-number entry, or the current page, changes nothing (`PageEntry`). Escape cancels.
- Its accessibility label is *Page 3 of 14*.

### Text and links

- Text is PDFKit's: select, copy and *Look Up* from its own menu. The app adds no context menu over a page, so PDFKit's selection menu stays whole.
- **An external link** opens only for `http` and `https`: in the in-app browser on an iPhone and an iPad, in the default browser on the Mac. Any other scheme does nothing.
- **An internal link** is PDFKit's: it goes to its page.

### Password

- A locked PDF asks in the pane: a lock glyph, *This PDF needs a password*, the body *The password is used only on this device, to open the file. It isn’t sent to the server or saved.*, a secure field and *Open*.
- The password goes to `PDFDocument.unlock(withPassword:)` alone. A wrong one says *That password isn’t right. Try again.* under the field and keeps focus there.
- The unlocked document is kept by the controller while the document is open, so a switch of view does not ask again. Opening the document again asks again.

### Errors

- A file PDFKit cannot open is the state sheet: *This PDF can’t be shown* over *The file’s contents can’t be read. It may have been damaged when it was uploaded. You can export the original and open it in another app.*, with *Export…* and *Quick Look*.
- A page PDFKit cannot draw is drawn blank by PDFKit; the app cannot tell it apart.

### Find

The web's find over the whole file ([pdf-viewer.md](./pdf-viewer.md) § Stage 2, *Find*), with PDFKit's page text.

- **Opening.** *Find* in the bar on an iPad and the Mac, ⌘F, and More's *Find* on an iPhone. The bar lies over the pane's top right on a wide pane, across its top on an iPhone: the field, the counter, *Previous*, *Next* and *Done*.
- **Keys.** Return goes to the next hit, ⇧Return to the previous one, ⌘G and ⇧⌘G too; Escape closes the bar.
- **It searches the whole file.** The first time the bar opens for a document, every page's text (`PDFPage.string`) is read in page order, a page at a time, yielding between pages; it is kept for as long as the document is open. Nothing is read for a reader who never opens the bar.
- **Matching is the web's** (`FoldedText`): each character is folded with compatibility mapping (NFKC) and lower case, a run of whitespace is one space, and a character is compared with its combining marks as one. `fi` finds *ﬁ*, half-width letters find full-width ones. A hit lies within one page; hits never overlap and are counted in page order.
- **The current hit** (`FindState`): a new query takes the first hit at or after the current page, and wraps to the file's first when there is none. A query typed further stays on the hit it is on while that still matches, else takes the next one after it.
- **The counter** reads *Searching…* while pages are read and no hit is current, *3 / 12* once one is, *No results* when the file has text and none matches, and *No searchable text* when no page has any (a scan), with *Previous* and *Next* disabled.
- **Stepping scrolls and keeps the zoom.** A hit already in the pane, 48 pt clear of its edges, moves nothing; otherwise the pane scrolls so the hit is a third of the way down, and sideways to it.
- **Painting.** Every hit is a wash of the accent; the current one a stronger wash (`PDFView.highlightedSelections`, each `PDFSelection` with its own colour). PDFKit draws them over the page's glyphs.
- Closing the bar clears the hits. The text read stays with the document.

### Thumbnails

- On an iPad and the Mac a sidebar of page thumbnails (`PDFThumbnailView`) stands at the pane's leading edge, 120 pt wide.
- It is shown at first on the Mac and hidden at first on an iPad; *Show Thumbnails* in the bar toggles it. An iPhone has none.
- Choosing a thumbnail goes to its page.

### Keyboard

- Space scrolls down by the pane's height less 40 pt, ⇧Space up; Page Down and Page Up do the same; Home and End go to the first and the last page. The PDF view takes them while it is the first responder.
- The zoom keys and ⌘F are the bar's buttons' shortcuts, so they work wherever focus is in the window.

## The jump from the document

The Editor's *Show in original* ([ios-editor.md](./ios-editor.md)) calls the document's `OriginalController`:

```swift
controller.reveal(page: 4, box: [120, 80, 560, 920])                 // a figure
controller.reveal(page: 4, box: [])                                   // any other block: its page's top
controller.reveal(page: 4, box: box, back: .init(label: "Results") { … })   // with the way back
```

- **`page`** is 1-based, the page the block's marker or the figure's placeholder names. A page below 1 goes to page 1, one past the last page to the last.
- **`box`** is the figure's `[ymin, xmin, ymax, xmax]`, `yxyx_norm1000`: 0–1000 of the page frame, the CropBox clipped to the MediaBox and turned by the page's rotation ([parsing.md](./parsing.md) § The page frame). Values are clamped to 0…1000 and ordered. Any other count of numbers is no box.
- **The conversion to PDFKit's page space** (`PageFrame.pageRect`) takes the page's CropBox and MediaBox (`PDFPage.bounds(for:)`) and its `rotation`:
  - the frame is the CropBox clipped to the MediaBox; a CropBox that misses the MediaBox leaves the MediaBox;
  - a rotation that is no multiple of 90 is none, as in Poppler and pdf.js;
  - the box's corners are turned back by the rotation (clockwise, as `/Rotate` is) into the unrotated frame, whose y runs up from its foot, and offset by the frame's origin.
- **Where it lands.** With a box, the box is centred in the pane at the zoom the reader left; without one, the page's top sits one gap (16 pt; 10 pt on an iPhone) under the pane's top.
- **The outline.** A box is outlined with a 2 pt accent border and a wash of the accent that goes after 0.7 s (none under *Reduce Motion*). It is a square annotation added to the page in memory alone: the file exported is the bytes downloaded, never PDFKit's copy.
- **An image document** jumps the same way: the box in percentages of the picture, outlined on it, centred.
- **The way back.** With `back`, a pill at the pane's foot reads its label; pressing it, or ⌘[, runs its action (the Editor shows the document where the reader was). The page indicator stands above it.
- **The pill and the outline go together**: on the way back, on a new jump, when the Original view closes, and once the reader has scrolled the page more than a pane's height out of view.
- **A jump made before the view shows** waits in the controller: the view lands it once the file is open, unlocked and laid out. A jump to a file that cannot be opened is dropped.
- A parse older than `pipeline_version` 11 measured its boxes on the MediaBox, so on a page whose two boxes differ the outline is off by that difference, as on the web. The app does not read the version.

## The controller

`OriginalController` (`Originals/OriginalController.swift`) is `@MainActor @Observable`, one per open document:

- `OriginalController.of(_ model: DocumentModel)` gives the document's own, made on first use and dropped with the model. `OriginalView(model:)` uses it, so the host passes nothing; a host that wants another passes `OriginalView(model:controller:)`.
- `reveal(page:box:)` and `reveal(page:box:back:)` — the jump; `dismissReveal()` drops the outline and the pill.
- `zoomIn()`, `zoomOut()`, `zoomToActualSize()`, `zoomToFit()`, `showFind()` and `go(toPage:)` — what the bar's buttons, the keys and the page field do, for a menu bar to call too.
- It keeps the loader, the opened PDF (password included), the find text, and the page and zoom last shown.
- `OriginalCommands`, published as the focused scene value `originalCommands` while an Original view shows, carries the same actions, so an iPad keyboard's shortcuts ([ios.md](./ios.md) § Keyboard and commands) and the Mac app's *View* and *Edit* menus ([mac.md](./mac.md) § Windows and menus) can offer Zoom and Find.

## The image view

The web's image view ([media-viewer.md](./media-viewer.md) § The image view) in a `UIScrollView` (`ImageZoomView`).

- **100% is one image pixel per point.** The photo is turned upright by its orientation.
- **Opening at fit to window**: the whole image inside the pane less a 16 pt gutter (none on an iPhone), never above 100%. While fit is chosen, a resize fits again.
- **The range** on an iPad and the Mac is the smaller of fit and 25% to 500%; on an iPhone from fit to the larger of five times fit and 100%.
- **The ladder** on an iPad and the Mac is the PDF's; on an iPhone 1×, 2×, 3× and 5× fit, then the ceiling.
- A box smaller than the pane less its gutters is centred; a larger one scrolls, with the gutter beyond each edge.
- **Double tap** (or double click): from fit to 100% about the point, from any other zoom back to fit; where fit is 100%, from fit to 200%. On an iPhone, from fit to 2× fit.
- **The controls and keys** are the PDF's, *Fit to Window* in place of *Fit Width*. More holds *Fit to Window*, *Zoom to 2×*, *3×* and *5×* on an iPhone.
- **A transparent image** has the light checkerboard behind it, inside the image box alone, 16 pt squares of white and #e5e5ea in both appearances; the squares do not grow with the zoom.
- **An animated GIF animates**: its frames are decoded once, up to 300 frames and 100 million pixels in all; past that its first frame shows.
- **A file the system cannot draw** — an SVG, which `UIImage` does not read, or a damaged file — is the state sheet *This image can’t be shown* over *This format can’t be shown here, or the file is damaged. Quick Look may open it, or you can export it.*, with *Quick Look* and *Export…*.
- **Dragging it out**: on the Mac and an iPad the image drags out as its file, to Finder or another app (`UIDragInteraction`). While the image is larger than the pane, a drag pans instead, and the drag out waits for it to fit again.
- **Its context menu**: *Copy*, *Share…*, *Export…*, *Fit to Window* and *Actual Size*.

## The player

`AVPlayerViewController`, with its own controls, full screen, AirPlay and Picture in Picture. It is never played by itself. Sound plays with the ring switch off.

**A kept video or audio file is not downloaded first.** The player reads it in ranges of `…/file` (`MediaStream`), so it starts before the file has arrived and a seek reads only what it needs:

- The asset has an address on a scheme of the app's own, and an `AVAssetResourceLoaderDelegate` answers every read of it. The address names nothing and carries no token.
- Each read is one `GET …/file` with `Range` and the bearer token in a header, through the same client as every other call: one refresh on a **401**. A read the player cancels cancels its request.
- The file's type and length come from the **206** answer: `Content-Type` and the total of `Content-Range`.
- An answer that is not a **206** cannot be streamed from. The app then downloads the whole file as it does any other original and plays that file.

The rest:

- **A file with no video track** has the audio layout: the system's music glyph over the controls, on the pane's background, not black.
- **A file the system cannot play** is the state sheet: *This video can’t be played* or *This audio file can’t be played*, over *The format isn’t supported here, or the file is damaged. You can export it and open it in another app.*, with *Quick Look* and *Export…*.
- **Its facts**, once the asset has said them: the duration (*12:48*, *1:02:03* from an hour, cut to the second, none when unknown) and a video's dimensions, upright.

## The text view

- The file's first 256 KiB (262,144 bytes), read with one `Range` request, in a read-only, selectable, monospaced text view.
- A file cut there ends with *The first 262 kB of the file.*; the size written 1000-based, as every size in the app. A multibyte character cut at the limit is dropped, not shown as a replacement mark (`TextPreview.decode`).
- A file the server answers 416 (an empty file) is an empty pane. A read that fails is the state sheet with the server's message and *Try Again*.

## A file with no preview

- The state sheet: the file's glyph, *There is no preview for this kind of file*, *The Agent can still read it in any conversation.* and *Download ({size})*, which downloads it.
- Once it is on the device: *Quick Look*, *Share…* and *Export…*.

## The More menu

The `ellipsis.circle` button at the bar's end, on every original. Built when it opens, as the web's ([media-viewer.md](./media-viewer.md) § The More menu); a fact the view learns later is in it the next time.

1. **The facts.** *File Details* for a file, *Details* for a parse: *Kind* (the system's name for the type), *Dimensions* on an image and a video once known (*4032 × 3024*), *Duration* on a video and an audio file once known, *Pages* on a PDF once open, *Size*, *Date Added* and *Location* (the folder's path, *Files* at the top).
2. **Convert to Markdown…**, on a PDF or an image kept as a file (§ Converting).
3. **The view's own**: *Find* (a PDF on an iPhone), *Fit Width* (a PDF on an iPhone), the image's zoom group (an iPhone), *Show Thumbnails* (a PDF on an iPad and the Mac).
4. **The file**: *Export…* (§ Export), and once the file is on the device *Share…*, *Quick Look* and, on the Mac, *Open in Default App*. A file not on the device yet (a streamed video, a file with no preview) has *Download* in their place.

- The file operations (*Rename*, *Duplicate*, *Show in Files*, *Move to Trash*) are the Files list's ([ios.md](./ios.md) § Screens, *Files*), not this menu's.
- **No item links to the web app** ([mac.md](./mac.md) § Platform and App Store): no *Open in new tab*, no retry, no upgrade.
- *Open in…* on an iPhone and an iPad is the share sheet's own list of apps.

## Export

- *Export…* saves the original's bytes where the reader picks, with the system's exporter (`fileExporter`), under the document's name and its type.
- A file not on the device yet is downloaded first, with the loader's progress; the exporter opens when it has arrived.
- The bytes are the server's file, never a copy PDFKit re-wrote.

## Converting

- *Convert to Markdown…* is in More on a PDF or an image kept as a file (`kind` `file`).
- It is disabled, with *This file type can’t be converted* under it, when the type is not in `accepted_media_types` of `GET /api/me` (a GIF, say), and while `GET /api/me` has not answered.
- **The AI notice first**: before the first conversion on this device and account, the sheet of [ios.md](./ios.md) § Screens, *The AI notice*. *Agree* goes on to the dialog; *Not Now* converts nothing.
- **The dialog**: the file's name, kind and size; *It becomes a document you can read, mark and talk to, and stays where it is under its name. The parse agent’s model converts it, and each page costs your plan’s credits.*; *Cancel* and *Convert*.
- *Convert* sends `POST /api/library/documents/{id}/convert` with `{"view": "markdown"}` ([api.md](./api.md)), so the document opens on *Document* once the parse succeeds. The document is read again, and so is the library: the row is a running parse, and the document shows *Still converting* until it opens ([ios.md](./ios.md) § Screens, *Document*).
- A refusal shows its message and changes nothing: *You are out of credits.* for a 402, with no word of buying; the server's message for 409 `not_convertible`, 413 and 429.

## Mac

The Mac app ([mac.md](./mac.md) § Screens, *Original*), with PDFKit's `PDFView`, `AVPlayerView` and Quick Look of AppKit:

- Everything above; the bar is the window's toolbar.
- The counter reads *No matches* when nothing matches, the document's wording (mac.md § Windows and menus, *A document*).
- The thumbnails sidebar shows at first.
- Space, ⇧Space, ⌘+, ⌘−, ⌘0, ⌘F, ⌘G, ⇧⌘G and ⌘[ (§ The jump from the document) as above; Escape closes the find bar.
- *Open in Default App* in More opens the downloaded file in the app the Mac opens its type with (`openURL`).
- A web link opens in the default browser.
- Right click is the context menu where the view has one: the image's, and PDFKit's own on selected text.

## The code

```text
apps/ios/EmaPaper/
  Document/OriginalView.swift        # the entry DocumentView calls: OriginalView(model:[controller:])
  Originals/
    OriginalKind.swift               # the type of a file, the view picked from a row (OriginalSource)
    OriginalLoader.swift             # the download to a file, its progress and its failure (OriginalFailure)
    OriginalController.swift         # one per document: the jump, zoom and find requests, what a switch of view keeps
    OriginalPane.swift               # the view picked, the bar, the More menu, export, Quick Look, converting
    OriginalFacts.swift              # the More menu's facts and their formats
    StateSheet.swift                 # the state sheet every view's failure uses
    PageFrame.swift                  # yxyx_norm1000 of the page frame → PDFKit's page space
    Zoom.swift                       # the ladder, the ranges, the fit and the double tap
    PDFFind.swift                    # FoldedText, FindState and the find over a PDFDocument
    PDFOriginalView.swift            # the PDF pane: password, errors, the find bar, the page indicator, the way back
    PDFKitView.swift                 # PDFView and its thumbnails in a representable, the keys, the jump's landing
    OriginalOverlays.swift           # the find bar, the page indicator and its field, the way back
    ImageOriginalView.swift          # the image pane and ImageZoomView
    MediaOriginalView.swift          # the player and its audio layout
    MediaStream.swift                # the range reads behind the player
    TextOriginalView.swift           # the text pane and TextPreview
  API/OriginalsAPI.swift             # convert, the text's first bytes
```

## Tests

Swift Testing, in `apps/shared/EmaCoreTests/OriginalsTests.swift` (run by both apps), on stub `URLProtocol`s ([ios.md](./ios.md) § Tests):

- `PageFrame`: a box on an unrotated page, on a page turned by 90, 180 and 270 degrees, on a CropBox offset inside its MediaBox, on a CropBox that overhangs and one that misses its MediaBox, a rotation that is no multiple of 90, and a box given out of order or past 1000;
- `FoldedText` and `FindState`: ligatures and width folded, whitespace runs, hits mapped back to the page's text, the first hit at or after the current page, the wrap, a query typed further keeping its hit or taking the next, hits arriving page by page, a file with no text;
- `OriginalSource`: the view and the route for each kind of row, a parse whose original was not kept, a markdown document;
- `Zoom`: the ladder from a fit between rungs, the ranges, the phone's multiples, the fit never above 100%, the double tap;
- `PageEntry`, `TextPreview.decode`, `OriginalFacts`' duration and dimensions, `OriginalFailure` by status;
- the convert request and the text's ranged read on stubs.

## What this does not do

- No annotation, form filling or editing of a PDF: the view displays.
- No retry of a failed parse, no re-convert and no file operations from the viewer.
- No SVG drawn in the app: Quick Look shows it.
- No remembered playback position.
- A hit that runs over a line's hyphen or a page break is not found, as on the web.
