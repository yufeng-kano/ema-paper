# The PDF viewer

The web app draws a PDF's pages itself: with pdf.js's Canvas 2D renderer from stage 1, and with its own WebGPU renderer from stage 4, the default at stage 7 wherever the browser gives a WebGPU device. This doc is the home of that viewer: what reads the file, what draws it, the stages it is built in, what the stage 1 viewer does, the stage 3 scene check, the WebGPU renderer's design, what it takes from other engines, and the device check that tells what a browser's WebGPU can do.

Where the Original view sits in the result viewer is [web.md](./web.md) § Result viewer, *Original and Markdown*. The server's PDF work is [parsing.md](./parsing.md).

## Rules

- **The pages are drawn by pdf.js's Canvas 2D renderer from stage 1, and by the app's own WebGPU renderer from stage 4**, the default at stage 7. A page the WebGPU renderer draws is made of objects the app keeps and draws itself, so that a later editor can change one object and redraw (§ Room for editing).
- **The viewer displays; it does not edit.** No stage below builds an editing feature.
- **A solved problem is ported, not invented.** Where a mature engine already has the answer, the viewer takes that answer (§ What is taken from where).
- **Permissive licences only** (§ Licences).
- **Every reader sees the page.** A browser or a document the WebGPU renderer cannot serve is drawn by Canvas 2D, a whole document at a time (§ The fallback).

## Who does what

- **pdf.js reads the file.** `pdfjs-dist` 6.5.438, at that exact version with no range, parses the PDF in its worker and gives each page as an operator list: paths, glyph outlines, images, colors and transforms.
  - The app uses its display API only (`getDocument`, `PDFPageProxy.render`, `TextLayer`), never the `PDFViewer`, `PDFPageView` or `PDFLinkService` of its `web/pdf_viewer.mjs`.
  - It also gives the text layer the viewer selects in from stage 1 and finds in from stage 2.
  - It runs without WebAssembly, so the site's policy needs no `'wasm-unsafe-eval'` ([deployment.md](./deployment.md) § Security headers).
    - `useWasm: false` is passed, since pdf.js defaults it to true.
    - `wasmUrl` points at same-origin copies of `jbig2_nowasm_fallback.js` and `openjpeg_nowasm_fallback.js`, which the worker imports in place of the WebAssembly decoders. Without them JBIG2 and JPEG 2000 images fail.
    - No `iccUrl` is passed: pdf.js's ICC colour management (qcms) is WebAssembly.
  - Its operator list changes shape between major versions. One adapter module reads it, and nothing else in the app knows those shapes.
- **The adapter turns a page's operator list into a page scene**: a list of the page's objects, each with a stable id, its bounding box and its clip (§ Room for editing).
- **The renderer draws a page scene with WebGPU**: a base canvas for each page in the render window, and one sharp canvas over the visible part of a page whose base is below the device's resolution (§ The WebGPU renderer).
  - Antialiasing is coverage the renderer computes. It never asks for multisampling (§ Safari).
- **pdf.js's own Canvas 2D renderer draws the pages in stage 1**, as the renderer rather than a fallback (§ Stage 1: the Canvas 2D viewer). From stage 4 it is the fallback (§ The fallback).
- No Rust and no WebAssembly: the renderer is TypeScript and WGSL.

## Stages

The viewer is built in stages, each delivered on its own. The code is at stage 7.

| Stage | What it delivers |
|-------|------------------|
| 0 | These rules and the device check (§ Recorded devices) |
| 1 | The in-app viewer on pdf.js's Canvas 2D renderer, with its own layout, zoom, page indicator, text layer and links, in place of the browser's own viewer in a frame |
| 2 | Find in the original, and a jump from a block of the document to its page, a figure to its box |
| 3 | The adapter and the page scene, compared in Node with pdf.js's Canvas 2D renderer, drawing nothing |
| 4 | The WebGPU renderer's core: fills, strokes, clips and images |
| 5 | Text: glyphs with an outline filled as paths, glyphs without one drawn with `fillText`, text clips and Type 3 glyphs |
| 6 | Shadings, patterns, transparency groups, soft masks, blend modes and transfer functions |
| 7 | The WebGPU renderer's memory budget, WebGPU as the default, the device check removed |

- The Original view of a PDF is the stage 1 viewer (§ Stage 1: the Canvas 2D viewer). The browser's own viewer is what *Open in new tab* shows.
- Stage 1 adds `pdfjs-dist`, and with it `THIRD_PARTY_NOTICES` and a licence check (§ Licences).
- Stage 2 starts from one page frame for the viewer and the figure boxes, and that part is built: a parse sizes and renders a page by its CropBox, turned by its rotation, which is the page view pdf.js draws ([parsing.md](./parsing.md) § The page frame). Find and the jump are § Stage 2: find and the jump to the original.
  - A figure's box is 0–1000 of that frame from parse `pipeline_version` 11 on. An earlier parse's boxes are 0–1000 of the MediaBox, the same thing unless the page's two boxes differ.
- Stages 3 to 7 are built in that order, one PR each, and stage 2 after them. No stage waits on a speed measurement.
- Stage 3 changes nothing a reader's browser loads. Its comparison runs in Node (§ Stage 3: the scene check).
- In stages 4 to 6 the WebGPU renderer drew only under a developer switch. From stage 7 it draws every document the browser gives a WebGPU device for, the whole document (§ The fallback).

## Stage 1: the Canvas 2D viewer

The Original view of a PDF draws the file with pdf.js's display API and its Canvas 2D renderer. Its copy is the catalog's `viewer.pdf` group, in English and Traditional Chinese.

### Layout and scrolling

- **The pages form one vertical column** in a scroll pane under the header.
  - On desktop the column is centred, with 16px between pages and 16px above page 1.
  - On a phone a page at fit width is the pane's full width, with 10px between pages.
- **A page is white paper** with a 1px `--line-strong` border and no shadow.
- A column wider than the pane scrolls sideways. A narrower one stays centred.
- The pane has `overscroll-behavior: contain`, as the Markdown view's pane has, so a pan that reaches an edge never chains into Safari's back or forward swipe.
- **100% is 96/72 CSS pixels per PDF point** (pdf.js's `PixelsPerInch.PDF_TO_CSS_UNITS`): a Letter page is 816 × 1056 at 100%.
- **A page box is whole CSS pixels**: the page's size in points, its user unit included, × the zoom × 96/72, rounded down.
  - The layout model computes every box and every top, and sets each page's width and height inline from it. It is the one truth a scroll offset, a jump or a correction is computed from.
  - pdf.js's `approximateFraction` rounding is not ported: a box rounded to a fraction of its own would drift from the model's.
- **A page whose size is unknown is a placeholder at page 1's size.**
  - It gets its real size from `getPage(n)` (`view`, `rotate`, `userUnit`) once it comes within one pane height of the viewport, or into the render window. pdf.js has no call that reads every page's size.
  - A page that changes size at or below the viewport changes in place.
  - A page above the viewport changes in the same frame as a `scrollTop` correction of the same height, so what the reader sees does not move.
  - On touch that correction waits until scrolling has stopped: no scroll event for 150 ms and no touch down. Until then the page keeps its guessed size, since a scroll offset set during a fling stops it.
  - No `overflow-anchor` is used, in any browser: the correction above is the one thing that moves the scroll offset, and a browser's anchoring would move it a second time.
- **The render window.** Only the pages that intersect the pane, and one page on each side, hold a canvas, a text layer and a link layer.
  - Every page's `<section>` stays mounted at its size.
  - A page holding focus keeps its layers while focus is in it. A page whose layers must go first moves focus to its `<section>`.
- **A switch to Markdown and back** returns to the same page and zoom. The viewer is unmounted while Markdown shows; the result viewer keeps the page and the zoom it last reported and opens the viewer on them again, for as long as the result viewer stays open.

### Zoom

- **The zoom is a mode and a scale**: *fit width*, *fit page* or a custom scale, 1 being 100%.
- **Opening.** On desktop the view opens at 100% when page 1 at 100% fits the pane's width less its gutters, and at fit width otherwise. On a phone it opens at fit width. A switch back from Markdown opens at the zoom it left (above).
- **Fit width** is the pane's width less its side gutters (16px each side on desktop, none on a phone) over the current page's width.
- **Fit page** fits the current page whole, width and height, inside 16px gutters.
- Both are measured from the current page (§ Stage 1: the Canvas 2D viewer, *Page indicator*); the opening zoom is measured from page 1.
- **While fit width is chosen**, a pane resize keeps the current page at the pane's width. Any other zoom action leaves fit mode.
- **The range** is 25% to 500% on desktop. On a phone it runs from fit width, which is the floor, to 5 × fit width.
- **The zoom menu** opens from the zoom level: *Fit width*, *Fit page*, a separator, then 50, 75, 100 (with its key, ⌘0), 125, 150, 200, 300 and 400%. They are `menuitemradio` items with the current one checked. A level between presets checks nothing.
- **The ladder.** −, + and the keys step to the next rung above or below the current level on 25, 50, 75, 100, 125, 150, 200, 300, 400 and 500%, keeping the centre of the pane fixed.
- **The keys**, while the Original view shows: ⌘+ zooms in (⌘=, ⌘⇧= and the keypad's + too, on any layout), ⌘− zooms out, and ⌘0 goes to 100%.
  - Ctrl takes ⌘'s place off Apple platforms. None of them is read with ⌥ or Alt held.
  - The viewer reads them itself, on `document` in the capture phase while its dialog is the topmost `[aria-modal="true"]`, and cancels their default, so the web page never zooms.
  - Their labels come from `app/lib/shortcuts.ts` (`⌘+`, `⌘−`, `⌘0` on Apple platforms), and `zoomKey` there reads them.
  - *Fit width* has no key. ⌘9 is never bound, since Safari's ⌘9 goes to the last tab.
- **A trackpad pinch** zooms about the pointer. The pane handles both `wheel` with `ctrlKey` and WebKit's `gesturestart`, `gesturechange` and `gestureend`, and cancels their default, so the page around the PDF never zooms. A two-finger touch pinch zooms about the fingers' midpoint.
- **During a pinch only a CSS transform changes**, on the page column, anchored at the pointer or the midpoint.
  - The pinch ends on `gestureend` or `touchend`, or when no event has come for 150 ms.
  - Then the zoom commits: the model takes the new scale, the scroll offsets are set so the anchor point stays where it was, the transform goes and the canvases are drawn again.
- Buttons, keys and menu choices commit at once, anchored at the pane's centre.
- **A redraw draws into a fresh canvas** and swaps it in when done, so the old, stretched image stays in view meanwhile.
- Zooming never rebuilds a text or link layer (§ Stage 1: the Canvas 2D viewer, *Text*).
- **Until page 1's size is known**, and while the password prompt or a document error shows, −, the zoom level and + are disabled and the level reads "–", named *Zoom* (*縮放比例*). *Download* and *More* work.
- **The zoom level's name** is *Zoom {percent}* (*縮放比例 {percent}*) and its text is the percentage, so the visible text is part of the name. Percentages are written by `Intl.NumberFormat` in the page's locale, as percents.
- A zoom change made with a key or a pinch is announced once in the viewer's live region: the new level, or *Fit width*.

### Render budget

- **One page renders at a time**: the visible pages first, and among them the nearest first.
- **One module constant holds the page canvas cap in device pixels**: 5,242,880 on iOS, iPadOS and Android (pdf.js's own value, found with its own `isIOS` and `isAndroid` tests), 16,777,216 elsewhere, and no side over 32,767.
  - Both caps are below WebKit's per-canvas area limit. They are a memory budget, not that limit.
- **A page's backing size** is its CSS size × `devicePixelRatio`, cut down to the cap with `OutputScale#limitCanvas(width, height, maxPixels, maxDim)`. A capped canvas is drawn at the capped size and stretched with CSS.
- **A capped page also gets one detail canvas**, over its visible part and a margin, bounded by the same cap, at full device resolution.
  - It is drawn with `page.render({ canvas, viewport, transform: [dpr, 0, 0, dpr, -minX·dpr, -minY·dpr] })`, the transform pdf.js's own detail view uses.
  - It is drawn again once a scroll or a zoom has settled for 150 ms and the visible part has left the part it drew.
- **All live canvases share one budget**: 3 × the cap on iOS, 4 × the cap elsewhere, at 4 bytes a device pixel (60 MiB on iOS, 80 on Android, 256 elsewhere). The pages furthest from the viewport give theirs up first.
  - It is applied before a page's base is drawn, with the base it is about to get, and again after every draw, with what the pages hold then, so a detail canvas makes its room at once. From stage 7 the same rule counts what a WebGPU document's pages hold (§ Stage 7: the memory budget and the default).
- **Releasing a page** cancels its `RenderTask`, sets its canvases' `width` and `height` to 0, as pdf.js does, and calls `page.cleanup()`. A page that leaves the render window is released.
- **Pages render on the main thread.** `disableWorkerRendering: true` is passed and `GlobalWorkerOptions.rendererSrc` is never set: a canvas handed to pdf.js 6's renderer worker could not be released as above. Stage 3 keeps it: the WebGPU renderer also reads pdf.js on the main thread (§ The WebGPU renderer, *Threads*).
- Pages are drawn with the `canvas` render parameter, not the legacy `canvasContext`, on the default white background, with `annotationMode` left at its default.

### Page indicator

- **The indicator is a pill** centred at the pane's foot: 20px up and 36px tall on desktop, 24px up and 44px tall on a phone.
  - Its surface is opaque `--menu-surface` with a `--menu-edge` hairline and no shadow.
  - Its text is `--ink` at 14px (15px on a phone), in tabular figures, reading "3 / 14".
- In the DOM it comes after the header and before the pages, so it is the next Tab stop after *More*.
- Its name is "{page} / {total}, page {page} of {total}" (*{page} / {total}，第 {page} 頁，共 {total} 頁*). `aria-describedby` points at a visually hidden *Type a page number to go to it* (*輸入頁碼以跳頁*). It has no `aria-live`.
- **The current page** is the one filling the most of the pane's height. A tie goes to the lower number.
- **It shows on scroll and fades out 2 s after scrolling stops.**
  - The fade changes opacity alone, and a faded pill takes `pointer-events: none`, so a tap meant for the page never lands on it.
  - It stays in the Tab and VoiceOver order, and taking focus shows it again.
  - It stays fully shown, its timer paused, while it is hovered, while it or its field holds focus (`:focus-within`) and while the reader types. The timer starts again once the pointer and focus have both left.
- **Pressing it turns it into the page field**: a visible *Page* (*頁*, `aria-hidden`), an input holding the current number with its text selected, and a visible "/ 14" (`aria-hidden`).
  - The input's label is a visually hidden "Page number, {total} pages" (*頁碼，共 {total} 頁*).
  - It is `inputmode="numeric"` and 22px tall, so the 2px accent ring at 2px offset clears the pill's edge.
  - Under a coarse pointer its text is at least 16px ([web.md](./web.md) § Result viewer, *On a phone and a tablet*).
- **Enter commits**: a number scrolls to that page, clamped to 1…N. A blank or non-number entry cancels.
- **Leaving the field commits the same way**: Tab, a click elsewhere, iPhone's *完成* and a tap away. A number jumps, clamped; a blank or non-number entry cancels and the current page comes back. It is the same rule on both platforms.
- Typing the current page changes nothing.
- **A jump** puts the page's top one gap (16px on desktop, 10px on a phone) below the pane's top.
- After an Enter commit, focus moves to the target page's `<section>` (`focus({ preventScroll: true })`) and nothing else is announced. A commit by leaving leaves focus where it went.
- **Escape belongs to the field**: its wrapper carries `data-escape-owner`, which `UiModal` yields Escape to ([web.md](./web.md) § The settings dialog, *Keys over the dialog*). Escape cancels without committing, brings the pill back and returns focus to it. The viewer stays open.
- The pill is drawn inside the dialog's panel, so the result viewer's keyboard frame keeps it above the iOS keyboard with no wiring of its own ([web.md](./web.md) § Result viewer, *On a phone and a tablet*).

### Text

- **Each page in the render window has a pdf.js text layer**: `new TextLayer({ textContentSource: page.streamTextContent(), container, viewport })`. It lies over the canvas, its spans transparent, and the reader selects and copies with the platform's own selection.
- **The layers' geometry is CSS.**
  - The pane carries `--scale-factor` (the zoom × 96/72).
  - Each page carries `--user-unit` and `--total-scale-factor` (`calc(var(--scale-factor) * var(--user-unit))`), and `--scale-round-x` and `--scale-round-y` stay 1px. pdf.js 6 lays its layers out with these, not with `--scale-factor` alone.
  - The text and link layers are set to the full width and height of the page's content layer in the viewer's own CSS, over the size `setLayerDimensions` writes, so they always match the page box.
  - So zooming changes custom properties only, and never rebuilds a text or link layer.
- **The `.textLayer` rules and the link layer's** come from pdf.js's `web/pdf_viewer.css`, scoped under `.pdf-page-content`, its rotation rules too. Nothing else of that file is loaded.
- **Selection** keeps pdf.js's own fix: the text layer's end-of-content element and its `selectionchange` handling, ported from its `TextLayerBuilder`, so a selection dragged past the last span of a line does not jump to the rest of the page.
- **A copy on the Original view copies the selection as plain text**, its whitespace normalised. The Markdown view's serializer ([web.md](./web.md) § Result viewer, *Find and copy*) does not run there.
- **The text layer carries `lang` only when the document names its language** (`TextContent.lang`, the file's `/Lang`). Otherwise its `lang` is empty, so a screen reader does not read an English paper in the page's zh-Hant voice.
- **Fonts.** `cMapUrl` (with `cMapPacked: true`) and `standardFontDataUrl` point at same-origin copies of pdfjs-dist's `cmaps/` and of the Foxit files of its `standard_fonts/` (§ Stage 1: the Canvas 2D viewer, *Files served beside the build*).
  - In a Canvas 2D document, a font that is neither embedded nor a Foxit one, such as Helvetica or Arial, is drawn with a system font (`useSystemFonts`, on by default).
  - Where the device has none, it takes the CSS generic family of its kind, such as `sans-serif`.
  - A document that has its WebGPU device is opened with `disableFontFace: true` and `useSystemFonts: false` (§ Stage 4: the WebGPU core), and keeps them if it later goes to Canvas 2D (§ The fallback). The WebGPU renderer draws such a font's glyphs with the system's fonts itself (§ The WebGPU renderer, *Text*).
    - Glyph outlines then reach the display side as `commonObjs["<loadedName>_path_<fontChar>"]`.
    - Times, Courier, Symbol and ZapfDingbats that are not embedded are drawn from the Foxit files.
    - Every other font that is not embedded has no outline: the Helvetica family and Arial too, since pdf.js would take Liberation for them and the build does not serve it (§ Licences). The renderer draws such a font with `fillText` in pdf.js's own CSS font string (§ The WebGPU renderer, *Text*).

### Links

- **Links are the app's own `<a>` elements**, built from `page.getAnnotations()` into a link layer over the text layer, not pdf.js's `AnnotationLayer`.
  - Each is placed in percentages of the page with the arithmetic of pdf.js's `AnnotationElement._createContainer`, so a zoom moves it with the page in CSS.
  - A link over several quads may have one `<a>` per quad. Its rectangle alone is enough.
- **An external link** is `data.url`, pdf.js's checked URL, never `unsafeUrl`. Only `http:` and `https:` are followed; `ftp:`, `mailto:` and `tel:` are dropped. It opens in a new tab with `rel="noopener noreferrer"`.
- **An internal link** is `data.dest`, named or explicit.
  - A named destination is resolved with `getDestination`. An explicit one starts with a page reference, resolved with `getPageIndex`, or with a 0-based page index.
  - It scrolls to that page and the destination's top. The destination's zoom or fit type is ignored, so the zoom and fit-width mode do not change.
  - Focus then moves to the target page's `<section>` (`preventScroll`).
- **The named actions** NextPage, PrevPage, FirstPage and LastPage scroll.
- **Everything else does nothing**: other named actions, attachments, OCG states, JavaScript and form resets.
- **A link's name** is its overlaid text (`overlaidText`) when pdf.js has one. Without it, an internal link is named *Page {page}* (*第 {page} 頁*) and an external one by its URL's host.

### Loading

- **pdf.js is imported on first use** (`import()`), so no page loads it with its first paint, and a server render never does.
- **A feature probe picks the build** (`supportsModernPdfjs`).
  - The modern build calls the newest built-ins without a guard — `Map.prototype.getOrInsertComputed` on every render, `Promise.try` on every request that waits for a reply, `Math.sumPrecise`, `Uint8Array.prototype.toHex`, the iterator helpers — and an engine that lacks one fails part way through a page rather than at the start. The legacy build polyfills them.
  - The probe tests those built-ins on the main thread, which stands for the worker: both run on the same engine.
  - Each build runs with its own worker (`build/pdf.worker.min.mjs` or `legacy/build/pdf.worker.min.mjs`), set as `GlobalWorkerOptions.workerSrc`. The two report the same version, so a mismatched pair passes pdf.js's check and fails later.
- **The document opens with** `getDocument({ url, cMapUrl, cMapPacked: true, standardFontDataUrl, wasmUrl, useWasm: false, useWorkerFetch: true, enableXfa: false, disableWorkerRendering: true, verbosity: VerbosityLevel.ERRORS })`, and for a document that has its WebGPU device with `disableFontFace: true` and `useSystemFonts: false` besides (§ Stage 4: the WebGPU core).
  - The asset URLs are absolute, built against the page's origin, because the worker resolves a relative one against its own `/_nuxt/` address.
  - Range requests, streaming and the background fetch keep their defaults, so a large file shows its first pages before it is all downloaded, and the rest keeps arriving.
- **Closing the viewer destroys the loading task** (`loadingTask.destroy()`). Every step that awaits pdf.js checks, when it resumes, that it still belongs to the document on screen, since a destroyed task's promise can stay pending for ever.
- **While the document opens**, a 2px accent bar under the header runs back and forth.
  - It is `role="progressbar"`, named *Opening the file* (*正在開啟檔案*), with no value attributes (indeterminate), and goes when the document is open.
  - Under `prefers-reduced-motion` it is static.
  - `loadingTask.onProgress` drives nothing visible: its `percent` is `NaN` without a total, and with range requests the first pages show before most of the file has come.
- **Each page is a white placeholder** before it is drawn. A page not drawn after 0.4 s shows a spinner: `UiSpinner` at 24px, in the content layer's light colours, with no `role="status"`.
- The pane carries `aria-busy="true"` until page 1 is drawn.
- **Opening and its end are announced** in the viewer's live region: *Opening {name}* (*正在開啟 {name}*), then *Opened, {total} pages* (*已開啟，共 {total} 頁*).

### Password

- **A PDF that needs a password asks for it in the page**, centred: a lock glyph, the heading *This PDF needs a password* (*這份 PDF 需要密碼*), the body, the field and *Open* (*開啟*). The browser's dialog is never used.
- The body says what holds: *The password is used only in this browser, to open the file. It isn’t sent to the server or saved.* (*密碼只在這個瀏覽器裡用來開啟檔案，不會傳到伺服器，也不會儲存。*)
- **The password goes to pdf.js only**, through `loadingTask.onPassword(updateCallback, reason)` (`PasswordResponses.NEED_PASSWORD` 1, `INCORRECT_PASSWORD` 2). It is never sent to the server, stored, logged or put in a URL. Reopening the file asks again.
- The field is a password field, and it takes focus when the prompt appears.
- **A wrong password** keeps focus in the field and selects its text. Under the field *That password isn’t right. Try again.* (*密碼不對，再試一次。*) appears with `role="alert"`, the field is `aria-invalid` and its `aria-describedby` points at that line. The first prompt shows no error.
- While the prompt shows, zoom is disabled, and *Download* and *More* work.

### Errors

- **A document that cannot be opened shows a centred state**: a glyph, an `<h3>` title and the reason, with actions by cause. No English error code and no blank view is ever shown. It is the state sheet every original's viewer shares ([media-viewer.md](./media-viewer.md) § The shell).
- **Corrupt**: `InvalidPDFException`, any other parse failure, and any failure not named below.
  - *This PDF can’t be shown* (*無法顯示這份 PDF*) over *The file’s contents can’t be read. It may have been damaged when it was uploaded. You can download the original and open it in another app.* (*檔案的內容讀不出來，可能在上傳時就已經損壞。你可以下載原檔，用其他程式打開看看。*)
  - Its actions are *Download ({size})* (*下載（{size}）*; plain *Download* when the size is not known), the primary one, and *Open in new tab* (*在新分頁開啟*), a link.
- **Network**: the fetch rejects, or the server answers 5xx. *Could not reach the server.* (*無法連線到伺服器。*, `errors.network`) with *Retry*, which opens the document again.
- **Signed out**: a `ResponseException` with `status` 401. *Your session has ended. Sign in again to continue.* (*登入階段已結束，請重新登入。*, `errors.signedOut`), handled as an ended session is everywhere else in the app ([web.md](./web.md) § Rules).
- **Gone**: a `ResponseException` with `missing` true (a 404). *This file is no longer here.* (*這個檔案已經不在了。*) with *Back to Files* (*回到檔案*), which closes the viewer.
- **A document-level error is announced once**, its title and reason, in the viewer's live region.
  - Focus moves to the heading (`tabindex="-1"`) only if it was inside the content that went away or had fallen to `<body>`.
  - Focus on a header control stays there.
- **A page that fails to draw keeps its place** and its known size: its own, or page 1's while it has none. The other pages draw as usual.
- A page failure caused by a 401, a 404 or the network takes the wording of the matching document state, never a claim that the page is broken.
- **Any other `getPage` or `render` rejection** shows, centred on the page, *Page {page} can’t be shown* (*無法顯示第 {page} 頁*, an `<h3>`), *This page wasn’t drawn. The other pages aren’t affected.* (*這一頁沒有畫出來，其他頁不受影響。*) and *Retry*.
  - The `<section>` is then named *Page {page}, can’t be shown* (*第 {page} 頁，無法顯示*), and the button *Retry page {page}* (*重試第 {page} 頁*).
- **A page failure never moves focus.** It is announced once per failure, and only while the page is in view.
- **While a retry runs**, its button stays where it is, `aria-disabled` and busy, so it keeps focus. A retry that works moves focus to the page's `<section>`. A retry that fails keeps focus on the button and announces again.
- A cancelled render (`RenderingCancelledException`) and the abort that closing the viewer causes are not errors and show nothing.
- `stopAtErrors` stays false, so a damaged content stream draws as far as it goes.

### Colours

- **The header** is unpainted, so it is the panel's `--paper` (#ffffff light, #1c1c1e dark), the same on Original and on Markdown.
- **The surround**, the scroll pane behind the pages, is `--desk` (#f5f5f7 light, #000000 dark).
- **A page is always white paper**, its colours never inverted. Its border follows the theme (`--line-strong`: #d2d2d7, #48484a).
- **Each page has one content layer** that holds the canvas, the text layer, the link layer, the spinner and the failed-page state.
  - It carries `color-scheme: light`, so every token inside it takes its light value in both themes, and its paper is `--paper` under it.
  - The page element itself does not carry it, so its border follows the theme.
- **The pill** is opaque `--menu-surface` with `--menu-edge` in both themes, never glass, because it sits on white paper and has to be read there. In dark, *Page* and "/ 14" are `--muted` (#98989d), the digits `--ink`, and the input's fill is `--fill`.
- The header's controls are the existing glass capsule and round back button (`--glass`, `--shadow-glass`).
- **The state glyphs** — `lock`, `file-x` for a document, `file-exclamation-point` for a page — are 48px on a document state and 40px on a page, in `--faint`, at stroke 1.75, and `aria-hidden`.

### Phone

- **The header** is the compact one of the result viewer's phone layout: *Close* at the left, the filename centred at 14px semibold with no tracking, and at the right a capsule of *Download* and *More* only ([web.md](./web.md) § Result viewer, *On a phone and a tablet*).
- **More** has the same facts and views as on desktop, then a zoom group, set off by a rule: *Fit width* (*符合寬度*), *Zoom to 2×*, *Zoom to 3×* and *Zoom to 5×* (*放大 2 倍*, *放大 3 倍*, *放大 5 倍*), multiples of fit width with the current one checked, then the file operations and *Open in new tab*, in the order of [media-viewer.md](./media-viewer.md) § The More menu. So zoom works without a gesture, under VoiceOver or Switch Control. From stage 2 its first item on the Original view is *Find* (§ Stage 2: find and the jump to the original).
- **Pinch** zooms about the fingers, from fit width up to 5 × fit width.
- **A double tap** toggles between fit width and 2 × fit width, about the point tapped.
- The pane takes pinch and double tap with `touch-action: pan-x pan-y` and its own handlers. The viewport meta keeps page zoom: no `user-scalable=no` and no `maximum-scale`.
- A long press still makes the platform's text selection.
- The system's left-edge back swipe is an accepted limit and is not fought.

### Accessibility

- **The DOM order** is the header (back, the `<h2>` filename, the capsule), then the page indicator, then the pane. Painting order is set by z-index alone.
- **The capsule** is `UiCapsule`'s `role="group"` named *Reader tools* (*閱讀工具*), with no roving tabindex. Disabled zoom buttons are natively `disabled`.
- The back button is named *Close*.
- **The pane is `<main tabindex="0">`** named after the file.
  - When the viewer opens on Original it takes focus with `focus({ preventScroll: true })`.
  - Its ring is the 2px accent drawn inside its edge, shown only while the keyboard moves focus ([web.md](./web.md) § Rules).
- **Each page is a `<section>`** named *Page {page} of {total}* (*第 {page} 頁，共 {total} 頁*), with `tabindex="-1"` and no ring.
  - Its canvases are `aria-hidden="true"`.
  - Its accessible content is the text layer and the links, in reading order.
- State titles are `<h3>`, one level under the shell's `<h2>`.
- **The viewer has its own polite live region** (`useStatusNote`), since the result viewer's sits with the Markdown view. It says: opening and opened, a zoom by key or pinch, a document error once, and a page error once while in view.
- Figure alt text from `getStructTree()` and a note that a page is a scan are not built.

### Keyboard

- **Once the pane holds focus**, Space, Shift+Space, PageUp, PageDown, Home, End and the arrow keys scroll it with the browser's own scrolling, sideways too when the page is wider than the pane.
- A click on a page leaves focus in the pane, the nearest focusable ancestor, so the keys keep working after a click.
- The zoom keys are in § Stage 1: the Canvas 2D viewer, *Zoom*.

### What stage 1 does not do

- No find in the original and no jump from the document to it: both are stage 2 (§ Stage 2: find and the jump to the original).
- **No print.** Ctrl/⌘P is left to the browser. *Open in new tab* is the way to print.
- No thumbnail sidebar. Images, video, audio and other files have their own views ([media-viewer.md](./media-viewer.md)).
- No go-to-page key and no fit-width key.
- No form fields, no annotation editing, no PDF JavaScript, no ICC colour management (qcms is WebAssembly) and no XFA.

### Files served beside the build

- **The worker** is `pdf.worker.min.mjs` of the chosen build, imported with Vite's `?url`, so the build emits it as a hashed `/_nuxt/` asset on this origin. pdf.js wraps a cross-origin `workerSrc` in a `blob:` URL, which the site's `worker-src 'self'` would refuse ([deployment.md](./deployment.md) § Security headers).
- **The data files** are served under `/pdfjs/<version>/`, `<version>` being the installed `pdfjs-dist`'s. These files, and only these:

  | Path | Files | For |
  |------|-------|-----|
  | `cmaps/` | `*.bcmap`, `LICENSE` | CJK text in fonts that are not embedded and use a predefined CMap |
  | `standard_fonts/` | `Foxit*.pfb`, `LICENSE_FOXIT` | The standard fonts pdf.js draws from its own data, Symbol and ZapfDingbats among them |
  | `wasm/` | `jbig2_nowasm_fallback.js`, `openjpeg_nowasm_fallback.js`, `LICENSE_JBIG2`, `LICENSE_PDFJS_JBIG2`, `LICENSE_OPENJPEG`, `LICENSE_PDFJS_OPENJPEG` | JBIG2 and JPEG 2000 images, decoded in JavaScript |

- No `.wasm` file, no QuickJS, no qcms, no `iccs/` and no Liberation font is served (§ Licences).
- **A local Nuxt module copies them** (`modules/pdfjs-assets.ts`).
  - At build time it copies that list from the installed `pdfjs-dist` into the build directory, and registers each folder as a nitro public asset directory at `/pdfjs/<version>/<folder>`, cached for a year.
  - It sets `runtimeConfig.public.pdfjsBase` to `/pdfjs/<version>`, read from the installed package, so no version is written by hand.
  - The version is in the path because a year's `immutable` cache would otherwise keep an older pdf.js's data after an upgrade.
  - Nothing of it is committed, and a path outside the list is a 404.

### The code

- Pure, framework-free modules in `app/lib/pdf/`, each with its vitest test, none importing `pdfjs-dist`:
  - `zoom.ts`: the zoom's mode and scale, the limits, the ladder, fit width and fit page, the opening zoom, a phone's multiples, the anchored scroll of a zoom commit, the percentage, which menu preset is checked, and the viewer's state as the result viewer reads it;
  - `layout.ts`: the page boxes, their tops, the column width, the render window, the pages that need a size, the current page, a jump's offset, the correction for a size change above the viewport and a destination's offset;
  - `budget.ts`: the cap by platform, a page's backing size, the detail canvas's part and size, a document's total in bytes by its renderer, and which pages give up what they hold under it;
  - `page-input.ts`: the page field's parsing, clamping and commit or cancel, for Enter and for leaving;
  - `errors.ts`: a failure read as corrupt, network, signed out, gone or cancelled, and a page's own failure;
  - `links.ts`: the external URL filter, a link's box on the page, an explicit destination's page and top, and a named action's step;
  - `support.ts`: the probe that picks the modern or the legacy build.
- Browser-side modules in `app/lib/pdf/`, which with `scene-input.ts` below are the only app code that touches pdf.js (the developer scripts reach it through `scripts/pdfjs-node.ts`):
  - `pdfjs.ts`: loads the chosen build and its worker once, and opens a document;
  - `page-view.ts`: one page's section, text layer and link layer, and its drawing half, Canvas 2D or WebGPU as the document was opened;
  - `text-selection.ts`: the selection fix and the plain-text copy, ported from pdf.js's `TextLayerBuilder`;
  - `gestures.ts`: pinch from `wheel` with `ctrlKey`, WebKit's gesture events and two-finger touch, and the double tap.
- The WebGPU renderer, loaded once a document has its device, except `renderer.ts` and `gpu/device.ts`, which every document's open reads:
  - `renderer.ts` (pure): the switch and the open options;
  - `canvas-surface.ts`: the Canvas 2D drawing half, moved from `page-view.ts`;
  - `webgpu-renderer.ts`: the device, the raster worker, losses and the console report;
  - `webgpu-surface.ts`: one page under WebGPU, its reading, base and sharp canvas;
  - `sharp.ts` (pure): the base and sharp canvas rules, ported from pdf.js's `PDFPageDetailView`;
  - `gpu-report.ts` (pure): the console lines;
  - `raster.worker.ts`: the raster worker;
  - `raster/` (pure, beside their tests): the messages, the sparse-strip rasteriser ported from Vello and kurbo, the document's glyph outlines, the placement and coverage of a glyph with no outline, the region job, from stage 6 the draw list's command stream and the gradients, and the CPU compositor the tests use;
  - `gpu/`: the device, the bound on a wait for it (`wait.ts`), the strip shader and pipelines, from stage 6 the mesh shader, uploads, frames and the sharp canvas; `gpu/bytes.ts` is pure.
- `app/components/pdf/Viewer.vue` (`PdfViewer`) mounts it in the pane and owns the zoom keys and the live region; `PageIndicator.vue` (`PdfPageIndicator`) is the pill and the page field. The result viewer owns the header around them ([web.md](./web.md) § Result viewer).
- `app/components/pdf/DocumentError.vue` (`PdfDocumentError`) draws its states through `ViewerStateSheet`, and the viewer's loading bar is `ViewerLoading`, both in `app/components/viewer/`; the pane's keyboard ring is `useKeyboardFocus` (`app/composables/`) with the `.keyboard-pane` and `.keyboard-frame` rules in `app/assets/css/main.css`, which every original's pane shares: the viewer's root is the frame that draws the ring over the pages. The image view and the player share them ([media-viewer.md](./media-viewer.md) § The code).
- The image view imports `gestures.ts`, and parts of `zoom.ts`, `layout.ts` and `errors.ts`, as they are. Nothing in `app/lib/pdf/` imports `app/lib/media/`, and a change to one of those four files is checked against both viewers.
- `app/assets/css/pdf-layers.css` holds the text and link layers' rules taken from pdf.js.
- **Pure modules in `app/lib/pdf/scene/`** (stage 3), ported from pdf.js (`CanvasGraphics`, `util.js`) where they say so, each with its vitest test, none importing `pdfjs-dist`:
  - `ops.ts`: pdf.js's op codes;
  - `matrix.ts`: affine helpers;
  - `scene.ts`: the page scene's typed layout and builder;
  - `clips.ts`: clip-chain interning;
  - `state.ts`: graphics and text state;
  - `text.ts`: glyph placement;
  - `adapter.ts`: the op-list walk;
  - `slice.ts`: running it in slices of about 8 ms;
  - `coverage.ts`: the op coverage table;
  - `check.ts`: the stage 3 comparison and its report;
  - `fixture.ts`: stored op-list fixtures, with `fixtures/`.
- **`app/lib/pdf/scene-input.ts`** reads a page's operator list, fonts, images and text from pdf.js into the adapter's input. It types the few members of pdf.js it reads with its own interfaces and imports nothing from `pdfjs-dist`, so the scripts below use it as it is, and from stage 4 the viewer calls the same function with the browser build's page.
  - An image pdf.js could not decode resolves as nothing and is left out of the input, as pdf.js skips it. The adapter notes it as missing.
  - An abort rejects the read even while it waits on an object, since `page.cleanup()` drops the callbacks of objects still pending.
- **Developer scripts in `scripts/`**, not tests: `capture-oplists.ts` (`pnpm fixtures:oplists`) with the hand-written PDFs of `pdf-fixtures/`, and `check-scene.ts` (`pnpm scene:check`, § Stage 3: the scene check). Both open and draw a document through `pdfjs-node.ts`.
- The relative imports inside `scene/`, in `scene-input.ts` and in `scripts/` carry their `.ts` extension, unlike the rest of `app/lib/pdf/`, because Node runs the scripts by stripping types and resolves no extensionless path.

### The device test list

The stage 1 viewer is checked by hand with this list on the owner's Mac and iPhone ([testing.md](./testing.md) § Frontend).

**Mac, Safari 27.2** (and Chrome where noted):

1. Open a converted PDF on Original. Page 1 shows at 100% (or fit width in a narrow window), the header is white and the surround light grey.
2. Press ⌘+ and ⌘−. Only the PDF changes size, the header and menus do not, and the level steps through the ladder. Repeat in Chrome.
3. Press ⌘0. The PDF goes to 100% and the menu's 100% row is checked.
4. Pinch on the trackpad. The PDF zooms about the cursor, the page around it never zooms, and pages are sharp after you let go.
5. Zoom to 500% on a dense page. Nothing is blank and the visible part is sharp.
6. Zoom past the window's width, then two-finger swipe to the left edge and keep swiping. Safari does not go back and the viewer stays open.
7. Open the viewer by mouse and press Space, PageDown, the arrows, Home and End. The pages scroll with no ring drawn. Press Tab to the pane: an inset ring appears.
8. Choose *Fit width* and resize the window. The page keeps the window's width. Zoom by hand and resize again: it no longer follows.
9. Scroll, stop and wait 2 s. The pill fades. Hover it, or Tab or ⌥Tab to it: it shows and stays.
10. Click the pill, type 9 and press Enter. The view jumps to page 9 and the pill reads 9 / 14.
11. Type 99 and press Enter: the last page. Type nothing and press Enter: no jump.
12. Type 5 and press Tab: it jumps to 5. Clear the field and click a page: it cancels.
13. Press Escape in the field. The field closes and the viewer stays open.
14. Select a paragraph, press ⌘C and paste into Notes. The text comes out as plain text.
15. Click an internal link, such as a citation. The view scrolls to that page and the zoom does not change. Click a web link: it opens in a new tab.
16. Turn on dark mode. The header and surround are dark, the page is still white with its colours not inverted, and the pill is opaque and readable.
17. Open a PDF that needs a password. The cursor is in the field. A wrong password shows the red line and keeps the text selected, and VoiceOver reads it out.
18. Open a damaged PDF. *This PDF can’t be shown* shows with *Download ({size})* and *Open in new tab*, which opens the browser's viewer in a new tab.
19. Open a PDF with portrait and landscape pages mixed, and scroll fast past pages not yet sized. What you are reading does not jump.
20. Press ⌘F on Original. Safari's own find opens and finds text only on nearby pages.
21. With VoiceOver, Tab runs Close, the zoom controls, Download, More, the pill, then the pages. Each page reads as *Page N of M* followed by its text.
22. Zoom to 200% on page 5, switch to Markdown from More and back to Original. The view is on page 5 at 200%.

**iPhone, Safari 27.2**:

1. Open a PDF. It fits the width, you can scroll to the last page, and the header shows only Download and More.
2. Pinch. Only the PDF zooms, up to 5×, never below the screen's width, and it is sharp after you let go.
3. Zoom to 5× on a dense page. Nothing is blank.
4. Double tap: 2×. Double tap again: fit width.
5. Open More and choose *Zoom to 3×*. The view goes to 3× and the row is checked.
6. Flick fast through the file, landscape pages included. Nothing jumps and the fling is not cut short.
7. Tap the pill during a fling. The scroll stops and the pill stays for 2 s. The next tap opens the field.
8. Type 7 and tap *完成*: page 7. Open the field again, clear it and tap a page: no jump.
9. While typing, the pill sits above the keyboard and the header stays on screen.
10. Long-press a word. The system's selection appears and the page does not zoom.
11. Tap a web link inside the PDF. It opens in a new tab.
12. Turn on dark mode. The pages stay white and the pill is readable.

## Stage 2: find and the jump to the original

Stage 2 adds two things to the Original view of a PDF: find over the whole file, and a way from a block of the document to its place in the file. Both stand on the one page frame of [parsing.md](./parsing.md) § The page frame.

### Find

- **The same find bar as the Markdown view** ([web.md](./web.md) § Result viewer, *Find and copy*): the glass capsule at the pane's top right, the field, the counter, previous, next and close. It is one component, `ViewerFindBar`, drawn by both views.
  - The header's Find button opens it on the Original view of a PDF, and Ctrl/⌘F does while the viewer's dialog is the topmost one. The browser's own find is suppressed there.
  - On a phone it is More's first item, *Find*, and the bar lies across the pane's top.
  - The button is disabled until the document is open. An image's Original view has no Find.
  - Enter and Shift+Enter step. Escape closes the bar and not the viewer, from the field and from anywhere in the pane, so a reader who clicked a page to select text over a hit does not close the document with it. Closing it returns focus to the pane.
- **It searches the whole file, not the pages mounted.**
  - The first time the bar opens for a document, the viewer reads every page's text in page order with `page.getTextContent({ includeMarkedContent: true, disableNormalization: true })`: the options the text layer's own stream is read with, so the two give the same items in the same order.
  - The text is kept for as long as the document is open. Nothing is read for a reader who never opens the bar.
  - While pages are still being read the counter grows, and it reads *Searching…* (*搜尋中…*) while there is no current hit yet.
- **How text is matched.**
  - A page's text is its items in order, a line end read as one space and every run of whitespace as one space.
  - Both the text and the query are folded: Unicode NFKC, then lower case, a base character with its combining marks taken together. So `fi` finds the ligature *ﬁ* and half-width letters find full-width ones.
  - A hit lies within one page. A word hyphenated at a line end and a sentence that runs over a page break are not found. These are known limits.
  - Hits never overlap, and they are counted in page order.
- **The current hit.** A new query takes the first hit at or after the current page, and wraps to the file's first hit when there is none. A query typed further stays on the hit it is on for as long as that still matches, and otherwise takes the next one after it. The counter reads as on the Markdown view, *n / total*.
- **Stepping scrolls to the hit and keeps the zoom.**
  - A hit already inside the pane, 48px clear of its edges, moves nothing.
  - Otherwise the pane scrolls so the hit is a third down it, and sideways to it when the page is wider than the pane.
  - A hit on a page with no text layer yet is scrolled to by its text item's place on the page, then placed exactly once the layer is built.
  - A scroll of find's, and any scroll of the reader's own, drops a landing the viewer still owes: a link's destination or a jump's box on a page whose size was not read yet.
- **Hits are painted with the CSS Custom Highlight API** on the text layers' own text nodes, under the Markdown view's two highlight names. The layers are never rewritten, so selection and copy are unchanged. Only the pages in the render window hold ranges; they are made again when a page's layer is built or dropped.
  - Every hit takes the accent as a wash (`--find`), as on the Markdown view.
  - The current hit takes `--find-current` at 45%, not solid with white text as the Markdown view has it. The glyphs a reader sees are the canvas's, under the text layer, and the layer's own text is a substitute font stretched to each run's width: a solid fill would hide the real glyphs, show the substitute ones, and leave the edge of a real glyph beside it wherever the two differ.
  - A highlight's edges follow the text layer, so they can sit a little off the drawn glyphs inside a run, as a selection's do.
  - A browser without the API still steps and scrolls.
- **A file with no text** (a scan): once every page is read and none has text, the counter reads *No searchable text* (*沒有可搜尋的文字*) whatever is typed, and previous and next are disabled. A file with text on some pages searches those.
- **Leaving.** The bar closes with the Original view. The text read is dropped with the document.

### The jump from the document

- **Every block's menu has *Show in original*** (*在原檔中顯示*, `file-search`), after *Copy link to block* ([web.md](./web.md) § Editing, *The block handle and its menu*). It is in the menu of a selection too, for its first block.
  - It is not drawn for a markdown document, which has no original.
  - It is disabled with *Original not kept* (*沒有保留原檔*) under it when the parse kept none.
- **Where it goes.** It shows the Original view at the block's page, the zoom as the reader last left it there.
  - A figure goes to the page its placeholder names, and its box is centred in the pane. Any other block goes to the page it sits in, by that page's marker, with the page's top one gap below the pane's top. A block above the first marker goes to page 1.
  - A page number past the file's last page goes to the last page.
  - It does not write the document's remembered view: the reader is looking something up, not changing how the document opens. For the same reason, leaving the Original view while the pill still shows keeps the page the reader last had there (the zoom is the one they leave at), so More's *Original* still goes back to where they were reading the file.
- **A figure's box is outlined on the page**: a 2px `--accent` outline at `--radius-sm`, filled with the accent wash (`--find`) that fades over 0.7 s and leaves the outline. With *Reduce motion* the wash is not drawn.
  - The box is the figure's `bbox`, 0–1000 of the page frame, drawn in percentages of the page's content layer, so it holds through any zoom.
  - A parse older than `pipeline_version` 11 measured its boxes on the MediaBox, so on a page whose CropBox differs the outline is off by that difference. This is a known limit; parsing the file again corrects it.
  - It takes no pointer events and is `aria-hidden`.
- **An unverified figure has a way there too.** Beside *Crop not verified* stands *See original* (*看原檔*), which does what the figure's menu item does. It is not drawn when no original is kept.
- **The way back.** After the jump, the pill of the Markdown view's way back ([web.md](./web.md) § Editing, *The way back after a jump*) stands at the foot of the Original view, with the same text, the section the reader left, and the same key, ⌘[ (Ctrl+[ elsewhere).
  - Pressing it shows Markdown where the reader was and puts focus on the block they came from.
  - The page indicator stands above the pill while it shows.
  - The pill and the outline go together: on going back, on closing the viewer, on choosing a view from More, and once the reader has scrolled until the page is more than a pane's height out of view.
  - The viewer takes ⌘[ on the Original view only while the pill shows.
- **An image document** jumps the same way: the Original view is the image, a figure's box is outlined on it in percentages of the picture, and the pill is the same ([media-viewer.md](./media-viewer.md) § The image view).

### The code

- `app/lib/pdf/find.ts` (pure, with its test): a page's folded text with the map back to its text items, the hits of a query, the next and previous hit, and the hit a new query starts on.
- `app/lib/find-highlight.ts`: the two registered highlights, shared by both views' find.
- `app/composables/usePdfFind.ts`: the reading of the pages' text, the hits, the ranges over the mounted text layers and the scroll to a hit.
- `app/components/viewer/FindBar.vue` (`ViewerFindBar`): the bar, with no search of its own. `MdFind` and `PdfViewer` draw it.
- `app/lib/pdf/layout.ts` gains the offset that centres a box of a page in the pane.

### The device test list

**Mac, Safari 27.2:**

1. Open a converted PDF on Original and press ⌘F. The bar opens, Safari's own does not. Type a word that is on a later page: the counter shows the total, the view scrolls to the first hit from where you were, and that hit is a deeper blue than the others.
2. Press Enter several times, then Shift+Enter. The view follows the current hit across pages and the zoom never changes.
3. Zoom to 300% and step again. The current hit comes into view sideways too.
4. Type `fi` in a paper typeset with ligatures. Words with *fi* are found.
5. Select text over a hit and copy it. The copy is the plain text.
6. Press Escape. The bar closes, the hits lose their colour and the viewer stays open.
7. Open a scanned PDF with no text and press ⌘F. The bar reads *沒有可搜尋的文字*.
8. On Markdown, open a figure's block menu and choose *在原檔中顯示*. The Original view opens with the figure in the middle, outlined in blue, and a pill at the foot names the section you left.
9. Press ⌘[. You are back at the same place in the document, focus on the figure.
10. Jump again and scroll two screens away. The outline and the pill are gone.
11. Choose *在原檔中顯示* on a paragraph. The Original view opens at that paragraph's page, with the pill and no outline.

**iPhone, Safari 27.2:**

1. On Original, open More and choose *搜尋*. The bar lies across the top, and the field does not zoom the page when it takes focus.
2. Search a word and step with the bar's arrows. The view follows.
3. On Text, select a figure, open its menu and choose *在原檔中顯示*. The figure is outlined, the pill stands above the page indicator's place, and a tap on it goes back.

## Stage 3: the scene check

Stage 3 builds each page's scene and checks it against pdf.js's own Canvas 2D drawing of the same page, in Node. Nothing of it reaches a reader's browser.

- **Where it runs.** The same comparison, `scene/check.ts`, runs in two places:
  - the unit tests, on every page of the stored operator-list fixtures (§ Testing);
  - `pnpm scene:check <file.pdf> [first-last]` in `apps/web`, on any PDF on disk.
- **How the script reads a page.** It opens the file with pdf.js's legacy build in Node, with the app's font and asset options and the WebGPU renderer's two (`disableFontFace: true`, `useSystemFonts: false`).
  - It draws each page at scale 1 into pdf.js's Node canvas (`@napi-rs/canvas`) with `recordOperations: true`, so pdf.js records each op's box.
  - It reads the page's input through `scene-input.ts` and runs the adapter on it.
- **What is compared.**
  1. **Boxes.** pdf.js's recorded boxes of its drawing ops and the boxes of the scene's drawn rows are each marked on a 256 × 256 grid over the page. Each grid is compared with the other one widened by a cell. Where pdf.js records a box the scene can follow, the grid follows it; where it records one that says nothing of where it drew, that content is left out of both grids and counted (the report's `not read: N ops, M rows`).
     - **Left out of both grids.** These are a text run of an outline font, or a run that adds to the clip; a run of a Type 3 font whose glyphs paint a group; content inside a form drawn in hidden optional content; and content under a clip to a path with no points.
       - pdf.js records an outline font's run as its whole clip box, since under `disableFontFace` it draws those glyphs as paths it does not measure. It records a run that adds to the clip the same way. On a page of text that box is the page. The text comparison checks those glyphs.
       - pdf.js records what a Type 3 glyph's procedure paints as the run's box, and does not cut it by a group's bbox, which it clips the drawing to.
       - In hidden optional content pdf.js still records a path's box, and both grids read it there. Inside a form drawn in hidden content it records it without the form's matrix and bbox.
       - pdf.js takes a clip to a path with no points as the whole plane in its boxes, and draws nothing under it. The clip holds until the restore of the level it was set in.
     - **Cut on pdf.js's side.** pdf.js clips its drawing to a group's bbox and an annotation's rect, but does not cut its boxes by either. Its grid is cut by them, as the scene's boxes are.
     - **Marked from the clip above, on the scene's side.** pdf.js does not cut its boxes by a text clip. A scene row under one is marked by the box of the clip above the outermost text clip, or the page.
     - **Marked on the edge, on the scene's side.** pdf.js records a box clamped into its clip box. It takes a `W` clip's box as the largest min and the smallest max of the clips on each axis, with no test for empty, so a clip off the page leaves a box on the edge cells beside it, even under a clip on the page. A scene row its clips cut away entirely is marked by that box, clamped onto the page, when it lies off the page on an axis. A form's bbox and a d1 box are taken the same way, though pdf.js records nothing under an empty one, so the scene may mark edge cells pdf.js lacks.
     - **The pending clip.** A `W` pending when a `restore` runs, or when a form's bbox or an annotation's rect ends the path, clips nothing. One pending at a group's bbox clips the group's first path.
  2. **Text.** The scene's glyphs, character by character with whitespace removed, against `getTextContent({ disableNormalization: true })`, with `getTextContent`'s own rules applied to the scene's side.
     - A glyph that is a format mark (`\p{Cf}`) is dropped.
     - A glyph whose origin lies off the page is dropped, unless it is a zero-width mark (`\p{Mn}`). pdf.js keeps a glyph that starts off the page by less than its advance, which the scene cannot know. So the first character of an item that starts off the page is left out too. Both are counted (`off the page: scene N, content M`).
     - pdf.js reorders an item that holds a right-to-left character. Such an item is compared as a set of characters, and counted (`right-to-left items unordered: N`).
  3. **Origins.** Each text item's origin against the origin of the glyph that carries its first character, within 1 pt.
     - Some items are not compared: one that starts with whitespace or off the page, and one whose first glyph pdf.js draws away from the pen. That is a vertical font's glyph, and a glyph of a Type 3 font whose font matrix translates.
- **The report** is a few lines per page, in English: counts by kind, the features a later stage draws, content not drawn and why, the grid and text differences, and a verdict. The script's last line is `checked N pages, M mismatches`, and it exits with 1 when M is not 0.
- **What counts as a mismatch.** A page mismatches when pdf.js drew where the scene has nothing, when the text differs, when an origin is off by more than 1 pt, or when an op shows up that pdf.js's operator list never emits. Scene cells pdf.js left empty are reported and are not a mismatch, since the scene's boxes are conservative (stroke miters, a missing font's em box).
  - Where pdf.js departs from the PDF and the scene follows the PDF (§ The page scene), the check reports what pdf.js drew. One known case is a `cm` that a form in hidden optional content leaves unbalanced.
- **Nothing in it sends a page anywhere**: not to a server, and not to another renderer. It reads a local file and prints.

## Stage 4: the WebGPU core

A document asks for a WebGPU device and then opens its file (§ Stage 7: the memory budget and the default, *The device comes before the file*). With a device it opens with `disableFontFace: true` and `useSystemFonts: false`, so pdf.js hands over glyph outlines as stage 3's scene check read them, and the whole document is drawn by WebGPU. Without one it opens and is drawn as a Canvas 2D document. In stages 4 to 6 only `?pdfRenderer=webgpu` on the files page did this; from stage 7 that switch adds the console report and the hooks.

- **What it draws.** Fills and strokes in a solid colour (dashes, joins, caps, the one-pixel minimum width), clips, images and image masks with pdf.js's placement, smoothing and pre-halving, constant alpha, optional content, forms, annotation appearances, and groups that need no layer: a group at alpha 1, and a translucent group holding one paint (one fill or stroke of a path, one image or image mask; from stage 5 one glyph's fill or stroke).
- **What it draws as nothing, and counts.** Text and text clips, which stage 5 draws (§ Stage 5: text); shadings, patterns, groups that need a layer, soft masks, blend modes and transfer functions (stage 6). A soft mask's content, a transparent paint and a group at alpha 0 draw nothing and are not counted.
- **The console report**, under `?pdfRenderer=webgpu` only. Lines start with `[pdf webgpu]`: the device once; per page the reading (operator list, adapter time and slices, scene size, clone time, uploads), what was not drawn, and each job (its size, the worker's time, the main thread's time, the GPU's time and the memory held).
- **The loss hook.** Under `?pdfRenderer=webgpu`, `__pdfWebgpu.loseDevice()` in the console loses the device on purpose.
- **An expected 404.** With `useSystemFonts: false`, pdf.js may ask for a Liberation font the build does not ship (§ Licences); the 404 is harmless. From stage 7 any reader's browser may make that request, for a document with such a font.
- **The pixel check.** Outside text, a page agrees with pdf.js's Canvas 2D drawn with its text operators left out: at most 0.5% of pixels have no neighbour within 48 levels. The known differences are the dot of a zero-length subpath with a round cap, which the PDF asks for and Canvas 2D does not draw; the edge pixels where a stroke's outline overlaps itself, at its joins, where the strips add the coverage of the overlapping pieces (Vello's analytic coverage) and Canvas 2D takes their union, so such an edge can be up to twice as dark; and `pendingEOFill` (§ The page scene).

### The developer test list

Each open question has a fallback of the same mechanism; the PR builds none of them, and each result is recorded here.

- **E1** Safari shows the sharp canvas's move, resize and redraw in one frame, with no gap or misplaced frame: a 120 Hz screen capture of a ladder zoom 100% to 500% and back, and of a scroll at 400%. Fallback: draw into a spare canvas underneath and drop the old one at the next frame.
- **E2** The worker's job time in Safari at 300% and 500% on a dense page and a figure page, and on the iPhone at 5×. Fallback: a smaller sharp area factor.
- **E3** The base's read-back and `putImageData` time on the iPhone. Fallback: write the base in bands across tasks, or a 0.5 MP phone base.
- **E4** How many WebGPU canvases the iPhone keeps under memory pressure while flicking through a long paper at 3×. Fallback: a smaller sharp area factor on a phone.
- **E5** The cost of a sharp canvas resize in Safari (the job line says `resized`). Fallback: a larger step than 256.
- **E8** Colour, placement and upload time of a paper with large images. Fallback: copy the pixels in the raster worker and write them to the texture.
- **E10** The scene's clone time to the worker (the read line). Fallback: transfer its typed arrays.
- **E12** The main thread's time to write the strips and draw (the job line's main time), and to upload images (the read line's longest slice). Fallback: write the strip data in the task before the one that places and draws.
- **E13** The GPU's time on the densest page at 500% (the job line's GPU time). Fallback: a smaller sharp area factor.
- **E14** A page with 256 images: upload slices and job main time. Fallback: build the image bind groups in the task before the draw.
- **E15** Backgrounding the tab on the iPhone and coming back. Fallback: the loss rule (§ The fallback).
- **E16** Low Power Mode on the iPhone. Fallback: as E2.
- **E17** An image over 8192 px on a side (resized before upload). Fallback: resize it in the raster worker with a scaled `drawImage`.
- **E18** The text layer's time at a zoom commit at 400%, which is stage 1's and reported only.
- **E19** Whether a page's box sits on whole device pixels, so the sharp canvas is not resampled: text against the picture at 500%. Fallback: offset the sharp canvas by the box's fraction.
- Also: select text and follow links at 400%; dark mode; an image mask and a clipped figure against the switch off; rotate the iPhone; a pinch on the trackpad and on the iPhone, sharp within a moment after the fingers lift; the loss hook through Web Inspector.

## Stage 5: text

With stage 4's open options, the WebGPU renderer draws the page's text (§ The WebGPU renderer, *Text*).

- **What it draws.** Every glyph in each render mode: filled, stroked, both, and added to the text clip in modes 4 to 7, with a glyph's fill and stroke drawn before the next glyph's. Text clips, Type 3 glyphs, vertical text, and text inside forms, annotations and Type 3 procedures. A run in a font pdf.js made up itself for an annotation's or a form field's text is drawn as pdf.js draws it: one `fillText` of the run's text at its start, in the fill colour.
  - One known difference: text a Type 3 procedure shows with no `BT` of its own, which the PDF forbids, is placed where the first run to show that glyph in that text state ends, for every glyph that shows it; pdf.js places it at each showing glyph's own start, which would take a copy of the procedure per glyph.
- **What it still draws as nothing, and counts.** Text painted with a shading or a pattern, as `Shading` or `Tiling` once per run, and for a Type 3 run once per glyph whose procedure paints with it (stage 6). Text inside a group that needs a layer, or under a soft mask, is not drawn and counts only as that group or that soft mask; a translucent group around more than one glyph's fill or stroke, or around a Type 3 run, needs a layer (stage 6). A font pdf.js could not load is the note `FontFailed`, as in stage 4; pdf.js draws nothing for it either.
  - Invisible text, a glyph with an empty outline and a mode 7 run draw nothing and are not counted. Nor does a glyph under a singular matrix, where a canvas paints nothing. A glyph's stroke whose width is not finite is not drawn either: a canvas refuses that width, and pdf.js strokes at whatever width its canvas had before.
- **The console report.** The reading's line adds the glyph outlines it sent to the raster worker, with their size and the time taken: `140 new outlines (66 KB) in 0.2 ms`. A reading dropped before any of its jobs is drawn prints its line as it is dropped when it sent outlines, so every outline sent is counted once. Each job's line adds the glyphs it drew: `worker 66 ms (17046 instances, 5433 glyphs, 786 KB alphas)`.
- **The pixel check.** A page agrees with pdf.js's Canvas 2D opened with the same options, drawn with its text, at device pixel ratio 2, on the base and on the sharp canvas at 100% and 500%:
  - over the whole page, at most 0.5% of pixels have no neighbour within 48 levels, as in stage 4;
  - inside the boxes of the page's text, the difference blurred over one device pixel stays within 48 levels. That finds a missing glyph, a run 5% off in size, or a glyph one pixel out of place;
  - the ink inside those boxes is within 3% of Canvas 2D's. That finds a weight change of a fifth of a pixel at 100%.
  - On a page in a font with no outline, the comparison is with pdf.js's own `fillText` of the same font in the same browser: the ink within 3%, the mean difference over ink at most 3 levels, and at most 0.2% of ink pixels more than 32 levels off.
- **Never blank.** Stage 4's canvas rules are unchanged (§ Canvases). A job with text takes longer, so a stretched picture shows for longer; no frame shows a page's paths without their text.
- **Glyphs stay addressable.** A glyph is named by its text run's row and its place in the run, as in the page scene. Nothing merges runs or keeps a drawn glyph.

### The developer test list

As in § Stage 4: each open question has a fallback of the same mechanism, the PR builds none of them, and each result is recorded here. Stage 4's E2 and E13 are run again with text.

- **E2, with text.** The worker's job time in Safari on a dense page (ResNet, 1512.03385, p9: 5,433 glyphs) at its base and at 200%, 300% and 500%, and on the iPhone at 2× and 5×, read from the job line with its glyph count. In Node the slowest is 200%, at about 85 ms. Fallback: a smaller sharp area factor, which shortens the 200% job by its height.
- **E6** Glyph outlines in half floats at a large size. Where `Float16Array` exists pdf.js hands outlines over in half floats, an error of up to about 0.07 px for 10 pt text at 500% and about 1 px for a 160 pt glyph. Test: a heading of 24 pt or more at 500% on the Mac and at 5× on the iPhone, against the switch off. Canvas 2D under the same options draws the same half floats, so a difference between the two is a bug, not E6. Fallback: none is needed; a visible error is recorded as a known limit.
- **E7** A background worker's `OffscreenCanvas` draws `fillText` and `strokeText` and answers `measureText` with the system's fonts as the page does, in Safari on the Mac and the iPhone. Test: fixture `text` p1 (Helvetica and Calibri that are not embedded) and a page of body text in non-embedded Helvetica, against the switch off. Fallback, chosen once for every browser when the result is known: the main thread draws the same coverage with the same code, in slices, and posts it with each job, at about 100 to 200 ms of sliced main-thread work per sharp job on such a page and up to about 10 MB per job at 500%. If that proves too slow, such text is drawn as nothing and counted, as in stage 4.
- **E13, with text.** The GPU's time on ResNet p9 at 200% and 500%, 33,000 to 56,000 instances (the job line's GPU time). Fallback: a smaller sharp area factor.
- **E20** Text sharpness and weight against Safari's own Canvas 2D: a page of body text at 100% and 500% on the Mac at dpr 2 and on the iPhone at 3×, side by side, and a 6 to 8 pt footnote and a superscript at 100%. The strips' exact-area coverage was compared with Skia only. Fallback: a finer flattening tolerance for every fill, which costs about half as much worker time again (the 200% job about 125 ms in Node). No gamma or font smoothing is added, since Canvas 2D fills the same outline with none.
- Also: fixture `text` p3 and 2010.11929 p18 (Type 3 glyphs) against the switch off; select a line and double-click a word at 100% and 400% in body text and in a Type 3 run, a screenshot each; a page whose text clips an image; a paper in a font that is not embedded and that the system lacks, drawn in the system's sans-serif as with the switch off.

## Stage 6: paints and layers

With stage 4's open options, the WebGPU renderer draws shadings, patterns, groups that need a layer, soft masks, blend modes and transfer functions (§ The WebGPU renderer, *Paints and layers*).

- **What it draws**, as pdf.js's Canvas 2D does:
  - axial and radial shadings, as `sh` and as the paint of a fill, a stroke, text and an image mask, with pdf.js's stops and extends;
  - function-based and mesh shadings (types 1 and 4 to 7);
  - coloured and uncoloured tiling patterns, nested, and holding shadings and groups;
  - transparency groups at any alpha, isolated or not, knockout or not, gray, nested;
  - soft masks, alpha and luminosity, with a backdrop colour and a transfer function, on fills, strokes, images, text and groups;
  - the 16 blend modes, on every paint and on a group's composite;
  - transfer functions on colours, images, gradients and groups.
- **What it still draws as nothing, and counts.** A job's layer bytes and its 256 render passes are bounds (§ The WebGPU renderer, *Paints and layers*).
  - A layer takes at most half of the layer bytes still free in its job, at the largest of full, half, quarter and eighth resolution that keeps to that. So on a page of many layers the later ones are drawn softer before any is left out.
  - A layer that starts as a copy of its backdrop is never drawn smaller, since a copy is pixel for pixel, and may take all that is free.
  - What fits at no scale, and what would pass 256 passes, is drawn as nothing, and its row is counted as `GroupLayer`, `SoftMask`, `Tiling`, `Shading` or `Blend`. The rows a mask that cannot be drawn would mask are drawn as nothing too, since drawing them unmasked would show what the PDF hides. A knockout element whose blend does not fit draws nothing, its erase included.
  - Only synthetic pages reach these bounds: the stress pages (a grid of 1,600 blends whose boxes touch, at a scale that is not a whole number, needs a pass apiece, and so does each of 400 groups), and a page of nested soft masks, where three page-size masks and a page-size group that starts as a copy take all the layer bytes, so the mask inside that group fits at no scale.
  - Layer bytes add up over the job: a layer nothing reads any more gives none back.
- **Where stage 6 differs from pdf.js**, each measured against pdf.js's Canvas 2D in Node:
  - a layer drawn at a half, a quarter or an eighth is resampled bilinear: a full-page stress page of four nested groups at 500%, max 13 levels, no pixel over the mark;
  - a mesh is drawn at device resolution, where pdf.js draws it at 1.1 times, at most 3000 px, and resamples it: a one-pixel ring at its outline differs, 0.51% of the page at most;
  - a gradient pdf.js draws through a pattern canvas is computed per pixel: only the box's edge row differs;
  - a pattern is always sampled bilinear, where pdf.js follows the last image's smoothing: cells are drawn one texel a pixel, where the two agree;
  - a tiling cell larger than 3000 px is not capped, where pdf.js caps it: its layer covers only the painted box;
  - pdf.js's backdrop for a non-isolated group inside a knockout group is not copied: the group is drawn as one knockout element. No test file has one;
  - under a soft mask pdf.js clips an antialiased clip edge twice; the renderer clips it once, as the PDF says;
  - a transfer function maps a colour before it is drawn, as pdf.js does in Node; in a browser pdf.js maps the drawn pixels with an SVG filter, so antialiased edges can differ (E29);
  - a gray group is Rec. 709 luma, as pdf.js in Node; in a browser pdf.js uses `grayscale(1)` (E33);
  - one blended text run is one shape, its fills and then its strokes: where two of its glyphs cover the same pixel the ink is blended once, where pdf.js blends each glyph over the one before;
  - dodge, burn, hard light and the non-separable modes amplify stage 4's one-texel-row difference on an upscaled image;
  - a tiling cell is drawn at a whole number of texels per period, as in pdf.js, so its content is scaled by up to a texel per period differently on the stretched base and on the sharp canvas during a zoom;
  - an image mask in a Type 3 glyph shown in a pattern is filled with the pattern, as the PDF says; pdf.js fills it with the last plain colour set;
  - a stroke under a soft mask keeps its miter tips, which pdf.js cuts off at the box it composites: 0.1% of a test page;
  - a fill that lies inside one cell of a tiling pattern with a negative step is drawn, where pdf.js draws nothing;
  - an image mask filled with a mesh shading shows the mesh in place, where pdf.js lays the mesh out in the image's own pixels;
  - in a knockout group, a path filled and stroked at an alpha below 1, under a blend mode or a soft mask, takes its knockout shape from what its two paints drew together; pdf.js scales the shape by the smaller of the two alphas.
- **Where pdf.js departs from the PDF specification, the renderer draws pdf.js's picture**: a non-isolated group on a transparent canvas, knockout per paint operation with the drawn alpha as the shape, a soft mask's blend mode taken when the mask is set, pdf.js's luminosity rounding, the worker's mesh lattice and extend stops, and hidden content drawing nothing and masking nothing.
- **The console report.** A job with layers adds them to its line, inside the worker's figures: `worker 41 ms (212 instances, 0 glyphs, 18 KB alphas, 4 layers 21 MB, 1 reduced, 9 passes, 2 copies)`. `reduced` is printed only when a layer was drawn smaller. A job with no layers prints stage 5's line. A draw list the main thread cannot encode fails its job with `draw list:` and the rule it broke, before anything reaches the GPU.
- **The pixel check.** A page is compared with pdf.js's Canvas 2D in the same browser, opened with the same options, at device pixel ratio 2, on the base and on the sharp canvas at 100% and 500%:
  - over the whole page, at most 0.5% of pixels have no neighbour within 48 levels, as in stage 4; the one exception is the base of the mesh test page, at 0.55%, its outline ring;
  - the not-drawn line is empty on every page but the stress pages and the nested soft mask page;
  - four closer marks look inside the boxes of one kind of paint, two device pixels in from the box's edge:
    - a gradient: no channel is more than 3 levels off and the mean difference is at most 0.35 levels. That finds a stop 1% out of place, an extend left off, or the gradient one pixel off;
    - a blended fill: no channel is more than 8 levels off. That finds the nearest wrong mode;
    - a soft mask: at most 0.2% of pixels are more than 32 levels off. That finds a hard mask one pixel out of place;
    - a tiling pattern: at most 2% of pixels are more than 8 levels off. That finds a cell one pixel or one texel out of phase, or a period 1% off;
  - the check first breaks the reference in each of those four ways, and each must fail its mark.
- **Where Chromium's own drawing keeps a page from a closer mark**, the mark stays, the page is read by eye and the cause is recorded here. Each was traced to how the reference is drawn:
  - Chromium dithers a Canvas 2D gradient by one level: a smooth gradient is at most 1 level off, with a mean of 0.36 to 0.51 levels;
  - an antialiased edge inside a box, of a shape, a clip, a glyph or a stroke, differs as any edge does in stage 4: single pixels up to 113 levels off in a gradient's box and up to 103 in a blend's;
  - an image under a soft mask lands on a half-pixel tie that Chromium rounds its own way, as in stage 4: up to 1.2% of a mask's box;
  - a tiling cell with detail under two pixels. Skia resamples a pattern with its phase in steps, and draws a one-pixel line on a diagonal thinner than its area. The cells have the same size and the same period as the renderer's, and 2% to 77% of such a pattern's box is more than 8 levels off, at most 9% of its ink more than 32.
- **Never blank.** Stage 4's canvas rules are unchanged (§ Canvases). A job with layers is still one submit, so no frame shows a page without its groups, masks or patterns.
- **Rows stay addressable.** A layer is drawn for its row, and the rows inside it keep their ids. Nothing merges rows or keeps a drawn layer for later.

### The developer test list

As in § Stage 4: each open question has a fallback of the same mechanism, the PR builds none of them, and each result is recorded here. Stage 4's E2, E4, E12 and E13 are run again on the stage 6 pages.

- **E21** Safari draws a layer and samples it in a later pass of the same command buffer, with one submit: fixture `groups` pages 1 to 3 and a soft mask page against the switch off, on the Mac and the iPhone. Fallback: one command encoder per layer depth, all in one `submit`.
- **E22** A copy from the sharp canvas's current texture in the task that draws it, for a group at the top of a page that needs its backdrop: fixture `groups` pages 1 and 4 at 300%. Fallback: the sharp job draws its top frame into a layer, drawn onto the canvas once at the end, as a page that names a blend mode already is.
- **E23** The main thread's encode time per render pass: the stress page of 400 groups at 300% (the job line's main time and passes). On SwiftShader, 100 passes took 2.6 ms and 256 took 4.6 ms. Fallback: 128 or 64 passes a job.
- **E24** Layers in `bgra8unorm`, the canvas's format in Safari: blends and masks on the sharp canvas against the base at the same zoom. Fallback: the sharp job's layers in `rgba8unorm`, with its top frame in one more layer drawn onto the canvas once.
- **E25** Seams of a tiling cell repeated by the sampler on Apple GPUs: a pattern page at 100% to 500% in steps of 10%, a screenshot each. Fallback: the cells drawn into a layer the size of the pattern's visible box, sampled without repeat (E35).
- **E26** The iPhone's memory with layers: flick through the groups, soft mask and stress pages at 3×, and the page of four nested full-page groups at 5× (Web Inspector, Memory). Fallback: a layer factor of 2 or 1 on a phone.
- **E27** The GPU's time for a gradient of 841 stops over the whole sharp canvas at 500% (the job line's GPU time), on the Mac and the iPhone. Fallback: a 64-entry index into the stops, so the search starts near the right stop; the colours stay exact.
- **E28** The GPU's time of a job of many passes on Apple's tile-based GPUs: the chained-blend stress page at 300%. Fallback: fewer passes a job.
- **E29** A transfer function's antialiased edges against Safari's pdf.js, which maps them with an SVG filter: the transfer page at 100% and 500%. Fallback: none; a difference is recorded as known.
- **E30** Mesh triangles on Metal, no gap or doubled edge between them: the mesh pages at 100% to 500%. Fallback: the mesh layer drawn at twice the size and resampled.
- **E31** The 16 blend modes against Safari's own Canvas 2D, the switch off: the blend page at 100% and 300%, on the Mac and the iPhone. They were calibrated against Chromium's only. Fallback: none in the mechanism, whose formulas are the W3C spec's; a mode that differs is recorded as known, with its levels.
- **E32** Soft masks and knockout against Safari's pdf.js, which may take its canvas-filter branch where Node does not (a luminosity mask, an alpha mask's transfer function and knockout's shape scaling are then SVG filters): fixture `groups` pages 4 and 6 and the soft mask pages. Fallback: none in the mechanism; the mask table follows whichever branch Safari's pdf.js takes, recorded here.
- **E33** A gray group against Safari's pdf.js, whose `grayscale(1)` filter may work in another colour space than Rec. 709 luma: the gray group page. Fallback: the filter's coefficients in the comp's gray formula.
- **E34** Chromium on a hardware GPU (only SwiftShader was run): the whole local pixel check once on a Mac's Chromium. Fallback: none needed past a failed mark, which is fixed in the shader.
- **E35** The memory of E25's fallback on the densest tiling pages, should it be needed: pdftc_100k_1731 page 2 at 100%, 200% and 500% (computed about 0.7, 3.8 and 19 MB) and pdftc_100k_0138 (not computed). Fallback: the window cut to the visible area of the sharp canvas.
- **E36** One job with layers at a time on the iPhone: whether the sharp canvas waits visibly behind a base job's GPU work, during a zoom over a soft mask page (the job lines' times). Fallback: the base and the sharp canvas each keep their own last job, with a layer factor of 1.5 each.
- Also: the groups, blend, mask and pattern pages against the switch off in dark mode; the loss hook during a page of layers; a pinch over a pattern page, sharp within a moment after the fingers lift.

## Stage 7: the memory budget and the default

The WebGPU renderer draws every document the browser gives a device for, within a memory budget. The device check is gone (§ Recorded devices keeps its answers).

- **The default.** A document is drawn by WebGPU when the browser gives an adapter and a device, and by Canvas 2D otherwise (§ The fallback). Nothing else decides: no page, font, op or size.
  - An adapter that draws on the CPU (`isFallbackAdapter`, such as Chromium's SwiftShader) counts as none: Canvas 2D draws faster than WebGPU emulated in software. `?pdfRenderer=webgpu` takes it, which is how the local browser check runs.
- **The switch**, on the files page's URL, read once when a document opens:
  - `?pdfRenderer=canvas` has the document drawn by Canvas 2D, as in stage 1, and asks for no device. It is there to compare the two renderers, and for a reader a page looks wrong to.
  - `?pdfRenderer=webgpu` is the default with the console report (§ Stage 4: the WebGPU core) and the hooks `__pdfWebgpu.loseDevice()` and `__pdfWebgpu.dropOutlines()`. Without it the renderer prints nothing and installs nothing.
  - Any other value is no switch.
- **The device comes before the file.** A document waits for the adapter and the device, and only then opens the file.
  - With a device it opens with the WebGPU options and is drawn by WebGPU. Without one it opens exactly as in stage 1, so a browser without WebGPU never draws its glyphs as paths or goes without the system's fonts.
  - The wait is the browser's answer to `requestAdapter()` and to `requestDevice()`, each given 2 s at most; past that, or when either throws, the document opens as a Canvas 2D one. A browser without `navigator.gpu` does not wait. The two recorded devices answered in under 5 ms (§ Recorded devices).
  - The renderer's own module, the pipelines and the raster worker are loaded and made while the file opens. When they cannot be, the document is drawn by Canvas 2D with the WebGPU options, as after a loss.
- **One budget, in bytes, for what a document's pages hold** (`budget.ts`). A page reports what it holds: a 2D canvas at 4 bytes a device pixel, a WebGPU canvas at 12 (§ Safari), an image texture at its size with its mip chain.
  - **The total of a Canvas 2D document** is stage 1's: 3 caps on iOS and 4 elsewhere, which is 60 MiB on iOS, 80 on Android and 256 elsewhere.
  - **The total of a WebGPU document** adds the bound of its sharp canvases, one cap at 12 bytes a pixel: 120 MiB on iOS, 140 on Android and 448 elsewhere. The sharp canvases of the pages in view never pass that bound together (§ Canvases), so the rest of the total is what stage 1 had for its canvases, and here the bases and the image textures share it.
  - **The rule is stage 1's**: the pages furthest from the viewport give up what they hold first, a page above before one as far below, and a page in view keeps its own even over the total.
  - **It is applied twice.** Before a page's base is drawn, with what the page will hold out of view: its base, and the image textures it had when it was last read, a figure the viewer keeps for each page while its layers come and go. And after every call to draw a page, whether it drew or only read the page again, with what the pages hold then, since a reading's images and a sharp canvas are known only once they are there. A page that would itself be the one to go is not drawn, and waits for room.
  - A page read for the first time has no figure for its images yet. If they take the document past its total, the page is drawn once and gives up what it holds at once, when it is the furthest; from then on it waits.
  - **A page that gives up what it holds** gives up its base, its sharp canvas, its image textures and its scene in the raster worker, and pdf.js cleans the page up, as in stage 1.
  - **What the total does not count.** A job's layers, which live for that job and have their own bound (§ Paints and layers). The raster worker's scenes, which are those of the render window. The glyph outlines, which have the bound below. pdf.js's own memory, as in stage 1.
  - An image is made smaller only to fit the texture limit of 8192 px a side, so a page in view holds its images whatever they weigh.
- **Glyph outlines have a bound of their own**: 32 MiB of outline data posted to the raster worker (§ Threads).
  - When a reading's new outlines would pass it, the renderer has the worker forget every outline and every scene, forgets what it had sent, and that reading sends all of its own outlines. What shows stays on screen, and every other page reads again when it next draws.
  - It forgets only when that frees at least half: the outlines used by the pages that hold a reading, and by the one being read, are at most half of what would be held (`forgetsOutlines` in `raster/glyphs.ts`). So the pages that read again never meet the bound at once, and pages too heavy for it never drop each other's readings in turn. What the worker holds is then at most the bound, or twice what the pages being read use.
  - A paper in Latin script posts about 300 KB and one in CJK an estimated 5 to 7 MB, so neither meets the bound. A document that embeds a fresh subset of 1,000 CJK outlines on every page meets it about every 32 pages.
  - `__pdfWebgpu.dropOutlines()` does the same on purpose, and the console report says `outlines dropped`.
- **Layers still add up over a job** (§ Stage 6: paints and layers, *What it still draws as nothing*). Giving a finished layer's bytes back to its job is not built: every page of a paper in the corpus meets its mark without it.
- **The device check is removed**: the page `/pdf-probe`, its modules, its copy and its crawler rule. The one piece the renderer shared with it, the bound on a wait for the GPU, is `gpu/wait.ts`.

### The developer test list

Nothing of the renderer has run on Safari yet: stages 4 to 7 were checked on Chromium only, and the lists of stages 4 to 6 (E1 to E36) are still open. On Safari each is now run on the default path, and `?pdfRenderer=webgpu` adds the console report. Each question below has a fallback of the same mechanism; the PR builds none of them, and each result is recorded here.

- **E37** The WebGPU total on the iPhone, 120 MiB: flick through a long scanned paper at 3× and at fit width, and watch for the tab reloading. The job line's `held` is the figure the budget counts. Fallback: a smaller total on iOS.
- **E38** The wait for the device before the file opens, in Safari on the Mac and the iPhone: the device line's adapter and device times, against the 2 s each is given. Fallback: ask for the adapter when the files page mounts.
- **E39** Neighbouring pages kept drawn on the iPhone: at fit width, whether the page below is already drawn when it scrolls in, on a paper with full-page images. Fallback: a smaller sharp area factor on a phone, which leaves the neighbours more of the total.
- **E40** The outline bound on a CJK book of several hundred pages: whether `outlines dropped` appears, and the time the pages in view take to read again. Fallback: a larger bound.
- **E41** A page that looks wrong on Safari: the same page with `?pdfRenderer=canvas`, and the two screenshots. Fallback: the default goes back to Canvas 2D, one line in `usePdfDocument.ts`, until the page is fixed.
- Also: a browser with WebGPU switched off opens a document as stage 1 did, with no console line and no 404 for a font. The default path without the switch was checked locally only as far as a software adapter goes, which is to Canvas 2D: on a real GPU it differs from the switched path by the console report and the hooks alone.

## What is taken from where

| Problem | Taken from | How |
|---------|-----------|-----|
| Reading the file, fonts to outlines, the text layer, find | pdf.js | used as a library |
| Selecting across a text layer, and the text and link layers' CSS | pdf.js's `web/` viewer (`TextLayerBuilder`, `pdf_viewer.css`) | ported |
| A capped page canvas with a detail canvas, and a link's box on the page | pdf.js's `web/` viewer and display layer (`PDFPageView`, `AnnotationElement`) | the design, rewritten |
| When a sharp canvas is drawn again, and its cap | pdf.js's `web/` viewer (`PDFPageDetailView`, `OutputScale.capPixels`) | ported |
| The operator state, glyph placement, the line-width floor, and an image's placement, smoothing and pre-halving | pdf.js's `CanvasGraphics` (`src/display/canvas.js`) | ported |
| A glyph's fill, stroke and text clip, a glyph with no outline (its CSS font, its remeasuring), and a Type 3 glyph's state | pdf.js's `CanvasGraphics` (`showText`, `paintChar`, `showType3Text`, `endText`) | ported |
| The op codes and the affine helpers | pdf.js's `src/shared/util.js` (`OPS`, `Util`) | ported |
| Mesh shadings | pdf.js's `MESH_WGSL` | ported |
| The object model and the interface a renderer draws through | PDFium, hayro | the design, rewritten |
| Filling a path with antialiased coverage (sparse strips) | Vello (`vello_common`) | ported |
| Strokes, joins, caps and dashes | kurbo | ported |
| How shadings, patterns, groups, soft masks, knockout and transfer functions are drawn: their boxes, sizes, stops, order and compositing | pdf.js's `CanvasGraphics` and pattern helpers (`src/display/canvas.js`, `src/display/pattern_helper.js`) | ported |
| A gradient's parameter, and the blend-mode formulas | Vello (`vello_common`, `vello_gpu_shaders`, after the W3C Compositing and Blending spec) | ported |

- A ported file names its source, the source's licence, the revision it was ported from and what was changed in its header.
- `THIRD_PARTY_NOTICES` lists each of them, from the stage that adds the first.

## Licences

- The repository is MIT, and the viewer takes code under Apache-2.0, MIT or a BSD licence only.
- **The rule covers what a dependency ships beside its code**: a font or a data file the browser is served from a dependency is held to the same list as its code.
- Every source in § What is taken from where is one of those.
- **Left out of pdfjs-dist**, and so never served (§ Stage 1: the Canvas 2D viewer, *Files served beside the build*):
  - the Liberation fonts (`standard_fonts/LiberationSans-*.ttf`), GPL-2.0 with a font exception. pdf.js fetches one only as the last fallback for a Helvetica or Arial that is not embedded, and without it that text takes a system font;
  - the ICC profile (`iccs/`, CC0-1.0, not on the list), which only the WebAssembly colour management reads;
  - every `.wasm` file, qcms and QuickJS (MIT, but WebAssembly), since the viewer runs without WebAssembly and runs no PDF JavaScript.
- **Poppler is GPL and MuPDF is AGPL. No code is copied or adapted from either**, and neither is a dependency of the web app. The server runs Poppler as a separate program ([parsing.md](./parsing.md)), which copies nothing.
- **`THIRD_PARTY_NOTICES`**, at the repository root, carries the notice and licence of everything third-party the viewer ships:
  - pdfjs-dist (Apache-2.0), which also covers the files ported from pdf.js;
  - Adobe's CMaps (BSD-3-Clause style);
  - the Foxit fonts (PDFium, BSD-3-Clause);
  - OpenJPEG (BSD-2-Clause) and PDFium's JBIG2 decoder (BSD-3-Clause), with pdf.js's wrappers of the two (`LICENSE_PDFJS_OPENJPEG`, BSD-2-Clause; `LICENSE_PDFJS_JBIG2`, Apache-2.0).
- From stage 4 the notices also carry Vello and kurbo (Apache-2.0 OR MIT, taken under MIT), whose rasteriser and stroker `raster/` and `gpu/shaders.ts` port; from stage 6 Vello's gradient and blend-mode helpers too (`raster/gradient.ts`, `raster/compose.ts`). `gpu/mesh.ts` ports pdf.js's `MESH_WGSL`, under pdf.js's notice.
- **The licence check** is a vitest test in `apps/web` (`app/lib/`, node environment). It reads the installed tree of the viewer's libraries (§ Libraries) and fails on a licence outside the list.
  - A package that never reaches a browser is a named exception in the test, with its reason. `@napi-rs/canvas` is one: pdfjs-dist's optional canvas for Node, which pdf.js loads only under Node.
  - It also reads each `scene/`, `raster/` and `gpu/` file whose header says *Ported from*, and checks that the header names an allowed source, its licence, the revision, what was changed and its section of `THIRD_PARTY_NOTICES`.

## The WebGPU renderer

The design stages 4 to 7 build on the scene stage 3 makes. Nothing of it draws before stage 4. The developer switch, from stage 4, is `?pdfRenderer=webgpu` on the page's URL, read once when a document opens (§ Stage 4: the WebGPU core). Until stage 7 the renderer drew only under it (§ Stage 7: the memory budget and the default).

### Threads

From stage 4; the adapter's part from stage 3.

- **The main thread owns everything that touches pdf.js's display API or the GPU**: the one `PDFDocumentProxy`, as in stage 1, the adapter, the page scenes, the `GPUDevice`, every canvas and upload, and the frame's one submit.
- **pdf.js's own worker** parses the file and builds operator lists, as in stage 1.
- **One raster worker** turns a scene and a region into sparse strips and returns them as transferred buffers. It holds copies of the scenes of the pages in the render window, from stage 5 the document's glyph outlines, and nothing else.
  - It holds one job at a time: the viewer posts a job only once the worker has answered the one before, and the jobs waiting meanwhile are posted first in, first out. A job cancelled while it waits is never posted. A posted job is never interrupted, even when cancelled, and the reply of a cancelled job is dropped. A page's scene, its new glyph outlines and its drop are posted at once.
  - A job unanswered 8 s after it was posted means the raster worker has stopped (§ The fallback).
- **The adapter runs on the main thread, in slices of about 8 ms** that yield with a `MessageChannel` post, under pdf.js's own 15 ms render slice. A slice ends after the op that crosses 8 ms, and trimming the finished scene has a slice of its own when the walk used the whole of the last one. Sending the operator list to a worker would cost the main thread a structured clone of up to 16 ms for the largest list measured, in one task that cannot be cut; the walk can. Stage 3 measured the walk in Node with `pnpm scene:check`: up to about 30 ms a page of a paper, in slices of up to about 13 ms when one op runs long. Stage 4 measures it in the browser.
- **The scene copies pdf.js's buffers and never holds them**, since pdf.js caches a path's buffer per op.
- **Glyph outlines go to the raster worker once per document.** pdf.js sends an outline once per document, into `commonObjs`, while the first page that shows it is read, and keeps it there.
  - Just before a page's scene is posted, the renderer posts that page's outlines it has not posted before, in one message with its buffers transferred, so the worker has them before the scene.
  - The worker keeps them until it is terminated, with the document or at a switch to Canvas 2D, or until their bound is met (below). A device loss keeps them. A message the worker cannot read stops it, which switches the document to Canvas 2D (§ The fallback), so a lost outline never leaves text undrawn unnoticed.
  - pdf.js's own buffers are not touched, so after a switch Canvas 2D reads them as it always does. The viewer never calls `pdfDocument.cleanup()`, which would empty `commonObjs`.
  - About 300 KB are posted for a paper in Latin script, an estimated 5 to 7 MB for one in CJK. From stage 7, a reading whose new outlines would take what was posted past 32 MiB has the worker forget every outline and every scene, when that frees at least half, and the renderer what it sent, in the task that then posts that reading's own outlines and its scene. Every other page reads again when it next draws, and sends the outlines it shows (§ Stage 7: the memory budget and the default).
  - Its starting figures, measured in Node 24 with the worker's own store for a document that embeds a fresh subset on every page: the store holds outlines as 32-bit floats, about twice what pdf.js keeps in `commonObjs` in half floats, and grows by doubling, so it holds up to twice what it uses, and the old copy too while it grows. That copy is one step of the worker's, ahead of the reading's jobs. 300 pages of 140 new Latin outlines (120 entries each): 19 MB used, 32 MB held, the worst add 8 ms. 300 pages of 1,000 new CJK outlines (about 1 KB each, as a CJK paper's are): 298 MB used, 512 MB held, the process at 736 MB, and the worst add 208 ms, a doubling.
- **Images** are pdf.js's `ImageBitmap` or `VideoFrame` objects in `page.objs`, which `page.cleanup()` closes. They are uploaded as soon as the scene is built, and the reading cleans the page up once the GPU has run the uploads. Their object ids change on every reading.
  - A page released before its reading has had the page whole from pdf.js is not cleaned up: pdf.js would run that cleanup as the operator list lands and empty `page.objs` under the page's next reading, which shares the list. The page's objects stay until that next reading cleans up, or until the document closes.

### The page scene

From stage 3.

- **One structure-of-arrays table per page**, built once per reading from `getOperatorList({ intent: "display" })`.
- **Its rows** are the page's objects in paint order, as a pre-order tree: `Path`, `Text` (a glyph run), `Image`, `ImageMask` and `Shading`, and the containers `Form`, `Group`, `SoftMask`, `Annotation` and `OptionalContent`. The `Type3Glyph` and `TilingCell` containers come after the page tree, outside it, and a glyph or a pattern refers to them by row.
- **Its columns**: `kind`, `flags`, `parent`, `end`, `bbox`, `clip`, `xform`, `fill`, `stroke`, `style`, `comp`, `d0`, `d1`, `op`, the index of the op the row came from, and `fontSize`, a `Text` row's font size as pdf.js's `setFont` leaves it (the `Tf` size, made positive; 0 for other rows). The run's matrix already holds the size, folded into the text matrix and the CTM, but a glyph with no outline needs it apart: pdf.js sets the canvas font to that size held between 16 and 100 px (§ Text).
- **Its pools**, interned where values repeat: `xforms`, `pathData` (pdf.js's path encoding, copied), `clips` with `clipRows`, `paints`, `styles` with `dashes`, `comps`, `transfers`, `glyphs`, `fonts`, `images`, `shadings`, `tilings`, `ocProps` and `strings`, with `notes` for content not drawn and `opCounts` for the ops the list had.
- **Page space** is `page.getViewport({ scale: 1 })`'s: PDF points, y down, `/Rotate` applied. Boxes, hit testing and the stage 3 grid use it. The scene keeps that viewport's transform (`view.transform`): a pattern a Type 3 procedure sets is placed against it, or against the CTM of the form its text is in, while the text's own pattern keeps the base it was set against.
- **A Type 3 glyph is adapted once**, out of the tree, and pdf.js runs its procedure in the state of each text that shows it. So what the procedure does not set comes from that `Text` row when it is drawn: its fill and stroke paints, the stroke fields it leaves alone (`styles.inherit`), the alpha it leaves alone (`comps.inherit`; a `d0` procedure sets both, since pdf.js starts it at full alpha; a group whose inherited alpha is not 1 is a layer pdf.js composites at that alpha once, its content starting at full alpha), and the base transform a pattern it sets is placed against. A procedure that shows text is the exception: the text state it runs in (font and size, `Tz`, `Tc`, `Tw`, `TL`, `Ts`, the render mode) and the line width place that text, give it its mode and width, so it is adapted once per such state it is shown in, and its glyphs name that copy.
- **A stroked text run's line width is in em units**, as pdf.js strokes glyphs: the line width over the text matrix's scale and the font size.
- **A remeasured run's box covers pdf.js's centring.** pdf.js draws a glyph of a font it remeasures (one with no outlines) moved along the line to centre it in its PDF width, when the system font draws it narrower: by up to half that width, depending on the width measured as it is drawn. So the box is widened by half the glyph's width along the line. A glyph the system font draws wider pdf.js squeezes into its width wherever text is antialiased, as in a browser.
- **A text clip lists its runs** (`clipRows`): the runs shown in modes 4 to 7 between one `beginText` and its `endText`, and no run in another mode. Its box, which later rows' boxes are cut to, is the hull of its runs' outlines, empty for runs with no outline (they clip everything). A run inside optional content makes it the whole plane: whether that content is shown is read after the scene is made, and hidden it adds nothing to the clip, as pdf.js pushes no glyph there.
- **A Type 3 glyph's box is where pdf.js paints it.** That is the hull of what its procedure draws: strokes at the line width it sets, forms through their matrix and cut by their bbox, a shading and any text it shows cut by the clip, and images pdf.js could decode. With `d1` it is the glyph box: pdf.js records that box for the glyph and clips the procedure to it. A shading or text under no clip makes the box unbounded.
- **Where pdf.js's Canvas 2D departs from the PDF, the scene follows the PDF.** Two cases are known:
  - pdf.js keeps an even-odd fill's rule pending until a fill is drawn (`pendingEOFill`), so an `f*` it skips, outside the clip or in hidden optional content, makes the next `f`, `B` or `b` even-odd. The scene fills that one nonzero, and stage 4's pixel comparison expects the difference where such a path overlaps itself.
  - pdf.js skips a hidden form's `save` and `restore` but not the `cm` ops inside it, so a `cm` the form's content leaves unbalanced moves what follows the form. The scene keeps the form's own state, as the PDF does. The scene check reports such a page as a mismatch.
- **Every kind, pool and flag stages 4 to 7 read is there from stage 3**, so the layout does not change as stages add drawing. The exceptions are the alpha a Type 3 procedure leaves alone (`comps.inherit`) and a `Text` row's font size (`fontSize`), which stage 5 adds as scene version 2, and whether pdf.js's group carries a soft mask (`Flag.HasSoftMask`, on `Group` and `SoftMask` rows) and a tiling pattern's own matrix (`TilingRecord.matrix`), which stage 6 adds as scene version 3. The ids are § Room for editing's.

### Canvases

From stage 4.

- **Every page in the render window has a base**: a 2D canvas of at most 2 MP on desktop and 1 MP on a phone.
  - The GPU draws the whole page into a texture the renderer owns, reads it back with `copyTextureToBuffer` and `mapAsync` in the task that drew it, and writes it with `putImageData` (§ Safari).
  - It is drawn when the page enters the render window and again when its backing changes, except that a base capped at both the old and the new zoom is kept and stretched by CSS, as pdf.js does with `onlyCssZoom`. A device loss keeps every base on screen.
- **A visible page whose base is below the device's resolution also has one sharp canvas**, a WebGPU canvas at device resolution, or as near it as its share of the cap allows. It is stage 1's rule for a detail canvas.
  - Its part of the page is the visible part plus a margin, in whole device pixels (`sharp.ts`), bounded by pdf.js's cap at half its default area factor, and the cap is shared between the visible pages by their visible pixels.
  - It is drawn again by pdf.js's detail-view rules once a scroll or a zoom has settled for 150 ms: the visible part has left the part it drew, the scale changed, or the margin has gone lopsided. Across or down, a part that passes the visible part by under 3 of its pixels has no margin to go lopsided, so a part just drawn for a view always serves that view.
  - Its sides are rounded down to steps of 256 device pixels, never below the visible part, so it never holds more than its share and most redraws keep its size. A redraw resizes, moves and draws it in one task. A page that is no longer visible gives it up once the pane settles.
- **During a pinch** both are stretched with CSS, as in stage 1.

### Text

From stage 5.

- **A glyph with an outline is a path.** pdf.js's outline is filled, stroked or added to the text clip by the same strips as any path, under the glyph's own transform at its exact position, as pdf.js fills it under `disableFontFace`.
  - There is no glyph atlas and no cache of drawn glyphs: every glyph is drawn where it is, at every zoom, one way.
  - An atlas was measured and left out. On the densest page, the path route's worker job is at most about 85 ms in Node; an atlas would have saved at most about 70 ms of that, nothing at 500%, where hayro's 128 px cutoff sends body text to paths anyway; and the atlas built gave more GPU instances and moved glyphs by up to half a pixel.
- **The outlines are the document's** (§ Threads). A scene's glyph names its outline by its font and its character.
- **A glyph with no outline** is drawn by the raster worker with `fillText` or `strokeText` on an `OffscreenCanvas`, in pdf.js's own CSS font string (its family escaped as a CSS string, which pdf.js does not do: a font name with a quote in it would make the string one the canvas ignores), at the glyph's own device transform, with pdf.js's remeasuring and its centring of a rotated vertical glyph. Its coverage is read back and becomes strips like a path's. The run's box already covers the remeasuring (§ The page scene).
  - The canvas font size is pdf.js's own: the run's font size (`fontSize`, § The page scene) held between pdf.js's 16 and 100 px, and the glyph scaled from that size to its device size, as pdf.js scales it. A browser draws a glyph at a canvas font size scaled to the device differently from the same glyph at its device size, by whole levels at its edges, so the size is the PDF's and not the device's.
- **Render modes and clips follow pdf.js.** A text clip is one nonzero fill of all the glyphs added to it, and takes effect at the end of its text object; a text object that added no glyph sets no clip. A glyph's stroke takes the fill's alpha, as pdf.js strokes text.
- **A Type 3 glyph** is drawn from its `Type3Glyph` rows in the state of the text that shows it (§ The page scene), its clips cut by that text's clip.
- **Nothing new reaches the GPU**: no texture, paint type or pipeline that a path does not use.

### Paints and layers

From stage 6.

- **A draw list is a stream of commands.** *Frame* starts a render pass on the target or on a layer, an offscreen texture exactly its box. *Draw* draws a range of strip instances into it. *Copy* copies a box of one frame into another. *Mesh* draws pdf.js's triangles. The raster worker writes the stream and the main thread encodes it as it comes, in one command encoder and one submit per job, as in stage 4.
- **One mechanism.** A group that needs a layer, a soft mask's group, a tiling cell, a mesh or function-based shading, an image mask filled with a pattern, what paints twice under a mask, and the page itself when it names a blend mode are each a layer. A later Draw reads a layer in one of three ways:
  - as an image paint: unsampled at a whole-pixel offset, resampled when the layer was drawn smaller, repeated for a tiling cell;
  - as a soft mask, its value multiplied into the coverage;
  - as a backdrop: a blend mode, a knockout group and a group that starts as its parent's pixels read a copy of the frame under them.
- **Passes in walk order.** The worker writes each frame's Draws when something reads that frame or when it closes, so a layer is always drawn before the pass that reads it. A blend copies its own box into its frame's one backdrop layer and joins the pass under way when its box touches no Draw pending there; one that does touch must read that Draw's pixels, so the pass ends first.
- **Layers are in the target's format**, `rgba8unorm` on the base and the canvas's format on the sharp canvas, premultiplied, 8 bits a channel: a copy needs one format at both ends.
- **Layers live for one job.** They are made as the stream names them and destroyed once the GPU has run the job, with no pool. A job's layers hold at most four times its target's bytes, three for its groups, masks and patterns and one for the page layer of a page that names a blend mode: 151 MB for the 4096×2304 sharp canvas and 82 MB for a 1536×3328 phone's, a third more than the canvas's own three surfaces (§ Safari). A layer takes at most half of what is still free, drawn at a half, a quarter or an eighth of its resolution to keep to that (§ Stage 6). Only one job with layers is on the GPU at a time, so the device holds at most one job's layers.
- **Gradients are a paint**, computed per pixel from pdf.js's own stops, as Canvas 2D evaluates the gradient pdf.js gives it. There is no gradient texture and no lookup table.
- **Blend modes** are Vello's formulas, the W3C spec's, computed in the fragment shader against the backdrop copy. Every other Draw blends with the GPU's fixed function, as in stage 4.
- **A knockout group** erases and restores each element's shape, the shape being the paint's own alpha, then draws the element, as pdf.js does per paint operation.
- **A page that names a blend mode is drawn on clear paper.** As pdf.js does, such a page is drawn into a transparent layer the size of the target, annotations included, and that layer is put over white as the job's last Draw. So a blend at the top of the page finds nothing under it, where on white paper Screen would give white. A page with no blend mode is drawn straight onto its white target.
- **What paints twice is composited once.** pdf.js puts a paint operator's whole output through the soft mask in force once, and takes it as one knockout element. So a path that is both filled and stroked, a text run whose glyphs are, and an `sh` of a two-circle radial gradient are drawn plain into a layer of their own under a soft mask, and under a blend mode inside a knockout group, and that layer is drawn once with the mask and the mode. A run that is only filled or only stroked needs no layer: it is one shape.
- **A radial gradient between two circles, neither inside the other, is two gradients**, as pdf.js draws it. As a fill's pattern on pdf.js's pattern-canvas path, the two go into one layer at full opacity, which is then one paint at the fill's alpha.
- **The sharp canvas is configured with `COPY_SRC`**, so a group at the top of a page that needs its backdrop copies it from the canvas, in the task that draws it (§ Safari).
- **pdf.js's own `MESH_WGSL` draws a mesh**, at device resolution into a layer over the painted part of its bounds, and cut to those bounds. pdf.js's Canvas 2D draws a mesh on the CPU; the triangles are the same.

### The op coverage table

From stage 3.

- **`scene/coverage.ts` is the one list.** Each of pdf.js's op codes is handled, with the stage that draws it (4 to 6); ignored, as pdf.js's Canvas 2D ignores it; or never emitted by `getOperatorList()`, and counted as unexpected if it shows up.
- **A feature the renderer does not draw yet is drawn as nothing** and counted in the developer report. No op sends a page to Canvas 2D.

## The fallback

- The renderer is chosen once, when a document opens, for the whole document: WebGPU when the browser gives a device, Canvas 2D otherwise or under `?pdfRenderer=canvas` (§ Stage 7: the memory budget and the default).
- From stage 4, Canvas 2D draws the whole document when:
  - the browser has no WebGPU, gives no adapter or device within 2 s each, or gives only an adapter that draws on the CPU. Safari has WebGPU from macOS 26 and iOS 26 on. The file is opened only once that is known, so such a document opens as a Canvas 2D document does;
  - or the pipelines or the raster worker cannot be made while the file opens;
  - or the device is lost and a new one cannot be had, or lost a second time, or the raster worker stops.
- A lost device keeps every base canvas on screen and asks once for a new device. One that comes back reads every page again and draws its sharp canvas; a base that still fits is kept. When none comes, or the raster worker stops, the whole document switches to Canvas 2D on the same open document, each page keeping its base until Canvas 2D has drawn its own.
- A GPU wait the renderer depends on (a base's read-back, the end of a page's uploads, the pipelines' error scope) that answers nothing within 8 s counts as a loss, since some browsers' lost devices answer nothing at all: the renderer destroys the device and the rule above runs. After a loss, a new adapter that draws on the CPU counts as none, as when the document opened.
- A failed sharp redraw keeps the base, and is not tried again while the part it was for would still serve the view by § Canvases' redraw rules: a zoom, a change of `devicePixelRatio`, a scroll that leaves that part or makes its margin lopsided, or the page's next reading tries it again. A failed base is the page's failure, with its Retry.
- A page is never drawn half by each renderer, and no font, op or size sends a page to Canvas 2D. A feature the renderer does not draw yet is drawn as nothing and counted in the developer report.

## Safari

Safari 27.2 is WebKit 625.2.8. These rules come from that source and from WebKit's bug tracker. The device check asked the first three of a real device, and § Recorded devices holds its answers; no check exercised the rest.

- **A canvas the reader sees is never read through a 2D canvas or made into a bitmap.** In Safari 27.2 `drawImage`, `toDataURL`, `toBlob` and `createImageBitmap` of a WebGPU canvas leave it showing a buffer nothing was drawn to, which is black, until the canvas is drawn again. A Mac and an iPhone on Safari 27.2 both show it: the canvas the check reads this way is black afterwards, and a second read gives opaque black. Chromium reads an empty frame from a canvas whose frame has been shown. A thumbnail or a print is drawn into a texture the renderer owns.
- **Pixels are read from the GPU**, with `copyTextureToBuffer` and `mapAsync`.
  - A canvas read this way is configured with `COPY_SRC`.
  - Its current texture is copied in the task that drew it. A copy made later reads nothing and raises no error.
  - `bgra8unorm` bytes come blue first.
- **A worker shows a page on a canvas the page handed it** with `transferControlToOffscreen()`. Both recorded devices draw it right.
- **A worker's `transferToImageBitmap()` frame is not what a page is shown from.** WebKit 625 copies the surface without waiting for the drawing to be scheduled. Both recorded devices hand back the frame drawn, in each of the three ways the check tries, yet the same Mac has read a wrong color from one.
- **No multisampling.** Safari 27.2 loses the device with it, transient attachments or not (WebKit bug 329089).
- **A lost device may leave the page with no adapter** until it is reloaded (WebKit bug 331190). That is the second case of § The fallback.
- **A texture view lives for the pass that uses it.** On iOS 27.2 a view that is kept makes the GPU process's memory grow without bound (WebKit bug 329399).
- **A WebGPU canvas costs three surfaces of its full size**, about 12 bytes for each device pixel. The memory budget counts them at that, and a page out of view gives its canvas up (§ Stage 7: the memory budget and the default).
- **A frame is few command buffers, all submitted.** A thousand command buffers made and never submitted lose the device.

## Room for editing

The page scene is what an editor would change, so it is kept and never thrown away after drawing.

- **Objects are retained.** The renderer draws from the page scene, never straight from pdf.js's operator list.
- **Each object has a stable id**, the same on every reading of the same file, so that a change can name its object. An object's id is its page and its row in the page scene, valid under the scene's stamp: the document's fingerprint, the pdf.js version, the annotation mode and the open options. An image's pdf.js object id changes on every reading and is never part of an id.
- **Each object has its bounding box** in page coordinates, which hit testing and partial redraw read.
- **Each object has an active flag.** An object switched off is skipped by the renderer and stays in the scene.
- **Clips are shared chains**, named by id, so that changing one object does not disturb the clip of the next.
- **Writing a PDF back is no part of the viewer.** pdf.js does not write files; an editor brings its own writer.

## Libraries

- `@webgpu/types` (BSD-3-Clause), a development dependency at one exact version: the WebGPU types TypeScript's own library lacks. Types only, nothing of it ships.
- `pdfjs-dist` 6.5.438 (Apache-2.0) from stage 1, at that exact version.
  - Its optional dependency `@napi-rs/canvas` (MIT) is a canvas for pdf.js under Node. The browser build never loads it, and nothing of it ships. The developer scripts of § Stage 3: the scene check draw with it.
  - Besides the bundled code, its worker, its CMaps, its Foxit fonts and its two no-WebAssembly image decoders are served beside the build (§ Stage 1: the Canvas 2D viewer, *Files served beside the build*).

## Testing

[testing.md](./testing.md) § Frontend holds the commands and the rule for what is unit tested.

- The stage 1 viewer's pure parts are framework-free modules with vitest tests (§ Stage 1: the Canvas 2D viewer, *The code*). No test imports `pdfjs-dist`, or fetches or reads a PDF.
- What the stage 1 viewer does in a browser is checked by hand on the owner's Mac and iPhone, with § Stage 1: the Canvas 2D viewer, *The device test list*.
- The licence check runs with the unit tests (§ Licences).
- The adapter, the page scene and every pure part of the renderer are framework-free modules with vitest tests.
- The stage 4 rasteriser is tested against an exact reference on generated shapes, and its pictures of the stored fixtures are compared with stored hashes made by `pnpm raster:hashes`. The CPU compositor that makes them rounds once per layer, as the GPU blends.
- From stage 5 each stored fixture also carries the glyph outlines its page shows, as pdf.js sent them for the document, so the rasteriser draws its text in vitest and the stored hashes cover it. A glyph with no outline is drawn there, in place of the worker's canvas, by a painter that fills the glyph's measured box: the hashes cover where it is drawn and how it is clipped, not the system font's shape, which § Stage 5's developer test list checks.
- From stage 6 the CPU compositor follows the draw list's commands as the GPU does, rounding once per store, so the stored hashes cover groups, soft masks, blend modes, transfer functions, patterns and shadings. Every fixture page's command stream is also checked by the same rule the main thread applies before encoding it.
- The WebGPU path itself is checked by hand with § Stage 4's, § Stage 5's and § Stage 6's developer test lists.
- The adapter is tested on stored operator lists (`app/lib/pdf/scene/fixtures/*.oplist.json`).
  - The script `scripts/capture-oplists.ts` (`pnpm fixtures:oplists`) captures them with pdf.js in Node 24 or later, from PDFs that `scripts/pdf-fixtures/` writes by hand. It refuses an older Node: pdf.js hands glyph outlines over as half floats where the runtime has them, as Node 24 and the browsers do, and the stored glyph boxes come from those values.
  - Each stored list carries pdf.js's own Canvas 2D boxes and text content, so the tests compare the scene with pdf.js without importing it (§ Stage 3: the scene check).
  - The script is a developer tool, not a test. Fixtures are captured again after a pdf.js upgrade.
- `pnpm scene:check` runs the same comparison on any PDF on disk. It is a developer tool too, not a test.
- The renderer's pictures are compared with stored hashes of its own earlier output, per test file. They are not compared pixel for pixel with Poppler's renders: two correct renderers differ at every antialiased edge.
- What needs a GPU is checked by hand on real devices, Safari on a Mac and on an iPhone first.

## Recorded devices

Before the renderer was built, a page at `/pdf-probe` ran a fixed set of WebGPU checks in the browser that opened it, so that the renderer's design was checked on real phones and laptops first. Stage 7 removed it. It asked: whether there is WebGPU, an adapter and a device, and in how long; whether `Float16Array` exists; whether a texture reads back the colour it was cleared to; whether one device draws five canvases in one task; what `drawImage` reads from a WebGPU canvas; what a worker's device draws, and what the page reads from a worker's frame handed over as a bitmap, three ways; whether a worker draws a canvas the page handed it; and whether a new device draws again after a loss without a reload.

What it answered on the devices the renderer is designed for:

| Device | Browser | Checks passed | Largest texture | Notes |
|--------|---------|---------------|-----------------|-------|
| Mac, Apple GPU, 8 cores, a 2× screen | Safari 27.2 | 11 of 11 | 16384 | Adapter and device in under 1 ms, the worker's device and first read in 3 ms, recovery from a lost device in 2 ms |
| iPhone, Apple GPU, 4 cores reported, a 3× screen | Safari 27.2 | 11 of 11 | 16384 | Adapter in under 1 ms, device in 4 ms, the worker's device and first read in 1 ms, recovery from a lost device in 437 ms |

On both:

- **The screen matches the dots** on every canvas but the one read through a 2D canvas. That one reads its color in the task that drew it, reads opaque black once the frame has been shown, and is black on the screen (§ Safari).
- **A worker's frame comes back in the color drawn** from all three ways of making a bitmap, and the canvas a worker draws shows its color.
- **The canvas format is `bgra8unorm`.**
- **The limits**: 2048 texture array layers, 11 bind groups, 44 sampled textures per shader stage, 8 color attachments and 12 vertex buffers. The largest buffer, and the largest storage and uniform buffer bindings, are 2147483644 bytes on the Mac and 1073741824 on the iPhone.
- **Among the features**: `float16-renderable`, `shader-f16`, `bgra8unorm-storage`, `texture-formats-tier1`, `texture-formats-tier2` and `timestamp-query`.
