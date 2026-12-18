# Web (Nuxt control plane)

The web app configures, issues and observes. On `/files` it is also where a person parses a document by hand, without a terminal. It runs no parsing and implements no upload endpoint: the browser posts the file straight to FastAPI's control plane, and the same `jobs.intake` sequence `/v1/parse` runs takes it from there ([api.md](./api.md) § Why the web upload is a control-plane route). The Nuxt server never handles a document.

The web app also *renders* a finished result, because reading what came back is observation, not a second data plane.

## Stack

- Nuxt (latest stable) + TypeScript + `@nuxtjs/i18n` (en, zh-TW; en is the source catalog), pnpm.
- No UI framework and no CSS framework: hand-rolled primitives over the design tokens in `app/assets/css/main.css`, styled in each SFC's own scoped block. There is no Tailwind, no utility layer, and no second component library.
- The one exception to scoped styles is the Agent section's shared classes in `app/assets/css/agents.css`:
  - `.agents-label`, a section's label in the field label's treatment;
  - `.agents-note`, the muted line under it;
  - `.agents-controls`, a row of same-height controls that wraps, and `.agents-model`, the model's place in it;
  - `.agents-fact` and `.agents-fact-value`, a fact drawn as a field: its label, then the value where a control would be.
  - The file is global beside `main.css` and `markdown.css` (`nuxt.config.ts` `css`), and the classes are prefixed so they collide with no component's scoped class (the settings dialog's nav has its own `.section-label`).
- Two libraries do one job each:
  - KaTeX typesets math.
  - TipTap 3 (headless, over ProseMirror) is the in-place editor (§ Editing). It brings no styles or components, and draws with the same `md-*` classes as the renderer (`app/assets/css/markdown.css`).
- The PDF viewer's libraries are listed in their own doc ([pdf-viewer.md](./pdf-viewer.md) § Libraries).

## Pages

The sidebar lists one screen, Files: it is the work. A file is read on Files; an API or connector parse is read through the data plane that made it ([api.md](./api.md)).

Everything you configure once — the agent, API keys, the MCP connector, usage, theme and language, the account — lives in the **settings dialog** behind the account menu (§ The account menu), one section each, so the nav never fills with things you open twice a month.

The one exception is the operator console (`/admin`, [admin.md](./admin.md)): an operator's own pages, which the sidebar lists in place of Files while one of them is open — they are a place an operator works in, not a setting.

| Page | Rendering | Content |
|------|-----------|---------|
| `/` | **redirects** (302) by the visitor's language (§ Search engines, *The locale in the URL*) | Nothing is served at the bare root, nor at any other path without a locale: the visitor is sent to the same path under `/en` or `/zh-TW` |
| `/en`, `/zh-TW` — the sign-in page | **prerendered, public** (hreflang, each locale under its prefix) — the SEO surface: meta tags, OG, the site's structured data (§ Search engines) | The hero, the sign-in card, what the product does and one line on money (§ The sign-in page) |
| `/pricing` | **prerendered, public** (`/en` + `/zh-TW`) | The plans, from `GET /api/billing/catalog` read when the page opens, and how credits work (§ The pricing page) |
| `/terms`, `/privacy`, `/refund` | **prerendered, public** (`/en` + `/zh-TW`) | The three policy pages (§ The policy pages) |
| `/rates` | **prerendered, public** (`/en` + `/zh-TW`) | The rates page, which the Usage section links to in place of a rates table of its own (§ The rates page) |
| a missing page | **server-rendered, public** | Nuxt's error page (`app/error.vue`) in the public shell: the public bar, then a large title — *Page not found* for a 404, *Something went wrong* for anything else — one line under it and *Back to Ema Paper* to the sign-in page, over the public footer. The answer keeps the error's own status, so a missing page is a 404 to a crawler too |
| `/files` | client-side, authed | The file library (§ The Files screen, § Files) |
| `?settings=<section>` | client-side, authed | **The settings dialog**, over whichever screen the account menu was opened from (§ The settings dialog) |
| `?settings=keys` API keys | client-side, authed | A section of the settings dialog: **Create key** at the title's right, the active keys table with the one-time reveal above it, the REST `curl` example under it. Plaintext key shown once |
| `?settings=mcp` MCP Connector | client-side, authed | A section of the settings dialog: the MCP endpoint URL with Copy and the three numbered steps that connect it — OAuth, no key to paste. The third says what Claude can then do: parse files and file them into a folder of Files, read the library and save a document's text and notes, every byte over short-lived tickets, never through MCP; and put Files in order — folders, moves, renames, copies, the Trash — never deleting for good ([mcp.md](./mcp.md)) |
| `?settings=usage` Usage | client-side, authed | A section of the settings dialog: the plan, the usage limits, the extra credits, the rates and the sandbox (§ The Usage section) |
| `?settings=agent` Agent | client-side, authed | A section of the settings dialog: one tab per agent of the registry, the selected agent's settings below (§ The Agent section) |
| `/admin`, `/admin/users`, `/admin/codes`, `/admin/jobs`, `/admin/usage`, `/admin/groups`, `/admin/audit`, `/admin/settings` | client-side, authed (`ssr: false` in `routeRules`, both locales) — kept off crawlers (§ Search engines) | **The operator console** ([admin.md](./admin.md) § Pages), for the accounts the operator gives a permission (§ The account menu; § The operator console below) |

### The sign-in page

- **One centered column**, the way Apple introduces a product, in this order:
  1. the public bar (the mark and name, *Pricing*);
  2. the app icon;
  3. the hero line as a large bold title — *Read papers as clean text, with an Agent beside you.*;
  4. the body line under it: a PDF or a scan becomes text to read, translate and ask about, with notes beside it and an Agent that sees the pages, searches the web and works in the reader's files;
  5. the sign-in card: a white rounded card (`--radius-card`, `--shadow-pane`) holding *Sign in*, the lede, the Google button with its official mark and prescribed colors, below it *Continue with Apple* (*透過 Apple 繼續*) while `GET /api/site` says `apple_sign_in` (Apple's black button in light mode and white in dark, its mark, the same size as Google's, a link to `/api/auth/apple/login?locale=` as Google's is), and in dev builds the dev sign-in row;
  6. **what it does, in six** (below);
  7. last, **one line on money** (below);
  8. the public footer (`PublicFooter`: the copyright, links to `/pricing`, `/rates`, `/terms`, `/privacy` and `/refund`, and the locale links).
- **What it does, in six**: a two-column grid (one column on a phone) of a glyph on an accent-tinted square, a bold short title and one sentence each, in the order a reader meets them:
  1. clean text from every page (columns, tables, formulas, scans, figures kept in place);
  2. translation under each paragraph (`/translate`);
  3. an Agent that reads the pages and the web (a sentence, a section or the whole paper; web and paper search, links read, files saved into the library; code in a sandbox on Pro);
  4. notes beside the paper (excerpts and section links that jump back, an answer dragged in);
  5. every file kept (any kind, folders, the Trash, a revision to undo for every change);
  6. Claude's MCP connector and the REST API (PDFs and images in, markdown with figure coordinates out).
- **One line on money**: *Free to start*, credits every month with the model included and no key or card to bring, Pro adding the sandbox, more credits and storage and top-up packs, with *See plans* to `/pricing`.
- **No number is typed on the page.** Every figure — credits, storage, prices, the models — lives in the catalog the pricing page reads ([billing.md](./billing.md)). The features say what the product does, not what a plan holds, save that the sandbox is Pro's ([billing.md](./billing.md) § Plans).
- **A signed-in visitor is redirected** to `/files`, or to the destination the pricing page kept for the tab, taken once. This is how the OAuth callback's redirect to `WEB_URL/<locale>` lands in the app ([auth.md](./auth.md) § 1). The first item in the sidebar is where the app opens, and the brand mark goes there too.

### The pricing page

The plans, from `GET /api/billing/catalog` read when the page opens ([billing.md](./billing.md) § Kano Pay).

- **The public bar** (§ Design system): the mark, the page's name (*Pricing* here, marked current), *Sign in*. A signed-in reader sees *Back to Files* in place of *Sign in*, on every public page that names itself: the session is read once the page loads (`GET /api/me`).
- **The hero line**, centered and large (a flat credit per page, the model included).
- **Two rounded plan cards** side by side, stacking on a phone:
  - **Free**, from the catalog's `free` — its credits per month, its storage, its parses at once, whether it has the sandbox, files kept, the REST API and the MCP connector — with *Start free* (the sign-in page).
  - One card per plan on sale, with Pay's price and cycle as the catalog gives them, its credits, storage, parses at once, sandbox, the REST API and the MCP connector — and, when the catalog sells a pack (`packs`), that credits can be topped up without waiting for the next period — with *Upgrade*.
- **For a signed-in reader the cards follow their plan** (`plan` from `GET /api/me`):
  - The card of the plan they are on says *Current plan* in place of its action. The paid one adds *Manage*, the Usage section (`/files?settings=usage`).
  - *Upgrade* on a paid card starts Pay's checkout for that plan in this tab (`POST /api/billing/checkout`, the return landing on `/files?settings=billing`, which opens the Usage section, as that section's own *Upgrade*). Its refusal is said under the card.
  - A reader on a paid plan sees no *Upgrade* on another, plan changes being the portal's.
- **For a signed-out visitor** *Upgrade* is the Usage section (`/files?settings=usage`). They are sent to sign in by the authed pages' middleware and land in it after, since the pricing page keeps the destination for the tab (`sessionStorage`, `keepAfterSignIn` in `app/lib/settings.ts`) and the sign-in page's signed-in redirect takes it once — a path on this origin only.
- **While the catalog is loading** the plan cards and the rates table are skeletons: no rate, not even the parse's, is assumed before the API answers it.
- **With `available: false`** the Free card stands alone over one muted line saying paid plans are not on sale yet.
- **No price is ever typed into the page.**
- **Top-up credits** (*加購點數*), under the cards when the catalog sells a pack: one paper card, with no button, since the checkout starts where the reader is signed in ([billing.md](./billing.md) § Top-up packs).
  - *Pro only*, the first pack's credits and Pay's price as the catalog gives them, *one payment*.
  - Three lines: valid `valid_days` from the purchase and not reset with the period; spent only once the plan's credits are; refunded within 14 days while untouched.
  - Under them one muted line: a Pro reader buys it in the Usage section or when the credits run out.
- **How credits work**: the parse rate (`rates.parse_per_page` per page; a retry charged as its parse, only once it succeeds; a re-convert charged as a new parse) and a table of the offered chat models with their credits per 1K input, cache read, cache write and output tokens (`rates.chat`). The chat row of the *How credits work* table links to the rates page (`/rates`, § The rates page).
- **Then the short answers**, the pack's question asked only while a pack is on sale:
  - credits do not carry over, and Pro can top up, a pack usable the moment it is paid;
  - whether a pack expires (its validity, `valid_days`, from the purchase; spent after the plan's credits; refunded within 14 days while untouched);
  - a failed parse costs nothing;
  - the models are the operator's;
  - payment and cancellation go through the portal, the subscription running to the end of its period, a pack's remaining credits usable until they expire.
- **The footer** is the sign-in page's public footer.
- **A signed-in visitor is not redirected**: the page is readable from anywhere.

### The policy pages

`/terms`, `/privacy` and `/refund` are the three policy pages Dodo's site review needs ([billing.md](./billing.md) § Kano Pay, *Refunds*).

- **One component** (`LegalDocument`) under the public bar — the mark, the page's name, *Sign in* — and over the public footer.
- **A 720px reading column**: the large title, the date the text last changed, a lede, then numbered sections of a heading and a paragraph or two.
- **Every word is from the i18n catalog.**
- **Terms**, in sections:
  - the service;
  - the account;
  - the user's content: theirs; processed only to serve them, never to train a model; kept as long as the account, save an item in the Trash, deleted 30 days after it was trashed, and a parse result no file names, deleted 30 days after the parse finishes; earlier revisions, a deleted item's included, kept until the account is deleted;
  - plans and credits;
  - cancellation and refunds;
  - availability;
  - liability;
  - changes.
- **Privacy**, in sections:
  - **What is collected**: the Google account's id, email, name and picture; the uploads, results, notes, conversations and workspace; token counts and credits per call; the subscription's state from Pay; one session cookie, request logs without prompts or completions.
  - **What for.**
  - **Who receives it**: the model providers behind the operator's Kano Proxy, Dodo Payments through Kano Pay, Google for sign-in — no sale, no ads.
  - **Who inside the service sees what**, a paragraph of its own at the end of *Who receives it* ([admin.md](./admin.md) § What an operator sees):
    - the operator and the people the operator gives the console to see account and billing details — the address and name, the plan, credits and storage, the parses' file names, pages, status and usage — never the documents, notes or conversations;
    - what they change in the console is recorded with who made the change and the IP address it came from, ids and amounts, never content;
    - those records stay after an account is deleted — without its address or name, with the IP addresses of the changes it made.
  - **How long**:
    - as long as the account;
    - an item in the Trash: deleted 30 days after it was trashed;
    - a parse result that is not a file in Files — the REST API's, the connector's: deleted 30 days after the parse finishes;
    - an API parse's source file: deleted when its job ends; a library document's original is kept;
    - earlier revisions of a document's text, a deleted item's included: kept until the account is deleted;
    - the account: deleted by its reader in Settings → Account, at once, and gone from the backups as they rotate out, about a week later;
    - the support address for questions.
  - **Cookies.**
  - **Security.**
  - **The user's rights.**
  - **Changes to this policy.**
- **Refund**:
  - Dodo is the merchant of record.
  - A first subscription is refunded in full on request within 14 days of the purchase, and so is a top-up pack none of whose credits were spent.
  - A renewal is not, nor a pack once any of it was; cancelling in the portal before it is the way, the plan running to the end of its period.
  - A failed parse costs nothing, and an outage is credited or refunded pro rata on request.
  - How to ask, and where the money goes.
  - Changes to this policy.
- **The support address and the operator's name** are the deployment's (`GET /api/site`, [deployment.md](./deployment.md)), read when the page opens. The contact line and the operator line are printed only when the API gives them: nothing is typed into the page.

### The rates page

- **The public bar**, then a 720px reading column of:
  1. the title *Rates*;
  2. a lede: a parse costs a flat number of credits per page, the model included, and a turn its tokens;
  3. the *How credits work* table the pricing page has: a parsed page, a retry, a re-convert, a turn, and — on a deployment whose `rates.web_search_per_call` is not null — a web search by the agent, its credits per call;
  4. the chat models' table of credits per 1K input, cache read, cache write and output tokens;
  5. one line under the tables: a turn's credits are shown under its answer.
- **Every number is from `GET /api/billing/catalog`'s `rates`**, read when the page opens, skeletons until it answers. When `rates.chat` is empty, the chat models' table says *No chat model is offered on this deployment*.
- **Linked from** the Usage section's rates line and the pricing page's chat row.
- **A signed-in visitor is not redirected.**

### The Files screen

- **The file library** (§ Files).
- **A toolbar row**: the *Files · Trash* segmented control at the left; at the right a glass capsule of *New document*, *New folder* and *Refresh* — and, past a thin separator, the Agent toggle (§ The Files page's Agent card) — then the accent *Upload…* button, its glyph alone with the name as its tooltip. On Trash, *Empty Trash* takes the place of the capsule and *Upload…*.
- **Under the toolbar**, the open folder's breadcrumb as the screen's large title with its item count beside it, over the list: subfolders then documents, or on Trash what was moved there.
  - While more than one row is selected, the count reads *3 of 12 selected* (*已選取 3 個，共 12 個項目*).
- **A click selects a row** and a double click opens it (a tap, on touch). Every action is also in the context menu and on Finder's keys (§ Files).

### The settings dialog

Not a screen but a `UiModal` over whichever screen the account menu was opened from. The screen stays behind the scrim, so closing the dialog (its X, Escape, the scrim, Back) is just closing it.

- **Over that screen's own dialogs too**, when they mount after it: a reload of `/files?doc=3&settings=general` opens the viewer behind it, not over it. This is because its `UiModal` is `above`: a dialog that is not inside it and mounts later is put under it on the page — the order that decides which dialog is on top for the eye, for Escape and for Tab — and takes no focus there.
- **The query is the link.** Which section is open is the route's `?settings=<section>` query on that screen (`SettingsDialog`, rendered by the layout). The account menu pushes `?settings=general`; the dialog's own navigation replaces the query. So the query is the link to a section (`/files?settings=usage`).
- **An unknown section** opens *general*.
- **`billing` is a second name for *usage*** (`settingsSectionOf`): Kano Pay's checkout and portal return to `/files?settings=billing`.
- **Layout**: a `lg` dialog, `tall` and `flush`, laid out as the system's own settings window:
  - the modal header (*Settings*, the round close button);
  - a 236px section list on `--rail` at the left — each section a row with its glyph white on a small rounded square of the section's own colour, the open one filled with `--fill` and a weight step up;
  - the section's content on `--paper` at the right, which scrolls on its own: the bold title, then the section's grouped lists.
- **Grouped lists.** Every row of *General* and *Account* is one `SettingsRow` — label and one-line description at the left, the control at the right — inside a `SettingsGroup`: the rows of one subject in one rounded box on `--paper-sunken` (`--radius-lg`), hairlines between them, an optional heading above the box, as the system's grouped lists draw it. The rows of *Usage* are drawn the same way.
- **Keys over the dialog.** Dialogs open over the dialog — a confirmation, the prompt dialog — own Escape and Tab while they are up, and the *What the agent receives* drawer owns Escape while it is up. `UiModal` answers Escape only when it is the topmost overlay (the last `[aria-modal="true"]`, `[role="menu"]` or `[data-escape-owner]` in document order), and Tab only when it is the last `[aria-modal="true"]`.
- **Narrow windows.** Below 900px the section list becomes one horizontal, scrollable row of tabs above the content. Below 640px the dialog is the bottom sheet every dialog is.
- **Seven sections** (`SETTINGS_SECTIONS`):
  - **general**:
    - *Theme*, a three-way segmented control *System · Light · Dark* kept in `localStorage` (`sightread.theme`) and applied as `data-theme` on `<html>` (§ Design system, *Theme*);
    - *Language*, the current locale as a native select whose change navigates with `switchLocalePath`;
    - then the *Reader* group: *Body margins*, a segmented *None · Narrow · Standard · Wide · Widest* shared with the result viewer (§ Result viewer, *Body margins*).
  - **preferences** (*偏好設定*): one group, *PDFs and images* (*PDF 與圖片*), of two rows:
    - **Convert on upload** (*上傳時自動轉換成文件*): a switch, off by default — the parse agent's `auto_convert` (`PUT /api/agents/parse/settings`, [agents.md](./agents.md)). On, an uploaded PDF or image is converted on arrival. Off, it is kept as it is and converted when the reader asks for Markdown in its viewer or from its menu (§ Files). The Files page's size check follows the switch at once (`auto_convert` in `GET /api/me`, § Files).
    - **Open on** (*預設檢視*): a segmented *Original · Markdown*, the reader's `default_view` (`PUT /api/me/preferences`, [api.md](./api.md)) — which view a converted PDF or image opens on the first time it is read (§ Result viewer, *Original and Markdown*), Markdown unless changed.
    - The line under the group says a document remembers the view it was last read in, so the default only decides the first time, and that every other kind of file is kept as it is and never converted.
  - **account**: the avatar, the name and the address signed in, **Sign out**, and **Delete account** (§ Deleting the account).
  - **usage**, **agent**, **keys**, **mcp**: the four rows of the table above (§ The Usage section, § The Agent section).

### The Usage section

Named *Usage* because what a reader opens it for is how much is left. `?settings=billing` (Kano Pay's return, `/files?settings=billing`) opens this section, as `?settings=usage` does. Laid out as Claude's own usage page, from the contract of [billing.md](./billing.md).

- **Reads**: `GET /api/billing` for the plan, the period and the rates; `GET /api/sandbox` for the workspace and the sandbox. Both are read when the section opens, again after a checkout or the portal sends the reader back (the return lands on `/files?settings=billing`), and on the section's refresh.
- **Five groups**: Plan, Usage limits, Extra credits, Rates, Sandbox.
- **Every figure is the API's**: the section never names a price or a plan the API did not.
- **Errors are the group's** (`UiBanner`).

**Plan**:

- The plan's name (*Free*, or the plan id as the catalog names it) and one line of what it gives (credits per period, storage, parses at once, sandbox or not).
- At the right:
  - **Upgrade** when `checkout_available` and the reader is on Free: it posts `POST /api/billing/checkout` for the first plan on sale and sends the browser to Pay's `{url}` in the same tab;
  - **Manage subscription** when a `subscription` stands: it posts `POST /api/billing/portal` and sends the browser to Pay's portal, where the payment method, the invoices and cancelling live — one link, the portal being Pay's, not three actions of ours.
- Said under the plan line:
  - a lapsed subscription (`status` not `active` or `trialing`);
  - `cancel_at_period_end`, with the period's end;
  - with Pay unconfigured or unreachable (`checkout_available` false and no subscription), that plans are not on sale yet;
  - with `pay_reachable: false`, that the subscription shown may be behind.
- **Redeemed or granted days** ([billing.md](./billing.md) § Redeem codes, § Operator grants, § Periods *Granted days*) are said under the plan too, from `plan_grant` and `period.source`, in words that fit a code's days and an operator's grant alike, since the bank holds both:
  - on a granted period (`source: grant`): *{plan} from redeemed or granted days: runs to {date}, then Free*, and, when more wait (`days_banked`), how many days follow;
  - under a paid subscription with days banked: that they wait in the bank until it ends.
- **Subscribe.** A reader on redeemed days sees **Subscribe** where Free sees *Upgrade*: the same checkout, offered whenever the current period is not a subscription's (`period.source`, so a lapsed subscriber keeps it) and `checkout_available`. There is no portal without a `subscription` row, there being no Pay subscription to manage.
- **The foot's last line** is always *Have a code? Redeem a code* (*有兌換碼？輸入兌換碼*), Free or paid, which opens the redeem dialog.

**The redeem dialog** (`RedeemDialog`):

- One field, *Code*, typed as printed: the dialog uppercases it; the server drops case, spaces and hyphens.
- One muted line on what a code gives: credits join the extra credits; days of a plan wait in the bank and are spent only on days no subscription pays for.
- *Cancel* and **Redeem** (`POST /api/billing/redeem`).
- A refusal is worded under the field in the reader's language from the error's type (`code_invalid`, `code_expired`, `code_exhausted`, `code_redeemed`, `code_plan_conflict`, a 429), never the backend's sentence (`app/lib/redeem.ts`).
- A success turns the dialog into a receipt, with **Done**: a check, and one of
  - *+500 credits*, with the day they expire and that the plan's credits are spent first;
  - *+30 days of pro*, with *In effect now, until {date}* and how many more days follow;
  - under a paid subscription, that the days wait in the bank.
- On the success the section re-reads (the balance, the plan and the shell's figures); **Done** closes the dialog.

**Usage limits** — one row per limit, as Claude draws its own: the limit's name with one muted line under it at the left, a rounded bar in the middle (`UsageBar`), *N% used* at the right.

- **Credits**: `spent / granted` of the period. The line under it: *Resets* `period.end` (the day in the reader's locale) and *R of G left*. An overdrawn period reads 100 % and 0 left, never a negative balance.
- **Storage**: the workspace's `bytes / quota_bytes` (the plan's storage, [billing.md](./billing.md) § Plans). The line under it: *U of Q*. A second line says what the used part is made of — *Files F · Trash T · Revisions R* (`files_bytes`, `trash_bytes`, `history_bytes`, the documents' revisions; a part holding nothing is left out) — so a Usage that reads more than the files listed says where the rest is ([workspace.md](./workspace.md) § Quota).
- Under the rows, *Last updated* with the time of the last read, and a refresh button.

**Extra credits** (*額外點數*) — laid out as Claude's own extra-usage section:

- **Shown** on a paid plan's period (`plan.id` not `free`), packs or none, and for any reader holding a pack (a Free reader who redeemed credits).
- **The heading**, with the balance the active packs hold together at its right (`packs.remaining`, *N credits left*).
- **One muted line under it**: the plan's credits are spent first and the pack expiring first next; and, while the catalog lists a pack, what a pack is, its credits and validity. The catalog (`GET /api/billing/catalog`'s `packs`) is read when the group appears on a paid plan, on sale or not: with Pay's checkout closed the catalog still lists it.
- **The packs**: a table of the **three newest** (`packs.items`, newest first), with columns:
  - the pack: a dot lit while the pack still gives credits, the day it came over the day it expires — *Bought {date}* for a top-up pack, *Redeemed {date}* for a code's, *Added {date}* for a grant's;
  - *Item*: *Top-up pack*, *Redeem code* for `source: code`, or *Granted credits* for `source: grant`, an operator's grant from the console ([billing.md](./billing.md) § Operator grants);
  - *Granted*, *Spent* and *Left* (in words for a refunded or expired one, *Refunded* or *Expired*).
- **More packs**: when there are more, a *See all N packs* button under the table opens the **packs dialog** — the same table of every pack, scrolling inside the dialog, under the count and the balance and over the line on receipts and refunds. So the group never grows with the purchases.
- **None yet**: a paid reader who never bought or redeemed one sees one row, *No top-up yet*, saying each is listed here with its expiry once bought or redeemed.
- **The foot**: the line that receipts and invoices are in the customer portal and an untouched pack is refunded within 14 days at the support address, and at its right:
  - **Top up** (*加購點數*) when `pack_checkout_available`, which opens the top-up dialog, not a checkout;
  - without `pack_checkout_available`, on a paid plan, the line that top-ups are not on sale yet. A Free reader's foot has no such line, Free not buying packs ([billing.md](./billing.md) § Top-up packs).

**The top-up dialog** — the first pack on sale as the catalog gives it:

- its credits large, with Pay's price beside them, and *one payment, valid* the pack's validity (`valid_days`) *from the purchase*;
- three lines on the rules: spent once the plan's credits are, the pack expiring first next; what is left when a pack expires is gone, packs not resetting with the period; an untouched pack is refunded within 14 days;
- that payment happens on Pay's page and comes back here;
- *Cancel* and **Go to payment**, which posts `POST /api/billing/packs/checkout` for that pack and sends the browser to Pay's `{url}` in the same tab.
- With no pack on sale the dialog says so and offers only *Cancel*.

**Rates** — one line only: a parse costs `rates.parse_per_page` per page and a turn its tokens, ending in a link to the rates page (`/rates`, § The rates page), where the chat models' table is. The section shows no table.

**Sandbox**:

- On a plan that gives one (`granted` not false) and a deployment with a runner (`state` not `unavailable`): its state as a dot and a word, when it was last used, *Stop* (unless it is stopped) and *Reset*.
- *Reset* asks first: it clears installed packages and shell state, never documents, notes or history ([sandbox.md](./sandbox.md)).
- On a plan without one: one line saying the chat agent works without it.

**Payment refusals** are worded in the reader's language from the error's type, never the backend's sentence — here, in the top-up dialog, on the pricing page and in the account's deletion alike (`useApiError`, `app/lib/billing.ts`):

- a 503 `pay_unavailable` reads as Pay being unreachable, and the row stays as it was;
- a 409 `checkout_unavailable`, as checkout not being open now;
- a 409 `portal_unavailable`, as Pay holding no subscription of the account's to manage — a plan written by hand ([billing.md](./billing.md) § Kano Pay, *Portal*);
- a 409 `plan_required`, as packs being for paid plans.

A Free reader who was sent back from a checkout sees the plan the webhook or the refresh wrote, which may still be Free for a moment — hence the refresh.

### The Agent section

**The tabs.** The section opens on a horizontal tab row of the registry's agents (`GET /api/agents`: *Parse* and *Chat*). The `check` agent is no tab: its settings are *Parse*'s **Format check** section. Below the tabs is the **selected agent only**: its name as the heading, `input → output` beside it.

**What the panel holds**, top to bottom:

- One row of controls, which wraps on a narrow window:
  - **Model** (for *Parse* a fact, for *Chat* a dropdown, below);
  - for *Chat*, **Effort**: a dropdown of the five levels, labelled through the catalog (`agents.effort.*`, the enum value kept as the option's value), default `medium`, saved on change;
  - for *Parse*, then **Prompt** (below).
- For *Chat*, one line under the row (the cache line): a change of effort, prompt, instructions or memory rebuilds the next turn's cache. It is a summary: which changes of memory do, and that a save or a pin does not, is [chat.md](./chat.md) § Prompt caching.
- For *Chat*, after the cache line, a switch: **Compact idle conversations** (`idle_compact`, on by default, saved on change and put back when the save fails), with one line saying that a long conversation is summarized before its cache expires or as it nears its window so the next message does not re-read the whole history ([chat.md](./chat.md) § Compaction).
- For *Parse*, then the **Failed pages** and **Format check** sections (below).
- For *Chat*, then:
  - the **Instructions** and **Memory** sections (below), with **Memory file** under them;
  - a read-only **Tools** row: the tools a turn of the reader's declares, as mono chips (`GET /api/agents`' `tools`, in their order: `bash` only when the plan grants a shell and the deployment runs a sandbox, the web tools only where the deployment offers them, `convert_file` only with a parse model; [chat.md](./chat.md) § Tools);
  - the **Skills** and **Subagents** tables (below).
- The sandbox's state is in the Usage section, not here.

**Model**:

- For *Parse*: the deployment's parse model (the entry's `settings.model`, [billing.md](./billing.md) § Models and the operator's upstream) as a mono value under the label, not a control. Under it, one mono line names the coordinate convention the pipeline applies to it (the entry's `bbox`, [parsing.md](./parsing.md) § Coordinate conventions), shown on hover or focus.
- For *Chat*: a dropdown of the offered models (`GET /api/agents/chat/models`: the live catalog's priced models, each shown by its catalog name and id), loaded when the panel opens.
  - There is no reload control: opening the panel again reloads it.
  - Saved on change.
  - The current choice is the entry's `settings.model` (the reader's pick), or the list's first while it is `null`. A stored model the list does not carry is still shown as the current choice.

**Prompt**:

- A button, the height of the dropdowns beside it, saying the prompt's state — *Default* or *Edited* — with an edit glyph. It opens the **prompt dialog**.
- The prompt dialog is titled *Prompt · <agent>*, with the same state beside the title. It holds:
  - the agent's prompt as a monospace textarea that opens on the saved `prompt`, or on `default_prompt` when there is none, and takes edits in place;
  - the agent's `prompt_tokens` as chips above it that insert at the cursor (`{page}`, `{bbox_format}`, `{bbox_instructions}` for *Parse*; `{document_path}`, `{page_count}`, `{bbox_format}`, `{parse_model}`, `{network}` for *Chat*);
  - a live `n / max` count against `limits.prompt_max_chars` from `GET /api/me` under it, red past the cap;
  - a footer of **Restore default** at the left — disabled while the text is the default — which puts the default back into the textarea, then Cancel and Save.
- Save is disabled while nothing changed, the text is empty or over the cap. It writes `prompt`, `null` when the text is the default ([agents.md](./agents.md) § Per-agent settings).

**Failed pages** (*Parse* only):

- The deployment's fallback model (the entry's `settings.fallback_model`, mono), or one line saying this deployment has none.
- A switch, *Retry blocked pages on it automatically*, off by default and disabled while there is no fallback ([parsing.md](./parsing.md) § Fallback model).
- One line under them: the fallback is also the first choice when failed pages are retried.

**Format check** (*Parse* only, the `check` agent's settings, [parsing.md](./parsing.md) § Format check):

- Its label, with the switch **Check automatically after converting** (`auto_check`, on by default, saved on change and put back when the save fails) at the label's right.
- Under the label, one line: once every page has converted, the document's paragraphs are joined across pages and its markup fixed without changing its text, and a document whose check fails does not open.
- A row of the check's model as a mono fact (the `check` entry's `settings.model`: `CHECK_MODEL`, or the parse model) and **Effort** (the chat agent's five levels, saved on change).
- **Instructions for the check**, in the notes' in-place editor, capped and scrolling inside as the chat agent's box is, with a `n / max` count against `limits.instructions_max_chars`, and *Cancel* and *Save* as the chat agent's instructions have them.
- Last, the disclosure **Advanced: replace the whole system prompt** over the `check` agent's **Prompt** button and dialog, closed unless the prompt is not the default.

**Instructions** (*Chat* only, [chat.md](./chat.md) § Instructions) — the panel's first section under the controls, labelled *Instructions for the agent*:

- One line saying they are added after the default prompt in every conversation, and what they are for (background, how to answer, translation habits).
- The instructions themselves in a hairline box, as an **in-place markdown editor**: the notes' editor (§ Editing), so a heading or a list reads as what it means and is typed with the same shortcuts — never a textarea of source.
  - It opens on the saved `instructions`, empty with a placeholder when there are none.
  - It is as tall as its text up to `min(20rem, 50vh)`, past which it scrolls inside, so long instructions never push the languages and Save down the page.
- Under it, at the left, the text button **What the agent receives**; at the right, a live `n / max` count against `limits.instructions_max_chars`, red past the cap.
- Two dropdowns, **Answer language** and **Translate into**: each *Follow the interface language* (`null`) or one of a fixed list of languages named through the catalog (`agents.languages.*`, the tag as the option's value). A stored tag outside the list is still shown as the current choice.
- One line saying a saved change applies from the next turn, beside **Cancel** and **Save**.
  - Both are disabled until the editor or a dropdown differs from what is saved. Save is also disabled while the instructions' text was changed and its count is past the cap.
  - Save writes the two languages and — only when their text changed — the instructions, in one `PUT` (empty instructions are `null`). So stored instructions longer than the cap never block a language change: the count shows red and Save stays enabled for the languages.
  - Cancel puts the saved values back.
- Under them, the disclosure **Advanced: replace the whole system prompt** (a chevron button with `aria-expanded`), closed unless the prompt is not the default. Inside, a neutral note — a replaced prompt sends none of the default's tool notes, document-format rules or safety rules, which the reader then answers for — beside the **Prompt** button and its dialog as above. For *Chat* the button lives only there.

**What the agent receives** — a drawer over the panel's right edge (320px, the dialog shadow, a close button):

- Escape closes it from anywhere on the page, unless a dialog or a menu is open, which takes the Escape. Focus returns to the button.
- It shows `GET /api/agents/chat/context` as a numbered list, in the order a turn sends it:
  1. the prompt (*Default prompt* or *Your prompt*);
  2. *Your instructions*;
  3. *Skills catalogue (n)* — n the skills the agent may load on its own (`model_invocable`); the subagents the block also lists are in its text, not its label;
  4. *AGENTS.md* — the root file alone, since no document is open here ([chat.md](./chat.md) § AGENTS.md);
  5. *Memory file*;
  6. *Memory index (n)*, or *paused*;
  7. *Each message's context* (the turn block);
  8. *This document's facts*.
- Each row, the facts row included, shows its size in characters and opens, as a disclosure, onto its text in monospace.
- A part that is not sent is not listed.
- No document is open in the Agent section, so the facts row lists the facts by name, each filled per document, and the prompt shows its tokens.
- While it is open, the drawer reloads whenever the settings, the memories, the skills or the subagents change, so it never shows what a save just replaced.

**Memory** (*Chat* only, [chat.md](./chat.md) § Memory) — the next section, labelled *Memory*:

- The switch **Let the agent remember on its own** (`memory_auto`, a `role="switch"` button, saved on change and put back when the save fails), at the label's right.
- One line saying the agent keeps the reader's preferences, terms and corrections for later conversations, and that each can be changed or deleted.
- From `GET /api/memories`: a row of filter chips — *All*, *Terms*, *Preferences*, *About you*, *Documents*, each with its count (pressed toggles, one at a time) — and a search field filtering by text.
- One row per memory, sorted by kind, then pinned first, then most recently changed (`updated_at`):
  - the kind, as a small tag on the rail surface;
  - the text — its inline markdown and `$…$` math rendered, as in the thread's memory card (§ The agent panel) — with a pin glyph before it when pinned;
  - under it, in muted text: the scope (*All documents* or *Only in “<document>”*), the date it last changed (`updated_at`) and, while that conversation exists, *from “<conversation>”*, ending *· Always loaded* when pinned;
  - three icon-only actions: **Pin** (a pressed toggle, saved on click); **Edit** (the row becomes a text field with the kind and the scope as dropdowns, Save and Cancel; Enter saves, Escape cancels); **Delete** (behind a `ConfirmDialog` naming the memory).
- A list that is empty, or a filter or search that matches nothing, says so in one muted line.
- Under the list, two muted lines: `/translate` reads the terms and never changes memory; deleting a conversation keeps what was saved from it, and memory is a reference for the agent, not a guarantee.
- Last:
  - **Pause memory** (secondary; **Resume memory** while paused, `memory_paused`). Paused, a status line under the description says the memories are kept but not used, and the list dims.
  - **Clear all memories** (a danger text button, behind a `ConfirmDialog`).

**Memory file** ([chat.md](./chat.md) § Memory, *The memory file*), under them:

- One line saying `memory.md` is the notes the agent keeps across conversations, that the agent writes it on its own, and that a save here reaches new conversations and compacted ones.
- The file's text in a monospace textarea (`GET /api/agents/chat/memory-file`, read with the section).
- A live `n / max` count of the trimmed text in code points, as the server counts it, against the file's `max_chars` (from `GET /api/agents/chat/memory-file`), red past the cap.
- **Cancel** and **Save** as the instructions have them (`PUT`). A save refused while a turn runs says so in a line under the textarea.

**Skills** and **Subagents** (*Chat* only) — two tables, each under its label with a ghost *New skill* / *New subagent* at the label's right (`GET /api/skills`, `GET /api/subagents`, [chat.md](./chat.md) § Skills, § Subagents):

- **A skill row**: its mono name — a built-in's followed by *Built-in* in muted text — its description, two checkboxes **/ command** and **Auto** (`user_invocable`, `model_invocable`, saved on change, each with an `aria-label` naming the skill) and an icon-only edit, always visible.
- **A subagent row**: name (with *Built-in*), description, model (mono, or *Follows the conversation* when null), its tools' count with *read-only* or *can edit* (`writes`), edit.
- **No row has a delete**: deleting is the edit dialog's.
- **The skill dialog** — *Skill · <name>*, with *Built-in* or *Custom* and *· Edited* beside it — holds:
  - name (read-only on a built-in; a name that breaks the rule is an error line under it), argument hint, when to use;
  - the two switches (*Can be run as /name*, *The agent may use it on its own*);
  - the body, as a monospace textarea with a `$ARGUMENTS` chip that inserts at the cursor and a count against `limits.prompt_max_chars`;
  - its footer's left action: **Restore default** on a built-in (disabled while every field is the default; it refills the fields, Save writes them), and **Delete skill** on one of the reader's own — danger, behind a `ConfirmDialog` that takes the dialog's place rather than opening over it, since two stacked modals would both answer Escape and Tab.
- **The subagent dialog** is the same shape:
  - name;
  - model (a dropdown of *Follows the conversation* plus the chat agent's catalog);
  - when to use;
  - a switch *Can change files* (`writes`);
  - tools: a checkbox chip per tool — `view_page`, `view_figure`, the editor, marked *view only* while the switch is off, and `bash`, which needs the switch and is unchecked when it is turned off;
  - prompt;
  - **Restore default** or **Delete subagent**.
- *New* opens the same dialog empty, as the reader's own.

**No explanatory copy** anywhere on the screen beyond that: labels, states and errors only. The cache line, the lines under *Instructions*, *Memory*, *Failed pages* and *Format check*, and the advanced note each state a consequence the reader cannot see from the controls (where the text goes, when it applies, what replacing the prompt gives up, what memory is not) — which is why they are there, and why there are no others.

**No upstream to choose.** There are no upstreams to choose and no keys to paste: the operator's Kano Proxy is the only one ([billing.md](./billing.md) § Models and the operator's upstream).

**The components**:

- The selected agent's panel is `app/components/AgentPanel.vue`: the row of controls and the cache line.
- Its sections are in `app/components/agents/`:
  - `PromptField.vue` — the **Prompt** button, which opens the prompt dialog, `PromptDialog.vue`, drawn through `DefinitionDialog.vue` with Restore default and no Delete;
  - `InstructionsSection.vue`, with the drawer, `ReceivesDrawer.vue`;
  - `InstructionsEditor.vue` — the instructions box, the notes' editor in its hairline box, which `InstructionsSection.vue` and `CheckSection.vue` both use;
  - `AdvancedPrompt.vue` — the **Advanced: replace the whole system prompt** disclosure over the Prompt button, used by the same two;
  - `CharCount.vue` — the live `n / max` count every editor and dialog of the section shows, formatted in the page's locale, red past the cap;
  - `MemorySection.vue`;
  - `MemoryFileSection.vue` — the **Memory file** textarea;
  - `FallbackSection.vue` — *Parse*'s **Failed pages**;
  - `CheckSection.vue` — *Parse*'s **Format check**;
  - `SkillsSection.vue` and `SubagentsSection.vue`, with their dialogs, which share `DefinitionDialog.vue` with the prompt dialog (the heading with its state, the Delete confirmation that takes the dialog's place, and the footer of Restore default / Delete, Cancel, Save).
- The tab row stays in the section (`app/components/settings/AgentSection.vue`).

### The operator console

The console's pages ([admin.md](./admin.md) § Pages), for the accounts the operator gives a permission (§ The account menu).

- **The layout's own frame**, with the sidebar's nav swapped while a console page is open: a line *Admin console* (管理後台) with *Back to Files* (回到檔案), then an entry for each console page the account can read — *Overview* (`layout-grid` glyph), *Users* (`user`), *Redeem codes* (`ticket`), *Jobs* (`list-checks`), *Usage* (`dashboard`), *Groups* (`users-round`), *Audit* (`scroll-text`) and *Settings* (`settings`), the last — and the account button at the foot as everywhere.
- **Stated in [admin.md](./admin.md) § Pages**: what `/admin` opens on, the `authed` and `admin` middlewares and when they show the Not Found page, the *Sign in again* state, and what each console page shows.
- **A failed read of the console**: any failure of `GET /api/admin/me` but its 404 — offline, the API restarting — opens the page on *Couldn't open the admin console* (無法開啟管理後台) with *Retry*, at the same path.
- **The Usage page's daily cost chart** is a line chart the page draws in SVG itself: no chart library — the two libraries of § Stack stay the only ones.
- **Console data is never kept in browser storage**; the one thing kept there is the path *Sign in again* returns to. Filters, page and selection live in the query.

### Search engines

What a crawler reads is built with the public pages, at `nuxt build`, from one value: the public origin.

- **The origin.** `WEB_URL` reaches the build: `docker-compose.production.yaml` passes it to the web image as a build argument, because the public pages are prerendered there and their links are fixed then, not when they are served.
  - It is the i18n `baseUrl`, so every public page's canonical link, `hreflang` alternates and `og:url` are absolute (Google ignores a relative `hreflang`).
  - It is `runtimeConfig.public.siteUrl` for the rest of this section.
  - A build without it, a local one, keeps those links relative, writes `robots.txt` without a `Sitemap` line and an empty sitemap, and writes no `WebSite` object.
- **The locale in the URL.** Every page lives under its locale — `/en/…` or `/zh-TW/…` (`@nuxtjs/i18n` `strategy: 'prefix'`, both prefixes in `shared/seo.ts` `PAGE_LOCALES`) — so a URL names its language, and a link, a bookmark or a search result opens in the language it was shared in.
  - The bare root `/` and any path without a locale — `/pricing`, `/files?settings=billing` as Pay returns a reader, an old bookmark — belong to no language. The server answers **302** to the same path under the visitor's language:
    - read from `Accept-Language` (`detectBrowserLanguage`, `redirectOn: 'no prefix'`; `navigator.languages` on a client-side navigation);
    - English when no locale of the list matches (`fallbackLocale`);
    - the query kept;
    - `Vary: Accept-Language` on the root (`routeRules`).
  - No cookie remembers a choice (`useCookie: false`): the root follows the browser every time, and choosing a language is choosing a URL — the footer's and the account menu's locale links.
  - A prefixed path is never redirected.
  - A crawler, which sends no language, lands on the English page.
  - `/` is never prerendered and never in the sitemap.
  - The `x-default` alternate is the English page everywhere — on the pages (`useLocaleHead`, the default locale's) and in the sitemap.
- **`/robots.txt`** (prerendered, from `shared/seo.ts`): one rule for every crawler, none named — AI search and training crawlers are treated like any other.
  - It keeps them off the authed pages (`/files` and `/admin` under `/en` and `/zh-TW`, shells that send a signed-out visitor to sign in), the sign-in redirect (`/api/auth/`), the data plane (`/v1/`), the authorization server (`/oauth/`) and the MCP endpoint (`/mcp`).
  - It points them at the sitemap.
  - The rest of `/api/` stays open on purpose: the pricing and policy pages render from `/api/billing/catalog` and `/api/site`, and a crawler that runs scripts needs them to see the plans and the contact line.
- **`/sitemap.xml`** (prerendered, from `shared/seo.ts`): the public pages — the sign-in page, `/pricing`, `/rates`, `/terms`, `/privacy`, `/refund` — under `/en` and `/zh-TW`.
  - Each entry lists its `en` and `zh-TW` alternates and `x-default` (the English page, the same `x-default` `useLocaleHead` writes on the pages themselves).
  - The bare root is in neither list, being a redirect.
  - `nuxt.config.ts` prerenders the same list (`PUBLIC_PATHS`), so a page added there is public in both locales and in the sitemap at once.
  - The public footer links the same pages, every one but the sign-in page, each named by its `footer.<page>` key, so a page added to `PUBLIC_PAGES` also needs that key in en and zh-TW.
- **Structured data.**
  - Both home pages carry one `WebSite` object — `name` the catalog's `app.name`, `url` the origin's root (`<origin>/`) — which is what Google reads a site's name from. It is written only when the build has the origin.
  - Every page carries `og:site_name`.
  - No `FAQPage`: Google stopped showing FAQ rich results in May 2026.
  - No `SoftwareApplication`: its rich result needs ratings or reviews the service does not have.

## Design system — light glass

Apple's own look, held back: solid white content, the system font, continuous rounded corners, and Liquid Glass only on the controls and navigation that float over the content. Never on the content itself, and never glass on glass. The reference is the design canvas's mixed version (the reader of *F iPad*, the library of *E Mac*). Dark mode is the same structure in Apple's dark appearance (*G*).

- **Tokens** live in `app/assets/css/main.css`, as plain custom properties on `:root` — this app's one convention.
  - The color ramp:
    - surfaces: paper / paper-sunken / rail / rail-active / desk;
    - text: ink / ink-soft / muted / faint;
    - rules: line / line-soft / line-strong / hair / edge;
    - `--fill` and `--fill-strong`: the system's translucent grays, behind a secondary button, a chip, a segmented control's track;
    - the glass set: `--glass`, `--glass-pane`, `--glass-blur`, `--shadow-glass`, `--shadow-pane`;
    - one `--accent`.
  - Spacing, radius, type, control heights and the list rhythm are tokens too: a raw hex, a raw `padding: 13px` or a raw `font-size: 15px` inside a component is the same class of bug.
  - Every color is declared once, as `light-dark(<light>, <dark>)`, and nothing outside the token block names a color.
  - The light values are Apple's: white paper, `#1d1d1f` ink, `#6e6e73` secondary text, `#e5e5ea` separators, `#0071e3` blue.
  - The dark values are Apple's dark appearance, not an inversion: `#1c1c1e` paper, `#f5f5f7` ink, `#0a84ff` blue.
  - A PDF page is one of the surfaces that keep their light value in both appearances: white paper on `--desk`, its content layer carrying `color-scheme: light`, so its colours are never inverted ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Colours*). The others are the image view's checkerboard (`--checker-base`, `--checker-square`) and the video's black box (`--media-matte`), each one value in both ([media-viewer.md](./media-viewer.md) § Colours).
  - Text tokens clear WCAG AA (4.5:1) on `--paper` in both.
  - One surface token belongs to the result viewer alone: `--block-selected`, the wash a block selection draws (§ Editing, *Keyboard block selection*), between `--rail` and `--rail-active` in both appearances. It is neutral rather than the accent because selecting blocks commits nothing, and an accent wash already means a place the viewer led the reader to (`--accent-wash`, `--find`); a selection drawn in the same hue would read as one more of those.
- **Theme.** Light and dark are both first-class, and the reader chooses.
  - `:root` carries `color-scheme: light dark`, so with no choice made every `light-dark()` token follows the system.
  - `<html data-theme="light">` or `"dark"` pins `color-scheme` to one side, and every token with it.
  - The choice is the settings dialog's *Theme* control (`useTheme`: `system`, `light` or `dark`, kept in `localStorage` as `sightread.theme`, `system` meaning no attribute).
  - An inline script in `<head>` reads the same key before first paint, so a pinned theme never flashes the other one.
  - The only other color-scheme-dependent values in the app, the Google button's prescribed light and dark variants on the sign-in page, are `light-dark()` pairs too, so they follow the same pin.
- **The accent marks what is chosen, pressed or about to be committed** — the system blue, and only there.
  - It is on:
    - primary buttons;
    - the selected row of a focused list (§ Files);
    - the library's folder glyphs;
    - a toolbar toggle that is on (`--accent-tint` under the glyph in the accent: the accent at 12 % in light, 22 % in dark);
    - the sidebar's glyphs;
    - links, meters;
    - the reader's own message in the agent panel;
    - focus rings;
    - the context menu's highlighted row;
    - the line a dragged block will land on — which, like the library's drop target (§ Files), exists only while a drag is in the air.
  - It is never on headings, borders or body text.
  - Status has its own hues — green, cyan, the system gray, and red for what failed — as a dot beside a word (the sandbox's state) or a glyph named in words (a file that is not ready, § Files), never as the only signal.
- **Type**: the system font everywhere.
  - The stack: `-apple-system, BlinkMacSystemFont, system-ui` (SF Pro on Apple platforms, Segoe UI on Windows, Roboto on Android), then `PingFang TC` and `Noto Sans TC`, the app being bilingual.
  - `ui-monospace` for model ids, key prefixes, URLs, bboxes and code.
  - No web font is loaded.
  - A screen's large title is 28px bold at −0.022em; a dialog's title 17px semibold; a section heading inside a screen 20px bold.
  - UI and table text is 14px; secondary text 12–13px in `--muted`; the reader's prose has its own two sizes (§ Result viewer).
  - Labels are sentence case: nothing is set in tracked capitals.
  - Every figure carries `font-variant-numeric: tabular-nums`.
  - A size is printed 1000-based in the page's locale (`formatBytes` in `app/lib/format.ts`), rounded to the nearest: *2.4 MB*, *512 MB*.
    - A limit — a cap, a quota, a cut — is rounded down at the precision shown, so every file within the label is within the limit: the 20 MiB attachment cap reads *20.9 MB*, never *21 MB*.
- **Geometry**: continuous rounded corners, concentric where one shape holds another.
  - `--radius-xs` 4px: a key cap, a highlight.
  - `--radius-sm` 6px: a gutter control in the document.
  - `--radius` 8px: fields and plain controls.
  - `--radius-md` 10px: list rows, chips.
  - `--radius-lg` 14px: grouped lists, banners, menus.
  - `--radius-xl` 20px: dialogs.
  - `--radius-card` 28px: the sidebar, the reader's cards, a plan card.
  - Buttons, toolbar controls and segmented controls are capsules (`--radius-full`).
  - Rules are 1px, and half a pixel in a glass edge.
  - Shadows: only what opens over content casts one. Nothing at rest does: the sidebar, every card (the reader's, the Files page's Agent, sign-in, a plan, a legal page, a table's sheet), every glass control (toolbar capsules, round and back buttons) and the composer field are drawn with the top highlight and the half-pixel edge alone — that is all `--shadow-glass` (a floating control) and `--shadow-pane` (the sidebar and the cards) hold.
  - `--shadow-dialog` is on dialogs and the mobile drawer.
  - `--shadow-menu` is on the context menu, on the floating pieces built from its surface (below) and on the result viewer's drag card.
- **Glass is for what floats; content is solid.**
  - One recipe, as Apple's Liquid Glass guidance asks:
    - a translucent fill (`--glass`: white at 72 % in light, `rgb(54 54 58 / 72%)` in dark) under `backdrop-filter: var(--glass-blur)` (`blur(24px) saturate(180%)`);
    - a one-pixel top highlight and a half-pixel edge (`--shadow-glass`);
    - no drop shadow.
  - It is on the toolbar capsules and round buttons (the screens' toolbars, the reader's header) and the selection toolbar. Denser, as `--glass-pane` with `--shadow-pane`, it is on the sidebar and the reader's notes and agent cards.
  - It is never on a document, a list, a dialog or a form.
  - Nothing glass sits on glass: a button inside a card or the sidebar is a plain fill.
  - Where `backdrop-filter` is unsupported the same surfaces are opaque (`--paper`, `--rail`).
  - The context menu is its own surface, opaque rather than glass (below).
- **The frame.** One layout, `default`, a non-scrolling `100dvh` window on `--paper`.
  - The sidebar is a floating glass pane inset `--space-4` from the window's top, left and bottom, 236px wide and `--radius-card` round; the content region takes the rest.
  - A screen (`UiScreen`) is, in order:
    1. a **toolbar row**: floating controls, `--control-height-lg` high, the screen's actions at the right, a segmented control at the left where it has one;
    2. the **large title** (`UiPageHeader`): the screen's name — or the open folder's breadcrumb — with what is beside it, a count or a tally, in `--muted`;
    3. the screen's content, which scrolls on its own under the list's sticky column header and its hairline while the toolbar and title stay.
  - Nothing puts a whole screen on one scrollbar above the breakpoint.
  - There are no rails and no margin column: what is beside a screen's title — a count, a fact about the list — is the line beside the title.
  - `min-width: 0` on the grid tracks and the flex children is load-bearing: without it a table forces the region wider than the viewport instead of scrolling inside its panel.
  - The operator console's pages use the same layout: under `/admin` the sidebar's nav is the console's (§ Pages, [admin.md](./admin.md) § Pages) and everything else in the frame stays. There is no second layout, so the account menu, the drawer and the dialogs it opens are the same code.
- Below 900px the sidebar goes behind a focus-trapped drawer — the same glass pane, sliding in from the left — opened from a menu button in a slim top bar, and a screen is one scroll.
- The public pages — sign-in, pricing, the rates, the policies, Nuxt's error page — are full-bleed and own their frame (`layout: false`, `PublicShell`):
  - the public bar, a translucent glass bar that stays at the top as the page scrolls under it: the mark and name; at the right, on a page that names itself, the page's name (marked current) and *Sign in* (*Back to Files* for a signed-in reader) as the bar's one small accent capsule; on the sign-in page and the error page, *Pricing* alone;
  - the page on `--desk` with its cards on `--paper`;
  - the public footer.
- **Primitives** in `app/components/ui/`:
  - `Screen`: the toolbar row, the large title and the scrolling content of a signed-in screen.
  - `PageHeader`: the large title and what is beside it.
  - `Panel`: a scrolling body under an optional header, no border or shadow.
  - `Capsule`: a glass capsule of a toolbar's icon buttons — the screens' toolbars, the reader's header. A toggle that is on is in the accent tint; a button whose menu is open is filled.
    - It holds one labelled button beside its icons where a toolbar needs a reading: the zoom level of the PDF viewer and of the image view, `--space-14` wide at least, in tabular figures.
  - `Segmented`: the system's segmented control. Inline: a `--fill` track with the chosen segment raised on `--segment`. Inline it is *Theme*, *Body margins*, *Open on*, the Agent section's tabs and the grant and code dialogs' kind. Or `glass`: the toolbar's 44px capsule — *Files · Trash*, the console's filters and ranges, the reader's pane switch.
  - `DataTable`: the only table markup, drawn as Finder's list.
    - Sentence-case 12px column headers in `--muted` over a hairline; `--row-height` rows with `--radius-md` ends and no stripes.
    - A row fills with `--fill-weak` only under a pointer that hovers, and otherwise only in a state its caller draws, such as Files' selection.
    - `min-width` + nowrap so it scrolls in place, a sticky header, per-column alignment.
    - Its **detail row**: a `detail` slot the caller fills for the rows it says are open, drawn as one full-width row under its row on `--paper-sunken`, the row's `aria-expanded` set — the audit log's before and after.
  - `Modal`: `--radius-xl`, opaque. Its header is a 17px title, an optional `subtitle` — one muted `--text-xs` line under the title, wrapping anywhere (an address, a long label) — and a round close button. It can host a grid-bodied dialog as well as a form.
    - `size="full"` fills the viewport, which only the result viewer and the file viewer ask for.
    - `back` draws the close as a round back button at the header's left.
    - `persistent` draws no close and ignores Escape and the scrim, so the footer's button is the only way out — for what a stray key must not lose, the console's codes shown once.
  - `Button`: capsules — accent / secondary on `--fill` / ghost / danger, `icon-only` round, four sizes, `lg` being the toolbar's 44px.
    - With `href` it is a link, and `target="_blank"` opens it in a new tab with `rel="noopener noreferrer"`: the PDF viewer's *Open in new tab*.
  - `TextInput`: `text`, `email`, `password` for a PDF's password (`autocomplete="off"` kept), and — for the console's create dialog — `date` with `min`, and `inputmode="numeric"` for a whole number. A whole number is still a text field, with the numeric keypad, because a browser's `number` field hands over an empty string for what it cannot parse — `-`, `1e`, `abc` — and the field could then not say what is wrong.
  - `Select`.
  - `Field`: with `labelHidden` its `<label>` stays in the DOM, visually hidden (`sr-only`), for a control the design draws bare.
  - `CopyButton`: with `labelled`, its word is `label` when one is given — *Copy all* on the console's created codes — and *Copy* otherwise.
  - `UsageBar`: a 6px rounded accent bar on `--fill`.
  - `StatusDot`, `EmptyState`, `Banner`, `Skeleton`, `Spinner`, `ConfirmDialog`.
  - `ContextMenu`: a floating list of items opened at a point.
    - It is teleported to `<body>`, or into the dialog's panel when it opens inside a `Modal`, because `aria-modal` hides everything outside the panel from assistive tech and the dialog's Tab trap counts it as outside.
    - It is positioned by the pure `app/lib/menu.ts`, so it flips at a viewport edge instead of being clipped.
    - It is arrow-key navigable, and dismissed by Escape, a click outside, or a scroll outside it.
    - It is never taller than the viewport: a menu that would be scrolls inside its own edge, so its last items stay reachable.
    - **Nothing is highlighted when it opens**: focus lands on the menu itself, not on its first item, because the highlight is the pointer's — a menu that opens with a row lit is claiming the pointer is on that row, and the lit row stays lit for as long as the menu is up. `focusFirst` is the exception, set when the menu was opened from the keyboard, where the highlight is the cursor.
    - An item is a button, or a real link when it carries `to`. An item with `href` and `newTab` is a plain `<a target="_blank" rel="noopener noreferrer">` to a destination outside the app's routes, such as a file the browser shows itself (*Open in new tab*, § Result viewer). One of a set of choices carries `checked`. An optional `header` names what the menu is about.
    - Its callers: the library's right-click, the sidebar's account row (§ The account menu), a conversation's **⋯** in the agent panel's list (§ The agent panel — the list itself is a popover, since its rows carry a second button), the result viewer's More button (§ Result viewer), the result viewer's block menu (§ Editing), the file viewer's More button (§ Files), the notes' block menu (§ Notes), and in the agent panel an answer block's menu, the composer's *Add context* menu and the model pill (§ The agent panel).
    - `facts`: besides `header`, a menu about one thing can carry label/value rows under the header, values in `.mono` where they are identifiers, wrapping rather than ellipsized — for the facts a single header line cannot hold. Like the header, they take no focus and do nothing. They are the menu's `aria-describedby`, so a screen reader reads them when the menu opens rather than skipping them on the way to the items.
    - `shortcut`: text drawn right-aligned in `--faint`, in the mono face (`shortcutMono`) when it is markdown or a command rather than a key. A key is not drawn at all on a coarse pointer, which has no keyboard to press it on.
    - `description`: a second text in `--muted` after the label on the same line, cut with an ellipsis and whole in the row's tooltip.
      - It is a disabled choice's reason, as the result viewer's More menu gives *Original* and *Markdown* (§ Result viewer, *Original and Markdown*).
      - It is a model's id beside its catalog name, on every model row of the model pill's menu (§ The agent panel).
    - `children`, a submenu: a second surface flown out beside its row.
      - It flies out to the right, or to the left where the viewport has no room (`placeSubmenu` in `app/lib/menu.ts`), top-aligned with the row. Where neither side has room, as on a phone, it opens over its parent, `--space-2` down and in, so the row it came from stays in sight.
      - The row carries `aria-haspopup="menu"` and `aria-expanded`.
      - It opens on a press, on ArrowRight or Enter with its first item highlighted, or when the pointer rests about 150 ms on the row.
      - A pointer crossing other rows on its way there does not close it: another row takes over only once the pointer has rested on it for about 300 ms, so a diagonal path to the submenu does not lose it on the way.
      - ArrowLeft or Escape goes back to the row rather than closing the whole menu.
      - The submenu is the menu's own second surface, teleported beside it rather than drawn inside, where the menu's scrolling box would clip it. The menu counts it as inside — a press, a scroll or a right-click in it closes nothing — and the arrow keys move within whichever surface holds focus.
      - A scroll of the menu itself closes the submenu, since it takes the row out from beside it, and focus that was in the submenu goes to the menu.
      - The submenus are the block menu's *Turn into…*, in the document (§ Editing) and in the notes (§ Notes), and the model pill's *Effort* (§ The agent panel).
      - The account menu's reason against one (§ The account menu) still holds where it was made: a choice that deserves room to be read gets a dialog. A submenu is the right shape only for a short list of parallel choices under one action, which would otherwise double the parent's length.
  - `SearchField`: for the operator console's lists. A capsule on `--fill` with the `search` glyph inside its start, `type="search"`, an `aria-label` where there is no visible label, the value two-way bound. The caller debounces and keeps the value in the route query.
  - `Pager`: one muted line of the range and the total, *1–50 of 1,284*, then two ghost icon-only buttons with `chevron-left` and `chevron-right` and their labels, disabled at either end. Page numbers come from the caller, which keeps them in the query.
  - `Checkbox`: the platform's square check — the permission matrix's cells.
    - An 18px box with `--radius-xs` corners and an `--edge` border, filled with the accent under a white check when ticked.
    - It sits over a native `<input type="checkbox">` that keeps focus, the keyboard and the focus ring.
    - Its visible label is the default slot.
    - Disabled, it is in `--faint`.
    - `locked` draws and announces it the same (`aria-disabled`) and ignores a change, but keeps it focusable — for a box waiting on the save it started, so the keyboard keeps its place.
  - `Switch`: the system's capsule switch, `role="switch"`.
    - Its words go in its default slot, drawn before the track: the Agent section's Memory, Format check and Fallback switches, the chat agent's *Compact idle conversations*, and the same *Compact idle conversations* switch on the chat's context card (`chat/ContextRing.vue`).
    - Bare, it takes an `aria-label` from `label`, for a settings row whose words are the row's.
    - Busy, never disabled, while it saves.
  - `Kbd`: a key cap — `--paper`, an `--edge` hairline, `--radius-xs`, `--text-2xs` in `--muted` — whose text always comes from the shortcut helper below, never typed at a call site.
  - `Icon`.
  - There is no `Badge`: a count is muted text beside a title.
  - The cards there are — the reader's two, the pricing page's plans, the sign-in card — are styles of the pages that draw them, not a primitive.
  - The library adds no primitive: a row that is not ready says so with a `Spinner` or an `Icon` after its name (§ Files), and moving is a drag or the keys, with no folder picker to draw.
- **`ContextMenu` is the platform's menu.**
  - `--radius-menu` corners.
  - An opaque `--menu-surface` (`#fafafc`, `#2c2c2e` in dark) — not glass, because a translucent menu lets the rows under it read through its own.
  - A hairline `--menu-edge`.
  - The two-part `--shadow-menu`: a tight contact shadow for the edge, a wide soft one for the height.
  - Items inset inside the padding with their own `--radius-menu-item`.
  - A 120ms scale-in from whichever corner the pointer opened it at — restarted by hand when a second right-click reuses the same element, and off under `prefers-reduced-motion`.
  - The highlighted row is filled with the accent: it is the action about to be committed, which is what the accent is for. A destructive row fills with `--danger` instead.
  - The result viewer's other floating pieces are built from the same tokens, for the same reason — each floats over the document rather than being part of it: the slash menu, the outline's panel, the hint bar, the status note and the return pill (§ Result viewer, § Editing).
  - The PDF viewer's page indicator takes the menu's surface and its `--menu-edge` but no shadow: it rests on the pages while the reader scrolls, and only what opens over content casts one ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Page indicator*).
  - The find bar and the selection toolbar are glass capsules (above). The agent panel's reply toolbar, over the agent's glass card, is the menu's surface in the capsule's shape.
  - A switch (`role="switch"`) is the system's: a capsule track, `--fill-strong` off and the accent on, its white knob sliding across.
- **Shortcuts are labelled for the platform.**
  - One pure helper (`app/lib/shortcuts.ts`) writes every key a label, a hint or a `Kbd` shows: Apple's symbols on Apple platforms (`⌘⇧↑`, `⌘/`, `⌘[`), `Ctrl+Shift+↑`, `Ctrl+/`, `Ctrl+[` elsewhere.
  - One predicate reads the modifier off a key event: Meta on Apple platforms, Ctrl elsewhere, with Ctrl accepted on Apple platforms too for a key the browser there leaves alone.
  - A label naming a key the reader's keyboard does not have teaches the wrong habit, and two hand-written spellings drift apart in the first release that adds a third.
- **Icons** are Lucide paths on a 24 grid at stroke 1.75, inlined in `Icon.vue` — never a package, never a remote sprite, never inline SVG at a call site — and named in `IconName` (`app/lib/icons.ts`).
  - Icon-only controls carry `label` (= aria-label + tooltip).
  - The PDF viewer's glyphs: `minus` beside `plus` (zoom out and in), `external-link` (*Open in new tab*), and on its states `lock` (a password), `file-x` (a document that cannot be shown) and `file-exclamation-point` (a page that cannot be drawn). The image view and the player take the same `minus`, `plus`, `external-link` and `file-x`; the audio layout's glyph is `music` ([media-viewer.md](./media-viewer.md)).
  - A destructive action either keeps its visible word or, when icon-only, is backed by a `ConfirmDialog` whose title and message carry it.
  - **One action, one glyph**: an action on the document has the same glyph on every surface it appears on — a block's menu, the selection toolbar, the slash menu, an outline row — and no two of those actions share one, so a reader who has learned one surface reads the others.
- **Motion**: 120–240ms, on color, background, opacity and a few pixels of scale or slide — the context menu's scale-in, the find bar's and the outline panel's 4px slide, the drawer's slide, the reader's document re-centring when a card opens or closes — none under `prefers-reduced-motion`.
  - No hover elevation anywhere. Hover is a fill — `--fill` on a capsule, `--rail` on a row, and the translucent `--fill-weak` on a table's row and on a row on the menu surface, where an opaque `--rail` could match what is under it — or a text-color shift to the accent on a link.
- **The brand mark** is the app icon: a paper sheet, a quill and a cherry blossom on a rounded square of indigo (`#1d3461`, the paper `#fbf7ef`, the blossom `#f5a3b7`).
  - It is a logo, not a control, so it keeps its own colors in both appearances and never takes the accent.
  - It ships as files in `public/`:
    - `favicon.svg`: the source;
    - `favicon.ico`: 16/32/48, the 16 a simplified cut without the lines on the paper;
    - `apple-touch-icon.png`: 180, square and opaque — iOS rounds it;
    - `icon-192.png` and `icon-512.png`: the rounded mark on transparency;
    - `icon-maskable-512.png`: full-bleed, for a launcher that cuts its own shape.
  - `manifest.webmanifest` lists the last three, so a phone's *Add to Home Screen* takes the mark rather than a screenshot. It names the app and changes nothing else (no `display`, so the page still opens in the browser).
  - `AppBrand` shows `favicon.svg` itself, so the tab and the page show one icon.
  - The FastAPI consent page inlines the same SVG (it makes no request it could half-load on, [auth.md](./auth.md)).
  - The icon links and the manifest's link are declared in `nuxt.config.ts`, and the consent page declares the icon links too, each with the mark's version as a query (`?v=3`). `AppBrand`'s image and the manifest's icons carry the same query.
  - Whenever the icons change, the version is raised in all four files and the consent page's inline copy is replaced (a test holds it to `favicon.svg`), because a browser keeps a site's icon in a store apart from the HTTP cache and fetches it again only when its URL changes.
  - The `.ico` is not redundant: clients that do not take SVG — connector webviews among them — request `/favicon.ico`, and when that answers a blank placeholder they fall back to whatever icon they already hold for the parent domain.

## The account menu

The sidebar's foot is one button: the round avatar, the name, and an up-down chevron. The avatar is the Google `picture` when one is stored, the identity's first letter on a gray disc otherwise. The button opens `UiContextMenu`, the same floating surface the library's right-click opens. Nothing else in the sidebar is a control.

- **What it holds, and nothing more**, in this order:
  - the signed-in address as a header line (a fact, not an item);
  - **Upgrade** on Free or **Usage** on a paid plan, once `GET /api/me` has answered;
  - **Settings**;
  - **Language**;
  - **Admin console** (管理後台, the `shield` glyph) for an operator;
  - **Sign out**, under a rule.
- **Admin console** is a link to `/admin`. It is there only while `GET /api/me` says `console: true` — the console is on and the account holds one of its permissions ([admin.md](./admin.md) § Signing in) — and nowhere for anyone else. It carries no badge and no count, like every other item.
- **No plan and no balance in the menu.** The balance is the Usage section's and the composer's notice's (§ The agent panel). A figure that changes with every turn is noise in a menu opened to go somewhere.
- **Where the items go:**
  - **Upgrade** goes to the pricing page (§ The pricing page, `/pricing`), where the plans are presented and the checkout starts.
  - **Usage** opens the settings dialog on *Usage*, where the paid plan is managed (§ The Usage section, `?settings=usage`).
  - **Settings** opens it on *General*.
  - Usage and Settings both open the dialog over the screen the menu is on.
  - The menu itself never starts a checkout, so it needs no catalog read.
- **No help, no product tour.** This app has none of those, and a menu padded out with rows that lead nowhere is worse than a short one. Upgrade is the exception because the way to a bigger plan is otherwise three clicks deep.
- **Language is one row opening a dialog** (`LanguageDialog`), not locales listed inline and not a submenu. A submenu is a second floating surface to position and dismiss, and the choice deserves room to be read.
  - The dialog is a grid of options that reflows to the width it is given.
  - Each option is a real link (`switchLocalePath`, so you stay on the page you were reading).
  - Each says its language in *that* language over the same name in the one you are reading now: the first line for whoever is looking for their own language, the second for whoever cannot read the first.
  - The current one carries the accent check on the selected-row surface the nav already uses.
- **Sign-out is inside.** An icon beside the row would make the foot two controls and put the session's most destructive action one stray click from the name. It is the last item, below the rule, where a desktop app puts it.
- **Pressing the row while the menu is open closes it.** The menu dismisses on a press anywhere outside itself, which lands before the row's own `click`. So the row ignores a click that arrives within 200ms of a dismissal, or it would reopen what the press just closed.

## Deleting the account

The settings dialog's *Account* section ends with a row **Delete account** — its line *Removes your files, conversations, API keys and usage at once. This can't be undone.* — and a danger button. The zh-TW copy uses Taiwan's words: 刪除帳戶, 取消訂閱, 無法復原. The account goes at once and with everything in it ([auth.md](./auth.md) § Deleting the account), so the button opens a dialog rather than acting.

- **The dialog.** `UiModal`, built as `UiConfirmDialog` is, with one text field more:
  - the title *Delete your account?*;
  - one paragraph saying what goes — the files and the Trash, the notes, the conversations and memories, the API keys and connector access, the usage and credits — that every device is signed out, and that it cannot be undone;
  - the field *Type your email to confirm*;
  - *Cancel* and **Delete account**, a danger button disabled until the field matches the address signed in (`user.email`), trimmed and in any letter case.
  - `deleteAccount()` in the typed client sends `DELETE /api/account` with the `X-Requested-With` header every mutation carries.
- **A dialog with a request in flight cannot be dismissed.** Its controls are already disabled while one runs. `UiModal`'s `busy` closes the two routes around them, Escape and the scrim. A `router.beforeEach` guard refusing every navigation closes the third, Back, which would otherwise close the settings dialog and this one with it. Closing would not stop the request: the account would go after the reader thought they had backed out of it, and a refusal would go unseen.
- **A dialog reports its own failure.** A refusal shows inside the dialog, which stays open:
  - a subscription that still renews (`subscription_active`) reads *Cancel your subscription first: Settings → Usage → Manage subscription.*;
  - a checkout that can still be paid (`checkout_open`) reads *A checkout you started can still be paid. Try again once it has expired.*;
  - anything else — a parse or an answer still running, Pay unreachable — is the server's message through the client's usual error mapping.
  - A banner on the page behind the overlay would read as the button having done nothing at all.
- **Success is a sign-out.** The answer is 204 with the session cookie already cleared. The page clears its session as *Sign out* does and goes to the sign-in page (`navigateTo(localePath('/'))`).

## Files — the library

A file manager over everything the reader keeps — parse results, markdown documents and files of any kind ([workspace.md](./workspace.md) § Files).

- It shows folders that nest like directories, and one row per result, per markdown document or per file (`documents` + `folders`, [database.md](./database.md)).
- A document is a name, a place in the tree and a pointer at the job that produced it — never a second copy of the markdown.
- A markdown document has no job at all: its text is its workspace copy ([workspace.md](./workspace.md) § Markdown documents).
- A file is the file itself: one copy, in the tree, where the agent's shell reads and writes it.

**It works the way the desktop's file manager does — Finder's model, with ⌘ read as Ctrl off Apple platforms** — because that is the one model every reader already has: a click selects, a double click opens, the keys are the ones their hands know, nothing that can be undone asks first, and a deleted file goes to a Trash.

- **One read, then local navigation.** `GET /api/library` returns every folder and every document for the account at once, and what is in the Trash beside them. Opening a folder is a computed filter, not a request. A library is small (rows, not documents — the bytes are long gone), and a per-folder fetch would put a spinner between a click and a list that was already in memory.
- **Two places, one pane each.** At the toolbar's left is a segmented control, **Files** and **Trash** (`role="tablist"`, ← and → between the two). The Trash's segment carries how many items it holds.
  - Files is the folder you are in and nothing else: no persistent tree beside the list.
  - You go down by opening a folder row. You go back up with Esc, ⌘↑ or the breadcrumb that is the screen's large title, which is also a drop target per level — the moves a single-pane file manager gives you.
  - Losing a tree costs the at-a-glance shape of the whole library and the drag straight into a folder three levels down. Spring-loading (*Moving*) gives the second back, and what the trade buys is a screen with one thing on it.
  - **The toolbar's actions are the menus' own**: *New document*, *New folder* and *Refresh* in a glass capsule, then the accent *Upload…* (on Trash, *Empty Trash*). *New document*, *New folder*, *Upload…* and *Empty Trash* each do what the same item of the list's menu does; *Refresh* is in neither menu (*The menus act on the selection*, below). So the commonest four are one press away without a right-click.
  - The capsule ends, past a thin separator, with the **Agent** toggle, which opens the library's agent beside the list (§ The Files page's Agent card).
  - **The toolbar folds on a narrow screen.** The screen's own width decides, not the window's, since the Agent card beside the list narrows the screen as much as a small window does. At 470px or less the capsule and *Upload…* fold into one glass **More** button (`ellipsis`) beside the tabs. Its menu holds the same five actions — *Upload…*, then *New document*, *New folder* and *Refresh*, then *Agent*, checked while the card is open — each disabled when its button would be.
- **A click selects; a double click opens.**
  - A click on a row selects it.
  - ⌘-click adds a row to the selection or takes it out.
  - ⇧-click selects the run from the row clicked last.
  - A click on the list's empty space clears the selection.
  - A double click opens: a folder in place, a document in the result viewer.
  - Every action takes the selection, so five files are picked once and then trashed, copied or dragged together.
  - Selected rows are drawn as Finder draws them: filled with the accent, their text white, while the list holds focus. With focus elsewhere (a dialog, the toolbar) they keep a neutral `--rail-active` fill, so the selection never vanishes and the accent stays the mark of where the keys go.
  - **On a touch screen a tap opens.** A coarse pointer has no double click and no modifier keys, and selecting first would put a second tap between the reader and every file. A long press opens the row's menu for that row.
- **The keyboard is Finder's.** The keys are read at the window, so they work after a click without anything holding focus. They are never read from a text field, an open menu, a dialog, the result viewer or the Agent card, which own their keys (§ The Files page's Agent card, *The page's keys stay the page's*). The layout's `main` holding focus counts as nothing holding it: a click on the title or a gap focuses it, and in Safari a click on any button does, since Safari does not focus a button it clicks. On Files:
  - ↑ and ↓ move the selection, ⇧↑ and ⇧↓ extend it, Home and End go to the first and the last row, and ⌘A selects every row. Typing the first letters of a name selects the first row starting with them — case-insensitive, begun again after a one-second pause.
  - A selection these keys make is said in the page's polite live region: the row's name for one row, *3 items selected.* (*已選取 3 個項目。*) for more. A click's selection is not said.
  - ⌘↓ opens the selection when it is one row, and so does Return off Apple platforms. Esc and ⌘↑ open the folder above, with the folder just left selected, so Esc pressed again climbs to the top and ↓ goes back down. Esc at the top level does nothing.
  - Return renames a selection of one row on Apple platforms, Finder's key, and F2 does everywhere, Explorer's.
  - ⌥⌘N makes a new folder. ⇧⌘N, Finder's own, opens the browser's private window and never reaches the page.
  - ⌘C copies, ⌘V pastes copies, ⌥⌘V moves what was copied here, and ⌘D duplicates.
  - ⌘⌫ moves the selection to the Trash, and so does Delete, Explorer's key.
  - ⌘Z undoes, ⇧⌘Z redoes, and so does Ctrl+Y off Apple platforms.

  The menus show the same keys beside their items, written for the platform (§ Design system, *Shortcuts are labelled for the platform*): `⌘⌫` on a Mac, `Delete` elsewhere.
- **No instructions anywhere on this screen.** The drop target, the empty folder, the empty Trash and the menu items say what they are — a screen that needs a sentence explaining how to use it is a screen that has not been designed yet.
  - The empty state is a state, not a tutorial: it says the folder (or the Trash) is empty and stops there.
  - The Trash's *Deleted after 30 days* is no instruction either: it states a consequence the list cannot show, which is why it is there.

### Menus and file operations

- **The menus act on the selection.**
  - Right-click on a selected row opens the menu for every selected row; on a row outside the selection it selects that row first, as Finder does.
  - The row's menu, in three groups:
    1. **Open** (⌘↓) and **Rename** (↩, or F2), for one row only, with a parse's own items:
       - *Open* is disabled on a parse queued or still running, and is named **Open original** on a failed one that kept its original (*A failed parse opens on its original*, below).
       - A failed one adds **Retry failed pages…** (**Retry…** when no page is missing, as after a failed format check), with **Download original** after it where the original was kept.
       - One whose parse succeeded, and a markdown document, add **Download Markdown** (*下載 Markdown*) after *Open*: `…/export` ([api.md](./api.md)), the text as `.md`, or a `.zip` of it and its pictures when it names any, every link to a picture relative.
       - One whose parse succeeded with no re-convert on its way adds **Re-convert…**, beside the retry and the dismissal of a failed one (*A parsed document can be re-converted*, below).
    2. **Copy** (⌘C) and **Duplicate** (⌘D).
    3. **Move to Trash** (⌘⌫, or Delete).
  - The list's own menu, opened on its empty space, acts on the folder that is open, in two groups:
    1. **Upload…**, **New document**, **New folder** (⌥⌘N).
    2. **Paste** (⌘V), which names how many items it will paste and is disabled with nothing copied, and **Move N items here** (⌥⌘V), there only while something is copied.
  - Refresh is in neither menu: the list re-reads itself while anything is parsing and whenever the tab becomes visible again, and the toolbar keeps its refresh control for the rest.
  - **A tab that comes back re-reads the library**, once, unless an action of the page is running: Claude may have organized the library through the connector meanwhile, from another app or device ([mcp.md](./mcp.md) § The organizing tools). A step on ⌘Z that the change elsewhere made impossible is dropped with its message, as any step the page cannot replay is.
- **A menu is not mouse-only.** A right-click is one of three routes into the same menu:
  - A long press on touch: 500 ms, cancelled by a 10px drag, and it eats the click that would otherwise open the row.
  - `Shift+F10` or the Menu key with the list focused — the list takes a tab stop for exactly this reason. It opens the menu for the selection, under its first row, or the list's own with nothing selected.
  - Inside the menu, arrows and Home/End move, Enter selects, Escape closes and focus returns to what opened it.
  - The list's own focus ring, the 2px accent outline drawn inside its edge, follows the keyboard rather than `:focus-visible`:
    - Tab turns it on (⇧Tab too, and Safari's ⌥Tab), and a press of the pointer anywhere turns it off until the next Tab.
    - Someone moving by keyboard keeps it through the arrows, a rename and a menu; someone using the mouse never sees it.
    - The reason: `:focus-visible` would draw it around the whole list in the middle of mouse work, since Safari and Chrome both match it once a key is pressed in a list a click focused — Esc climbing a folder, Escape closing its menu, Return ending a rename.
    - With the ring off, the accent fill of the selected rows is what says the list holds focus.
- **Nothing pops up for a file operation.** No dialog names, moves or deletes anything on this screen:
  - **New folder** and **New document** make the item at once — *New folder* or *Untitled.md*, with the library's ` (2)` where the name is taken — select it and open its name for editing, as Finder and Explorer do. A new document is not opened: it is opened as any other, once it has its name.
  - **Rename** turns the name into a field in its row, with the name before its extension selected (a folder's whole name).
    - Return or a click anywhere else keeps the new name; Esc puts the old one back; an empty or unchanged name sends nothing.
    - The window losing focus — another app, a system dialog — does not end the edit; the field has focus again on the way back.
    - A name already taken in the folder keeps the field open, the name selected for retyping, with the server's message over the list.
  - **Move to Trash** happens at once, with no question, and the status note says so with *Undo*.
  - Only the two deletes nothing can undo — *Delete Immediately* and *Empty Trash* — ask first, in a strip over the Trash's list rather than a dialog (*The Trash*).
- **Copy and paste.**
  - ⌘C keeps the selected rows on the page's own clipboard — not the system's, which has no way to hold a library row — until the page reloads, and the status note says *Copied 2 items*.
  - ⌘V in any folder makes copies there and selects them, with ` (2)` where the name is taken ([api.md](./api.md) `…/copy`: a document with its text, notes, original and images as they are now, a folder with everything live under it; the parse is shared, not repeated, and conversations stay with the original).
  - The clipboard stays, so a second ⌘V makes a second set.
  - ⌥⌘V moves the copied rows into the open folder instead and empties the clipboard — Finder's *Move Item Here*, and the keyboard's route for moving.
  - ⌘D copies the selection into its own folder.
  - A copy the server refuses — a folder into its own subtree, a workspace at its quota — stops there, with the server's message over the list.
- **Undo.** ⌘Z undoes this page's last file operation and ⇧⌘Z redoes it, as Finder's Edit menu does.
  - Move to Trash and Put Back undo each other.
  - A move moves back, to its old name too when the destination had suffixed it.
  - A rename renames back.
  - A copy, a paste, a duplicate, a new folder or a new document goes to the Trash.
  - The status note says *Undone* or *Redone*.
  - At most 50 steps, gone when the page reloads.
  - A step that fails because the library changed elsewhere — the item deleted in another tab, its old name taken since — is dropped with the server's message over the list, never retried.
  - *Delete Immediately* and *Empty Trash* are not undoable, which is why they are the two that ask.
- **The status note** is the result viewer's (`PaneFoot`, § Editing *Undo and the status note*), at the foot of the list and with its timing:
  - A note carrying *Undo* stays until the next action, or for 8 s, held while the pointer rests on it; any other stays for about 1.6 s.
  - The notes: *Moved 2 items to the Trash · Undo (⌘Z)* (*已將 2 個項目丟到垃圾桶 · 復原 (⌘Z)*), *Put back 2 items · Undo (⌘Z)*, *Copied 2 items*, *Undone*, *Redone*, *Deleted 2 items for good*, *Emptied the Trash*, and *Put it back to open it* for a double click in the Trash.
  - A move, a rename, a paste or a new item shows itself in the list and has no note.

### Columns and the Trash

- **Four columns, and a glyph only when something is off.** The list's columns are *Name*, *Kind*, *Size* and *Date added* (the Trash keeps its four, below).
  - *Kind* (*種類*) says in words what a row is, as Finder's column does:
    - *Folder*;
    - *PDF document* (*PDF 文件*) for a PDF and *JPEG image* for an image, converted or not;
    - *Markdown document* for one;
    - for any other file the name of its type, from its `media_type` and extension — *MPEG-4 video*, *Excel spreadsheet*, *PowerPoint presentation*, *ZIP archive*, else *<EXT> file*.
  - **A PDF or an image is one item whether it has been converted or not**: the row reads the same, its glyph is the same, and the column never says *converted*. What differs is which views its viewer offers (§ Result viewer, *Original and Markdown*).
  - The glyph before the name says the type at a glance: a folder's, a document's, and for a file a plain file, an image, a video, an audio file, a spreadsheet, a slide deck or an archive — a PDF or a Word file kept as a file takes the document's.
  - A row's state is no column of its own. A document that is simply ready shows nothing beside its name; a row that is not shows its state right after the name, inside the name cell:
    - a progress bar and its count, *3/21*, while a parse or a re-convert is `running` with its pages counted: `pages_done / page_count`, a short accent bar that fills as pages finish, so how far a long document has got is seen without hovering. Below 440px of list the count goes and the bar stays, so the name keeps its room;
    - a muted `UiSpinner` while something is in flight with no count to show: a parse or a re-convert `queued` or not yet counted, a format check under way (`checking`), or an upload still sending or waiting its turn;
    - the `circle-alert` glyph in the danger tone when the parse or the re-convert failed, the name keeping its failed styling.
  - Each bar and glyph says what it means in words, as its tooltip and its accessible name (`aria-label`, on `role="progressbar"` with its values for a bar and `role="img"` for a glyph): *Queued*, *Converting · 3 of 21 pages*, *Checking format*, *Re-converting · 3 of 21 pages*, *N pages failed* or *Failed*, *Re-convert failed*, *Uploading*, *Waiting*.
  - The reason: a library is mostly finished files, so a column saying *Succeeded* on every row would say nothing; what the reader scans for is the exception.
- **A narrow list drops columns; it never scrolls sideways.**
  - *Name* takes whatever the other columns leave and is cut with an ellipsis, its full text the row's tooltip.
  - As the list narrows, the columns that matter least go first, and the date last, where a row is its name alone:

    | List | Goes first | Goes next | Goes last |
    |---|---|---|---|
    | Files | *Kind*, under 640px | *Size*, under 440px | the date, under 340px |
    | Trash | *Size*, under 700px | *Original location*, under 590px | the date, under 340px |

  - The widths are the list's own (a container query), so a list beside the Agent card drops columns as a small window's does.
- **Size is what a document takes.**
  - The *Size* column is the document's share of the storage (`storage_bytes`, [workspace.md](./workspace.md) § Quota): its original once, its text and notes, its inserted images and whatever a command wrote in its directory, never the service's copies of them.
  - So a markdown document has a size too, and a folder's documents add up to what Usage counts for them.
  - A row still uploading shows the bytes it is sending.
  - A folder shows none, nor does a document while the workspace cannot be measured.
  - A file's size is its own (`size_bytes`), which is also its share of the storage.
- **The Trash.** Its tab lists each item trashed itself — a folder counts once, with everything inside it.
  - Its title is *Trash* with its item count and, beside the count, *Deleted after 30 days* (「30 天後永久刪除」). The number is `limits.trash_retention_days` from `GET /api/me`; at 0 there is no line.
  - While more than one row is selected, the count reads *N of M selected*, M the Trash's total, as on Files.
  - The worker deletes an item for good once it has been in the Trash that long ([workspace.md](./workspace.md) § The Trash). An undo step pointing at an item so deleted fails as any step whose item is gone (*Undo*, above).
  - An empty Trash still just says it is empty.
  - **Empty Trash** sits in the toolbar: a danger text button, disabled while the Trash is empty.
  - The list has four columns:
    - *Name*;
    - *Original location*: the folder Put Back returns the item to — a folder glyph and the folder's name, the whole path in the tooltip, *Home* for the top level;
    - *Size*: a document's share of the storage, as on Files; a folder's item count;
    - *Date trashed*, the latest first.
  - Its rows select and take the keys as on Files.
  - The menu: **Put Back** (⌘⌫) and **Delete Immediately** (⌥⌘⌫, Delete off Apple platforms, the Recycle Bin's key). The list's own menu holds **Empty Trash**.
  - Put Back returns the item to where it came from, or to the nearest folder above it that is still live, with ` (2)` where the name is taken there ([api.md](./api.md)), and the note says so with *Undo*.
  - *Delete Immediately* and *Empty Trash* open a strip at the top of the list: *Delete 3 items for good? This can't be undone.* over *Cancel* and *Delete for good*, the second a danger button. Esc or *Cancel* closes it; nothing is deleted until it is answered.
  - Nothing in the Trash opens (the server answers 404 for all of it, [api.md](./api.md)): a double click on a trashed item says, in the note, to put it back first.

### Uploading

- **Uploading is a client-side queue, because the server has a real limit.** `MAX_JOBS_PER_USER` (2) is a cap on *running* jobs, so posting five files at once earns three 429s.
  - The page treats a 429 as back-pressure rather than an error: files upload one at a time, and a refused one waits and retries.
  - Every file is a row from the moment it is dropped — its own local row until the server answers with a document id, its spinner saying *Waiting* while it queues and *Uploading* while it is sent.
  - A request that never reached the server at all is treated the same way, because a dropped connection halfway through a large upload is the case where making someone find the file again hurts most.
  - Nothing is silently dropped and nothing needs re-picking.
  - A file is refused before it is sent only when the server would refuse it too — for its size. The two type lists and the switch decide which cap applies rather than what is taken (*Any file is uploaded here*, below):
    - `upload_max_bytes` for a PDF or an image while *Convert on upload* is on (`auto_convert` from `GET /api/me`, which the switch in Settings updates at once);
    - `markdown_max_bytes` for markdown;
    - `file_max_bytes` for anything else, a PDF or an image kept as a file included.
  - Retrying costs nothing twice: the same bytes, still parsing, answer with the job already running rather than a second one ([jobs.md](./jobs.md) § Dedup). That is also what makes uploading one document into two folders one parse and two files.
  - A row still uploading is not selectable: it has nothing to act on yet.
- **A parse the balance cannot cover is refused before it queues** (402 `insufficient_credits`, [billing.md](./billing.md) § Refusals).
  - The upload's row leaves the queue, and a dialog says what the document needs, what is left and when the period resets (the error's `need`, `remaining` and `period_end`), with *Cancel* and **See plans** — the pricing page (§ The pricing page, `/pricing`), where *Upgrade* is.
  - The figures never show a negative balance: an overdrawn period reads 0 ([billing.md](./billing.md) § A chat turn).
  - There is no confirmation before the upload, because the page count is the server's (it is read from the file once uploaded): a parse that fits runs, and what it costs is taken from the period's credits, which the Usage section shows.
  - A document's `credits` in the library is null while its reservation is pending, which is the whole of a queued or running parse.
  - For a reader who can buy a pack (`pack_checkout_available` in `GET /api/me`):
    - The action is **Top up N credits, price** — the first pack on sale, read from the catalog when the dialog opens — which starts the pack checkout in this tab (`POST /api/billing/packs/checkout`).
    - While that pack is offered, the note adds that a pack is valid for the catalog's `valid_days`, said in months when they are a whole number of months (12 months for 365 days) and in days otherwise, and spent once the plan's credits are.
    - The action stays *See plans* while the catalog has not answered, sells none or reports Pay's checkout closed (`available` false).
  - A Free reader keeps *See plans* ([billing.md](./billing.md) § Top-up packs).
  - At the dialog's left, apart from the actions, **Redeem a code** (*輸入兌換碼*) opens the redeem dialog over it (§ The Usage section, *The redeem dialog*). A code redeemed re-reads the shell's balance and closes the credits dialog, so the action can be tried again ([billing.md](./billing.md) § Redeem codes).
  - The dialog is `CreditsDialog`, the same one the agent panel opens on a refused send.
- **A markdown document is written here or uploaded.**
  - *New document* makes *Untitled.md* in the folder that is open and opens its name for editing, the stem selected and the extension left (*Nothing pops up for a file operation*); a name already taken takes the ` (2)` suffix a new folder would.
  - A markdown document's name always ends in `.md`: the server adds it to a name typed without it, new or renamed ([workspace.md](./workspace.md) § Markdown documents).
  - A `.md` or `.markdown` file goes up through the same queue as a PDF and becomes a markdown document instead of a parse. It is capped at `markdown_max_bytes` rather than `upload_max_bytes`, refused here first from `GET /api/me` like any other file, and opened by itself like a single upload.
  - Its row never carries a state glyph once it is uploaded — there is no parse to report on — and its size is its share of the storage, as any document's is.
- **Any file is uploaded here, and kept as it is** ([workspace.md](./workspace.md) § Files).
  - A file that is neither a PDF, an image nor markdown goes up through the same queue and lands as a file: no parse, no glyph once it is up, its *Kind* its type.
  - A PDF or an image lands the same way while *Convert on upload* is off (Settings › Preferences, § Pages), which it is unless the reader turned it on. An upload is kept as it is and the reader decides on opening it: one row, *PDF document* or *JPEG image* as a converted one reads, opened in the result viewer on its original, and converted when the reader asks for Markdown there or from its menu (*Original and Markdown*, § Result viewer).
  - Size is the one refusal before the send: a file over `limits.file_max_bytes` from `GET /api/me` is not sent, and a banner over the list says so with the cap (*“demo.mov” is over the 2 GB limit and was not uploaded.* — *「demo.mov」超過單檔上限 2 GB，沒有上傳。*).
  - Past the plan's storage the server answers 409 `storage_full`, and the banner says the storage is full, with *See plans*.

### Opening a file

- **A PDF or an image opens in the result viewer; every other file in the file viewer.**
  - A PDF or an image kept as it is opens in the result viewer on its *Original* view (§ Result viewer, *Original and Markdown*) — the one screen it has, converted or not. An SVG is an image. *Markdown* in its More menu is what converts it (below).
    - On the Original view the header's capsule always holds **Download** and **More**, and on desktop the zoom controls before them (§ Result viewer, *The header*).
  - Every other file opens in the file viewer, on the same shell: the round back button, the filename alone in the middle, and a capsule of **Download** and **More** at the right.
  - The file viewer shows what a browser shows safely on its own, from `…/file` ([api.md](./api.md)):
    - a video or audio file in the browser's own player;
    - plain text in a monospace pane;
    - for anything else, a sheet with the file's glyph, *There is no preview for this kind of file*, that the agent can still read it in any conversation, and **Download** with the size on it.
  - Both viewers' header, panes, states and More menu are [media-viewer.md](./media-viewer.md)'s: § The shell, § The More menu, § The image view, § The player: video and audio, and § Text and files with no preview. More holds the file's facts, the two views on a PDF and an image, and *Rename*, *Duplicate*, *Show in Files* and *Move to Trash* on every file.
  - `?doc=<id>` names it in the URL as it names a document's viewer.
- **A file's menu** is a document's without the document's items: **Open** (⌘↓), **Download**, **Rename** (↩, or F2) · **Convert to document…** (a PDF or an image only) · **Copy** (⌘C), **Duplicate** (⌘D) · **Move to Trash** (⌘⌫). Everything that acts on the selection — move, copy, paste, drag, the Trash, undo — treats a file as any row.
- **Convert to document…** opens a dialog over the list: the file's name, kind and size; one paragraph — it becomes a document the reader can read, mark and talk to, it stays where it is under its name, the parse agent's model converts it and each page costs the plan's credits, as an upload converted on arrival does; *Cancel* and **Convert**.
  - The row's spinner says *Queued* at once, and the document opens by itself when the parse succeeds, as a single upload does; a failed one opens on its original (*A failed parse opens on its original*, below) ([jobs.md](./jobs.md) § Converting a file).
  - A balance that cannot cover it (402) opens the credits dialog, and the file stays a file.
  - From the result viewer: the same dialog opens over it when the reader chooses *Markdown* on a PDF or an image not yet converted (§ Result viewer, *Original and Markdown*).
    - The viewer closes as the parse queues, and the document opens by itself on Markdown when the parse succeeds.
    - The choice goes with the conversion (`view: markdown`, [api.md](./api.md) `…/convert`), so it is the view the document remembers.
    - Converted from the row's menu, the document opens on the reader's default view.
  - From the chat agent: it converts a kept file the same way with its `convert_file` tool, inside its turn, when the reader asks for a paper to be read ([chat.md](./chat.md) § Tools).
    - The Files page reads its library again when the tool answers, whatever it answers — a conversion that failed, or goes on after the turn, has made the file's row a parse all the same — as it does after a download.
    - The row is the document from then on, its state the row's own (a spinner, the alert glyph of a failed parse).
    - The page reads the library again whenever the viewer closes too — its own button, Escape, the browser's Back, a move to the Trash — so a conversion whose answer the page never saw (the agent card or the viewer closed while the tool ran) still shows on its row.
  - A result viewer open on that file when a read of the library finds it converted closes, as it does for *Markdown* chosen in it. The document then opens by itself when its parse succeeds, and on its original when it failed (*A failed parse opens on its original*, below) — in the retry dialog only when no original was kept.
  - Until a failed parse's original is filed, a moment after the failure, the upload it is filed from answers as its original ([api.md](./api.md)), so the opening never takes that moment for a missing original.

### Parse states

- **Progress is polled, not streamed.** While any document is `queued` or `running`, or has a re-convert on its way, the page re-reads `GET /api/library` every 2 s and stops when none has. One request refreshes every row's state and `pages_done`; the alternative is one SSE connection per running document for a number that changes a handful of times per job.
- **A failed parse opens on its original, and is retried.** A parse with a failed page has no result ([parsing.md](./parsing.md) § Vision-only conversion). Its row's alert glyph says what a retry would send: *N pages failed* (`failed_pages`), or plain *Failed* when no page is missing.
  - Opening it — a double click, ⌘↓, the menu's *Open original*, a link to it — opens the result viewer on its **original**, the file it was made from (§ Result viewer, *Original and Markdown*):
    - A note under the header says the conversion did not finish and how many pages failed (*The conversion did not finish: 3 pages failed.* — *轉換沒有完成：3 頁失敗。*; *The conversion did not finish.* when no page is missing), that the original can still be read and downloaded, and that Markdown and the Agent come once a retry succeeds.
    - The note carries **Retry N pages…** (*Retry…* when no page is missing), which opens the retry dialog over the viewer.
    - The header's capsule holds **Download original** (`…/original?download=1`) beside More; it takes the place of the Original view's own *Download*, after the zoom controls of a PDF or an image. More's menu has the row's facts as a file kept as it is has them (*Kind*, an image's *Dimensions*, *Size*, *Date added*, *Location*) over the two views, *Markdown* disabled with *Once a retry succeeds* (*重試成功後才有*) beside it.
    - Notes and Agent are not there: there is no document to read or talk about yet. A PDF keeps Find, which searches the original ([pdf-viewer.md](./pdf-viewer.md) § Stage 2: find and the jump to the original).
  - A failed parse whose original was not kept (`original: false` — a workspace at its quota when the parse ended, [workspace.md](./workspace.md) § Layout) has nothing to show, and opening it opens the **retry dialog** at once.
  - Its menu carries *Retry failed pages…* either way (*Retry…* when no page is missing, and the dialog's title is then *Retry*), which opens the dialog without the viewer.
  - The retry dialog lists the pages a retry sends (`GET /api/library/documents/{id}/pages`):
    - Each page is a tile: the page as the original shows it (`…/pages/{n}/image`), its number, why it failed and which model failed it; a page never reached says so. Twelve tiles at most, then a count of the rest.
    - Above the tiles, the job's own error when no page carries one — a failed format check said in the reader's language, with its reason in the words a page's reason has (`the format check failed (<reason>)`, [parsing.md](./parsing.md) § Format check).
    - Under them, **Model**: the parse agent's fallback when one is set, else the model a failed page last ran on, else the job's, while the deployment still offers it, else the parse agent's own (`PARSE_MODEL`), picked from the same live catalog as the Agent page. It is left out when no page is missing, as after a failed format check, since such a retry sends no page to a model.
    - Then one line:
      - with pages missing: only these pages are sent, the rest are kept, and the document opens once every page has succeeded;
      - with no page missing: none is sent again, and the document opens once the retry succeeds;
      - with no page missing while the format check is on (the check agent's `auto_check`, read from `GET /api/agents` with the fallback): the document is checked again, with the check's settings on the Agent page, and opens once the check succeeds, since a retry checks with the settings of its moment ([parsing.md](./parsing.md) § Format check).
    - Under it, in every case: the retry reserves the parse's credits again and is charged only if it succeeds ([billing.md](./billing.md) § A parse).
    - The buttons are *Cancel* and *Retry page N* / *Retry N pages* (*Retry* when no page is missing).
    - A failure (the parse no longer failed, no original kept) shows inside the dialog.
    - A balance that cannot cover the credits (402) closes it into the credits dialog an upload's refusal opens.
  - A retry puts the row's spinner back, *Queued*, at once, and a viewer open on the document closes, as it does for a conversion asked there. The document opens by itself when the retry succeeds, as a single upload does.
  - A single upload that fails opens itself in the same way, on its original (in the dialog, with none kept), and so does a retry that fails again.
  - A failed parse that a read finds queued again — retried by the Agent or in another tab — closes its viewer the same way.
- **A parsed document can be re-converted** ([jobs.md](./jobs.md) § Re-converting a document).
  - *Re-convert…*, in the menu of a document whose parse succeeded and has no re-convert on its way, opens a dialog: the model to run, from the live catalog with the parse agent's own selected, and one paragraph on what happens — the version open now stays until the new one is ready and is then replaced, edits made meanwhile are replaced too and stay in its revisions, and the notes stay.
  - While the new parse runs, the row's spinner says so — *Re-converting · 3 of 21 pages* with its progress, *Checking format* past its last page — and the page polls as for any running parse.
  - Everything else about the row is as before, and the document opens on the version it has.
  - Its result viewer says under the header that it is being re-converted, on which model, and what happens to edits.
  - When the swap lands, an open viewer starts over on the new version, read again, and the status note says it was re-converted.
  - A failed re-convert is the row's alert glyph, *Re-convert failed*. Its menu carries **Retry failed pages…** (**Retry…** when no page is missing) — the retry dialog on the re-convert's pages, error and model — **Dismiss re-convert**, and *Re-convert…* again, which replaces it. Opening the document still opens the version it has.
- **Reading it is the point — once there is all of it.** Opening a document opens the result viewer below.
  - A parse opens only once every page has succeeded, as a reader never opens a document with a page missing ([parsing.md](./parsing.md) § Vision-only conversion).
  - A queued or running row is not opened: its state, *Queued* or the bar of *Converting · 3 of 21 pages*, is what there is to see. A running parse past its last page that is being checked says *Checking format* (`checking`, [parsing.md](./parsing.md) § Format check).
  - Its menu's *Open* is disabled, and a double click, ⌘↓ or a link to it only says, in the status note, that it opens once every page is done (once its format is checked, while it is *Checking format*).
  - A failed one opens on its original (above).
  - A *single* upload that finishes while its folder is still open opens itself, because "upload it and read it" is the whole flow; a batch does not — five dialogs racing each other is not a feature.

### Moving and names

- **Moving.** Drag the selection — or a row outside it, which is then selected alone — onto a folder row, onto a breadcrumb, or onto the list of the folder that is open.
  - **Folders spring open**: a drag held over a folder row or a crumb for 0.8 s opens that folder under the pointer, as Finder's do, so a drag goes down any number of levels and drops in the list it opened.
  - Holding ⌥ as it drops (Ctrl off Apple platforms) copies instead of moving, and the drop effect says so.
  - A drag dropped on the **Trash** tab moves what it carries to the Trash.
  - One dropped on the Agent card moves nothing and puts the rows in the composer's context (§ The Files page's Agent card).
  - The live drop target is one of the few places the accent touches a border — with the agent panel's drop zone and the result viewer's drop line (§ Editing), each a drop indicator. It is deliberate: each exists only while a drag is in the air, and a drop target you have to squint at is a file in the wrong folder.
  - Drag-and-drop is invisible to a keyboard and to assistive tech, so it is never the only route: Copy, then *Move N items here* in another folder, is the same move from the menus or from the keys.
- **`dragover` decides everything** (`app/lib/dnd.ts`).
  - It fires continuously on exactly one innermost element and bubbles to the window, so the handler nearest the pointer *claims* the event and the window clears whatever went unclaimed. That is also what un-highlights a target that has been left, and what cancels a folder's spring-loading timer when the drag moves off it.
  - `dragleave` is used nowhere on this screen: it fires for every child element a pointer crosses and bubbles like everything else, so a row built from an icon and a name reports "left" halfway across itself, and browsers disagree about what `relatedTarget` holds on a drag.
  - Three consequences:
    - The window swallows a file dropped outside every target, because the browser's default there is to navigate to the file and take the page — and the upload queue in it — with it.
    - The window carries `dragend` too, since a row can be replaced by a poll mid-drag and its own never arrives.
    - The flags a *file* drag sets expire on a timer, because a drag from the desktop can be carried out of the window without leaving this page a single event it can trust.
- **Names behave like a file system's.**
  - Unique within their folder — folders and files in one namespace, so a folder cannot be called what a file beside it is called.
  - A collision is resolved rather than rejected: the server appends ` (2)` on upload, on a new folder or document, on a copy and on a move, and on Put Back.
  - A rename that would collide is the one case that answers 409, because there the name is the thing the user just typed and silently changing it would be a lie.
  - A name in the Trash takes no room: a new file can take the name of a trashed one at once.
- **A drop lands where the page said it would.** While files are being dragged, the overlay names the open folder, so a folder row or a breadcrumb under the pointer does not quietly take them somewhere else — it lets the drop through to the list. Rows of the library itself are the opposite: they are exactly what a folder row accepts.
- **A failure is said over the list.** A rename that collides, a move that races, a paste the server refuses: the message is a banner at the top of the list, closed by its own button or replaced by the next action's — nothing on this screen has a dialog to hold it.

### Addresses

- **Where the reader is lives in the URL.**
  - The open folder is `?folder=<id>` (none at the top level) and the document open in the result viewer is `?doc=<id>`, beside whatever else the query holds (`?settings=`).
  - Opening a folder or a document pushes a history entry, so the browser's Back closes the viewer, then walks back up the folders it came down, and Forward goes the other way.
  - Closing the viewer by its own X or Escape goes back the same way when the entry before is the same place without the document, and drops `doc` otherwise (the viewer opened from the URL itself, or Settings opened over it in between).
  - A refresh or a pasted address opens the same place once the library has loaded:
    - a folder that is not in the library opens the top level;
    - a `doc` that cannot be opened — not in the library, still parsing, or failed with no original kept, whose opening is its retry dialog — is dropped from the URL.
  - A folder that goes away in another tab replaces its entry with the top level rather than adding one.
  - The Trash tab stays out of the URL.
- **A file can be linked to.** `/files?document=<id>` opens the folder that holds the document, selects its row and lights it for a moment, scrolled into view — the first half of what a link to a block does (below).
  - The query is consumed on arrival (replaced away), so a refresh or a later visit opens at the top level as usual.
  - An id that is not in the library — deleted, or in the Trash, in another tab — opens the top level and nothing else.
- **A block can be linked to.** `/files?document=<id>&block=<anchor>` is the address a block's *Copy link to block* reference carries (§ Editing).
  - It reveals the row as `?document` does, then opens the document in the result viewer — a converted one on Markdown, whatever view it remembers (§ Result viewer, *Original and Markdown*) — scrolled to the block: near the pane's top, washed like a located heading (§ The agent panel, *Section links*), the collapsed section holding it expanded first, and the way back set to the top of the document (§ Result viewer, *Outline, collapse and the way back*).
  - A PDF or an image not yet converted, or a failed parse, opens on its original, since it has no document to name a place in: Files sets the linked block for those rows too, and the viewer ignores it there.
  - **The anchor names a place without a page number**, because the reader never sees pages:
    - a heading's is its own GitHub-style slug (`-1` for a repeat, numbered as section links number them);
    - any other block's is the slug of the section it sits in — empty before the first heading — then `~`, which no slug contains, then the block's first words: its plain text with the markdown removed (a formula as its TeX), cut to 8 words or 60 characters;
    - a block with no words of its own, a figure without a caption, is linked as its section;
    - the anchor is URL-encoded.
  - **Opening resolves in order**, so a link survives edits above it and a block moved to another section, and degrades to the nearest place it can still name rather than to nothing:
    1. the first block in that section whose plain text starts with those words, compared as a located passage is (§ Notes, *Locate*);
    2. else such a block anywhere in the document;
    3. else the section's heading;
    4. else the top.
  - The link is read once the document's copy has loaded (a parse still running is followed until it can be edited), and replaced out of the URL with `document`, so a refresh does not jump again.

### The Files page's Agent card

The Files page has an agent too, about the whole library rather than one document: the `chat` agent's **library conversations** ([chat.md](./chat.md) § Library conversations), a list of their own, apart from every document's. It is the agent panel itself (§ The agent panel) — the title, the conversation list, *New conversation* and close in its head, the model pill and the context ring, the composer with its commands, replies and attachments, step groups, answers and their blocks — in a **library mode**, with no document behind it. What follows is what that mode changes.

- **The toggle and the card.**
  - The **Agent** toggle ends the toolbar's capsule, after *New document*, *New folder* and *Refresh* and a thin separator: the `message-circle` glyph, icon-only, `aria-pressed`.
  - It opens a card at the page's right as the reader's Agent card sits at the document's: the light-glass pane, `--radius-card`, inset 16px from the window's top, right and bottom edges and as tall as the list beside it — the counterpart of the sidebar's card at the left.
  - It opens 360px wide and is resized by the grip on its left edge exactly as the reader's cards are (§ Column widths): 300–640px, the pill drawn only while dragging or holding keyboard focus, a double-click back to 360px, ArrowLeft and ArrowRight by 16px and by 64px with Shift, a drag past half its minimum closing it, and the list keeping at least 360px as the document pane does.
  - Its close button and the toggle close it.
  - On the Trash tab, whose toolbar holds *Empty Trash* alone, the card stays as it was.
- **Remembered apart from the reader's.**
  - Whether the card is open and how wide it is are the Files page's own, remembered in the browser (`localStorage`, `sightread.files.agent`: `{open, width}`) and never shared with the reader's cards (`useViewerLayout`, § Column widths), so opening one never opens the other.
  - The card is mounted the first time it opens and stays mounted while the page stands; closed, it is hidden and `inert`.
  - So a reader who never opens it costs no conversation read, and one who closes it keeps the conversation, the draft and the attachments — which also hold off a reload onto a new build, as a running turn there does (§ Rules).
- **Below 900px**, where the sidebar is a drawer, the card is a full-screen sheet over the page rather than a card beside the list.
  - It is a sheet too on a wider window whose page cannot hold the list's 360px beside the card's 300px minimum and their gaps — a window up to about 960px with the sidebar — where the list would otherwise be squeezed under its minimum. That sheet covers the page alone and leaves the sidebar beside it.
  - A glass back button at its top-left, **‹ Files** (*‹ 檔案*), closes it.
  - While it is open the list's screen under it is `inert`, so neither Tab nor a screen reader goes into what it covers.
  - While a text field in it has focus it follows the on-screen keyboard as the viewer's phone panes do (§ Result viewer, *The on-screen keyboard*).
- **Context chips are the page's place.** In place of the reader's fixed *This document* chip and its *Add context* menu, the composer's chips say where the reader is:
  - First the **open folder**, always — the folder glyph and the folder's name, *All Files* (*全部檔案*) at the top — which cannot be removed. A folder opened by its address has no name until the library is read, and no chip until then rather than an empty one.
  - Then, while rows are selected on the Files tab, the **selection**, *3 selected* (*已選 3 項*), whose remove control drops it until the selection changes. A row still uploading is not part of it.
  - The Trash tab sends no selection; the folder chip still names the folder open on Files.
  - Each message is sent with `library` ([api.md](./api.md)): the open folder and the selection's items, unless the chip was dropped, built by a pure function in `lib/library.ts`.
  - `/init` sends the folder alone, the selection staying in the composer for the next message, as a selection does past the reader's `/init` (§ The agent panel, *Commands*).
  - `/compact` sends no `library` at all, a compaction keeping none of it, so a selection past the per-message cap never gets it refused.
- **Rows dragged onto the card** attach no bytes.
  - The card claims the drag (`claimDrag`, so the page's window handler does not turn it into `dropEffect: none`), and its drop zone says *Attach these items*.
  - The drop focuses the composer and brings the selection chip back with the dragged rows as the selection: the page selects them again, in the folder the drag began in, since a folder that sprang open on the way (§ Files, *Moving*) cleared the selection.
  - Files dragged from the desktop attach as they do on the reader's panel.
- **A message that carried a selection** shows above its bubble, muted, what it carried: *3 selected: a.pdf, b.pdf, c.pdf* (*已選 3 項：a.pdf、b.pdf、c.pdf*), the names of the first three and an ellipsis past them, read from the stored block's Files paths ([chat.md](./chat.md) § Library conversations).
- **The library tools' steps** have kinds and labels of their own, never a tool's name (`lib/steps.ts`).
  - The labels: *List* (*列出*), *New folder* (*新增資料夾*), *Move* (*移動*), *Rename* (*重新命名*), *Duplicate* (*建立副本*), *Move to Trash* (*丟到垃圾桶*), *Put Back* (*放回原處*), *New document* (*新增文件*).
  - Each carries its target: the path, or *N items* (*N 項*) and the destination for a batch.
  - They are counted by kind in the group's summary, a batch by its items: *Moved 3 items* (*移動 3 項*).
  - **A document's own files are named as the document** here, since every document has a `doc.md`. A step's or a diff card's word for its `doc.md` is its Files path (*Read DL/iBOT.pdf*), and for its `notes.md` *notes of DL/iBOT.pdf* (*DL/iBOT.pdf 的筆記*), read off the call's path (whole, or after a `cd` into the document's directory). The bare *document* and *notes* stand only when the path does not say which.
  - **Undo.** A step whose `tool_result` carries an undo record (`library`, [chat.md](./chat.md) § Library conversations, *The library tools*) has **Undo** (*復原*) at the row's end, enabled once the turn has ended, as a diff card's *Revert* waits.
    - It runs the inverse through the Files page's own operations — the code ⌘Z runs for a step of that type (§ Files, *Undo*) — and the row then reads *Undone* (*已復原*) for as long as the page is open.
    - The agent's steps never join the page's ⌘Z stack, which stays the reader's own.
    - An undo the server refuses shows the server's message under the row, and the step offers no *Undo* again: the library has changed since, what it did undo before the refusal stays undone, and another press would fail on that first — as ⌘Z drops a step that fails.
    - The card's *Undo* is held by the page's one-request-at-a-time rule like ⌘Z: pressed while another of the page's actions is in flight it does nothing and stays offered, and while it runs the page's own actions wait.
- **The list follows the agent.**
  - On every `tool_result` that carries `library`, and once more as the turn ends (`turn_done`, `turn_error`), the page reads its library again.
  - It reads once for each batch of frames the stream brings, so a reopened card replaying a long turn's changes reads it once, not once per change.
  - The rows the records name that sit in the open folder light up together for a moment, with the light a row revealed by `/files?document=` gets (§ Files, *A file can be linked to*).
  - A download or a conversion reads it again too (`filed`).
- **Links to the library.** An answer's `[name](/files?folder=<id>)` and `[name](/files?document=<id>)` — the two forms the library prompt writes ([chat.md](./chat.md) § Library conversations) — are drawn as links with the `md-link` look, in the answers, a compaction's summary and a subagent's report.
  - They are followed in the same tab without a page load: a folder link opens that folder in the list, a document link reveals its row as the `?document=` address does.
  - Followed from the phone's sheet, the sheet closes so the list it leads to shows.
  - A click with ⌘, Ctrl, Shift or ⌥ held is the browser's, which opens the link's address in a new tab or window, as any link's.
  - Any other relative link stays text.
  - A section or block link (`#anchor`) is drawn as its plain text — its label, as a section link whose heading is gone reads — there being no document to scroll.
- **What the library mode leaves out.**
  - A diff card shows its diff without *Revert*, whose route is a document's.
  - An answer block's menu has *Copy* and no *Add to notes*.
  - The commands are `/new`, `/compact`, `/rename`, `/init` — the AGENTS.md of the open folder set up or brought up to date ([chat.md](./chat.md) § AGENTS.md) — and the reader's skills but the built-ins that work on a document (`document_only`, [api.md](./api.md)).
  - The panel's lines that speak of *this document* — the delete question, a history past its cap — speak of the library instead.
- **The page's keys stay the page's.**
  - The Files page's keys (§ Files, *The keyboard is Finder's*) never act on a key that comes from inside the card — Delete and ⌘⌫, ⌘Z, Esc, the arrows, type-ahead, ⌘A, ⌘C and ⌘V among them.
  - In Safari they also never act on a key that follows a press inside the card that left focus on the layout's `main` or the body, Safari not focusing a button it clicks. The page keeps whether the last pointer press was inside the card, and a press anywhere else on the page clears it.
  - A press in a surface laid over the page outside the app's own box — the card's reply toolbar, a menu or popover opened from it, a dialog, each teleported to the body — leaves it as it was, so *Copy* on an answer's selection or an item picked from the card's menus keeps the keys the card's.
- **Under the viewer.**
  - While a document is open in the result viewer over the page, the card is `inert`, its conversation and draft kept; the viewer's own Agent card is the one in use.
  - Two agent panels can then be mounted at once, so the composer's field and command-menu ids are built from `useId()`, each mounted panel's own.
- **Copy** goes through the catalog, en and zh-TW together (§ Rules), the zh-TW words the Files page's own: 複製, 建立副本, 丟到垃圾桶, 放回原處, 清空垃圾桶, 立即刪除.

The card is `components/FilesAgent.vue`, holding `ChatPanel` in library mode ([project-structure.md](./project-structure.md)).

## Result viewer

The result viewer opens from a document on `/files` (`GET /api/library/documents/{id}/result`), however the document was started. It also opens:

- from a PDF or an image kept as it is, which has no result yet and opens on its original (*Original and Markdown*, below);
- from a failed parse, which has none either and opens on its original with the failure said under the header (§ Files, *A failed parse opens on its original*).

**A full-screen dialog** (`UiModal size="full"`). Every other dialog in the app is a box over the page you were on, except the file viewer, which is this dialog's shell with the document's panes left out (§ Files). This one is not an interruption to a screen — it is the thing you came to read, and a 1040px box in the middle of a 27" display makes a document look like a receipt.

### The header

- **The header carries the filename and nothing else of the parse.** There is no `model · N pages · bbox format` line. There is no save status beside it while saves succeed; only *Not saved* is drawn there (§ Editing). The title is what a reader looks up at, and a line of pipeline facts under it is read once and then sits there on every visit.
- **The header is the reader's toolbar**, floating on the page as the iPad's is:
  - at the left, a round glass back button that closes the viewer (`UiModal back`);
  - the filename, centred;
  - at the right, one glass capsule of icon toggles — **Find**, **Notes**, **Agent** — and a **More** button (`ellipsis`);
  - between Find and Notes, an **Outline** button (`list-tree`), standing while the outline's ticks have no room beside the text (*Outline, collapse and the way back*, below).
  - On the Original view the capsule holds instead **Zoom out** (`minus`), the zoom level, **Zoom in** (`plus`), a rule, **Find** on a PDF, **Download** and More. An image has no Find. On a phone the capsule is **Download** and More alone. What the zoom controls do is [pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Zoom*, on a PDF, and [media-viewer.md](./media-viewer.md) § The image view, *Zoom*, on an image.
  - On the Markdown view the rule after the toggles is followed by **Download Markdown** (`download`), then More, as *Download* follows the rule on the Original view. It saves `…/export` ([api.md](./api.md)): the text as `.md`, or a `.zip` of it and its pictures. It first writes back an open block and waits for the saves, as More's file operations do, so the download holds the last edit; a save that fails stops it, and *Not saved* says why. It is drawn from the first paint, so the capsule keeps its shape, and disabled until the copy has loaded.
- Each of these is named by its label (the tooltip and the accessible name). A toggle that is on takes the accent tint (§ Design system).
- **More is disabled until the result has loaded**, since everything in its menu is the result, and a menu that grew under the pointer when the facts arrived would no longer fit where it was placed. A PDF or an image not yet converted, or a failed parse, has its facts from its row, so its More is enabled at once.
- **More opens `UiContextMenu` under the button.** On a PDF and an image its groups and their order are [media-viewer.md](./media-viewer.md) § The More menu, the same menu the file viewer opens:
  - first the facts as label/value rows (the menu's `facts`, below the design system's note):
    - for a parse: model, pages, bbox format, and the figure check once the result's figures went through one — how many passed it, or how many of them are unverified;
    - for a file while it is not converted or its parse failed: its *Kind*, on an image its *Dimensions* once they are known, then *Size*, *Date Added* and *Location*;
  - then **Original** and **Markdown** as a pair of `checked` choices (*Original and Markdown*, below);
  - on the Original view, on a phone, then the zoom group ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Phone*; [media-viewer.md](./media-viewer.md) § The image view, *Phone*);
  - then **Rename**, **Duplicate**, **Show in Files** and, after a rule, **Move to Trash**, the Files page's own operations on the open row, on both views of a converted document; each first writes back an open block and waits for the saves ([media-viewer.md](./media-viewer.md) § The More menu);
  - on the Original view, last, **Open in new tab** (`external-link`, `…/file` or `…/original`), the file in the browser's own viewer (on a PDF, one that finds and prints in the whole file). An SVG has none, nor an image whose view has failed.
  - It is built when it opens and does not grow while it is open.
- **There is no JSON view.** The result's JSON is the API's contract (`…/result`), not something a reader switches to.
- A partial result still shows its progress note under the header (*A partial result is read page by page*, below): that is live state, not a fact.
- On a phone the header is the filename over a switch between the document, the notes and the agent instead (*On a phone and a tablet*, below).

### The document

- **It reads as a document, not as UI.** The prose is set on its own two sizes (`--text-read` / `--text-read-sm`) rather than the dense UI scale the rest of the app uses, because this is the one surface that is read continuously instead of scanned.
- **The column is 70% of the pane, centered**, until the reader chooses other margins (§ Body margins). On a very wide display that is wider than a typographer would set prose, and it is the width the reader asked for.
- **Markdown** is the default tab: one continuous scroll of the whole document.
- **The document itself never carries page labels**: a reader checking a transcription reads it as a document, not as a stack of pages.
- **The Markdown view offers no page navigation either.** The Original view of a PDF is the file's pages, and has its page indicator ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Page indicator*).
  - The page grouping is real — a figure's crop is addressed by the page it came from, and a page marker still splits the document's blocks — but it is the pipeline's fact, not something the reader steers by.
  - A reader finds a passage with Find and a section with the outline (*Outline, collapse and the way back*, below).
  - The agent says where it changed something by the section heading or the words it changed, never by a page number the reader has no way to see ([chat.md](./chat.md) § System prompt).
  - There is no column of page buttons beside the document: it would take the width of a column for a list most documents never need.
- **`app/lib/markdown.ts` turns the result's markdown into ordered blocks per page.** The `<!-- page: N -->` markers split pages. Within a page, each of these becomes a block:
  - `#`–`######` headings;
  - GFM tables in either form: the outer pipes are optional, so the separator row is what identifies one;
  - `-`/`1.` lists, including wrapped items and the number they start at;
  - `$$` display math, fenced on its own lines or with the dollars sharing a line with the formula — `$$x = 1 \tag{1.6}$$` is how most models write a numbered equation;
  - display math's LaTeX spelling `\[ … \]`, which GPT models write. The opener is `\[` alone on its line, or a line its first `\]` ends, so a reference line `\[87] A. Author …` stays prose and `\[x^2\] and \[y^2\]` is prose holding two formulas;
  - fenced code blocks, whose line breaks and indentation are their content;
  - table-of-contents runs (below);
  - `![fig](sightread://p…)` placeholders, with the caption on the next line;
  - `>` blockquotes (below);
  - a thematic break (`---`, `***` or `___` alone on its line). It is a page's footnote rule, so it is drawn as one: a short hairline at the start of the measure. It is never the setext heading CommonMark would make of `---` under a line, since a transcription's `---` is always the rule;
  - paragraphs.
- Parsing is client-side because the API returns the document as one markdown string ([parsing.md](./parsing.md) § Page markers).
- The format check reads a page's blocks by these same rules (`parsing/joins.py`, [parsing.md](./parsing.md) § Format check), so a change to them is made in both.

### Math

- **Math renders through KaTeX.** Prose, headings, list items, table cells and captions are split on `$…$` spans (`parseInline` in `app/lib/markdown.ts`):
  - a span opens on `$` + non-space and closes on non-space + `$`;
  - it never ends before a digit, so "$5 and $6" stays prices;
  - **the closer is the first `$` at brace depth zero**, not simply the first one: TeX nests math inside text, so `$\text{\sout{$E'_v$}}$` is one formula;
  - an escaped `\$` opens nothing.
- **The LaTeX spellings are math too**:
  - `\( … \)` — GPT models' inline math — with spaces inside allowed;
  - `\[ … \]` inside a line, only when what it holds reads as TeX (a backslash command, `^`, `_`, a brace or `=`), because `\[87\]` is how a markdown-escaping model writes the reference `[87]`;
  - a backslash that is itself escaped opens nothing.
- **Each span is typeset by KaTeX** (`app/lib/math.ts`). It renders with `throwOnError` **on** and the exception caught, so a failure falls back to the whole formula's source rather than KaTeX's inline red error text. The CSS and its bundled fonts ship with the app; nothing is remote.
- **Display `$$` blocks** are typeset the same way, in display mode. A block KaTeX cannot parse at all falls back to a verbatim `<pre>`, because wrong glyphs are worse than visible TeX.
- **Repairs are tried before that fallback, and only for a formula that already failed**: source KaTeX accepts is never rewritten. Three slips account for nearly every formula it rejects in a transcribed book, each with one unambiguous reading (`app/lib/math.ts`):
  - A block that is a single `aligned` environment with `\tag` on its rows — a numbered derivation, which TeX's one-tag-per-display rule rejects — is re-typeset as `align`, the same layout with a number per row. Rows the page left unnumbered get `\notag`, so `align` does not invent numbers for them.
  - A command with arguments used as a bare script (`V^\boldsymbol{\pi}`) gets the braces that were meant.
  - An equation printed across two lines and transcribed as two blocks, whose `\left\{` opens in one and `\right\}` closes in the next, gets TeX's own null delimiters (`\right.` / `\left.`), so each half compiles.
- The rendered inline span carries its original TeX in `data-tex`, and a display block carries its `$$…$$` source in `data-md`: what copy-as-markdown reads back.
- **A display block scrolls sideways only.** A tall formula — a `\begin{cases}`, a stacked fraction — expands the block to its full height instead of being handed a vertical scrollbar, because a formula is one object and half of it behind a scroll gesture is not a formula anyone can read.

### Other block and inline shapes

- **A table of contents keeps its lines.** Markdown joins consecutive lines into one paragraph, which is right for wrapped prose and wrong for a contents page: a book's `1.1 Sequential decision making . . . . . 13` lines arrive one per line with no blank line between them, and joined they read as one run-on paragraph of dots.
  - A run of lines in which any line ends in a dot leader and a page number (`. . . . 13`, `.....iv`) is therefore a `toc` block.
  - It has one row per line: the title on the left, the page number on the right.
  - The leader is drawn by CSS instead of printed as characters, so it fills whatever width the column has rather than wrapping.
  - A line of such a run without a leader (`**1 Introduction** **13**`, a chapter row) still splits off a trailing page number. One without any number is a title-only row.
  - Copy hands each row back as its source line, leader characters included (the leader element carries them in `data-src`), rows joined by single newlines as the model wrote them.
  - Find-in-document sees titles and page numbers, not dots.
- **Inline markdown renders as text, not source.** Within the same inline pass, these become real elements:
  - `**strong**`;
  - `*em*` / `_em_` — underscores only at word boundaries, so `usage_log` stays text;
  - `` `code` `` spans;
  - `<br>` line breaks;
  - `<sup>`/`<sub>`.

  Table cells like `**96.5**` and `UniVLA<br>(Ours)` read as the table meant them to, and a paper's author line `THYAGATURU<sup>1</sup>` as a name with its affiliation mark. GFM has no superscript syntax of its own and GitHub renders these two tags, so a model asked for GitHub-flavoured Markdown writes them whenever it does not reach for `$^{1}$`.
  - `<br>`, `<sup>` and `<sub>` are the only HTML tags read, and only bare (no attributes, any case). Every other tag stays visible text, because rendering a transcription's HTML is a sanitisation decision this parser does not make.
  - Nesting parses (`_**Abstract**_`, `**A<sup>1</sup>**`), and each rendered element carries its exact source in `data-src` for copy.
  - **Emphasis may hold math**: a caption `**Figure 1: … $8\times 8$ patches …**` or an abstract in `*…*` with `$k$` inside is bold or italic around its formulas. The math spans are found first and each stands in the text as one opaque run while the emphasis is read, so a `*` or `_` inside a formula still never opens or closes emphasis, and an emphasis marker outside one still pairs across it.
  - **Backslash escapes are consumed, not printed.** A transcription of a reference list arrives full of `\[87]`, and GFM says that is `[87]`: a backslash before ASCII punctuation makes the character literal and disappears itself, while a backslash before anything else (`C:\path`) is an ordinary one and stays. This is the one shape whose copy is not character-exact: an escape leaves no element to hang `data-src` on, so `\[87]` copies back as `[87]`, which re-renders identically.
- **A wide table scrolls by itself.** The prose column is a fixed fraction of the pane, so a table with more columns than that gets its own horizontal scrollbar (an `overflow-x` wrapper per table) instead of stretching the page or crushing its cells.
- **A blockquote is a block that holds blocks, one level deep.**
  - A run of lines each starting with `>` is one `quote` block.
  - Its content — every line with the `>` and one space after it removed — is parsed as blocks of their own (paragraphs, headings, lists, display math, code, tables).
  - It is drawn as `blockquote.md-quote`: the inner blocks inset by `--space-3` behind a 2px bar in `--edge`, at whatever text size the surface sets.
  - **One level**: a `>` inside a quote is that quote's text, as a nested list is one level (*Known limitation*).
  - A reader makes quotes — *Quote in notes* writes one (§ Notes), *Turn into* and `> ` make one (§ Editing) — so the parser reads what the editor can write. The notes are read by the same parser, and the editor's schema has the same node.
  - A quote round-trips byte for byte like every other shape, and copy hands it back as `> ` lines.
  - A heading inside a quote is quoted text, not a section of this document: the outline, collapse, section links and *Add context* do not see it.
- **Known limitation**: the parser is flat.
  - A nested list renders as one level: the items survive, the hierarchy does not.
  - A blockquote is one level deep, so a `>` inside a quote reads as that quote's text rather than a quote within it.
  - A code fence is closed by any fence rather than a matching one, so a `~~~` block containing a literal ``` line ends early.

  These are deliberate: this reads a known set of block shapes rather than implementing GFM, and every shape added so far has revealed the next one it does not know. Rendering the result through a real GFM parser is the alternative, and it is a dependency and sanitisation decision of its own rather than something to bolt on here. KaTeX for math and TipTap for editing (§ Editing) are the two such decisions already made — and the editor deliberately reads markdown through this parser, not through one of its own.

### Figures and inserted images

- **Figures render as the stored crop, centered in the column**, with the caption under them. A crop is narrower than the measure far more often than not, and left-aligning it hangs it off an edge the text does not share.
- The pipeline persists each figure's crop ([parsing.md](./parsing.md) § Figure crops). The viewer loads it from the document's figure route — `/api/library/documents/{id}/figures/{page}/{bbox}` — addressed by the page and bbox the placeholder already carries.
- **A figure keeps its own page.** Its crop and the placeholder copy hands back are read from the page its placeholder names (`sightread://pN/…`, kept on the `fig` block as its `page`), not from the page the block now sits in. Blocks move across page markers (§ Editing, *Moving blocks*), and a figure moved to another page must still show its crop rather than ask for one at coordinates on a page that has none. The parser reads a placeholder as a figure only when it names its page, so every figure block carries its own.
- **The caption under a figure is the caption the page carried and nothing else.** A figure the page gave no caption gets no caption line. The generated `figN` name and the bbox are addressing detail rather than something a reader was asked to read. Copy is unaffected: the figure's `data-md` still carries the whole `![fig](sightread://p…)` placeholder with its coordinates.
- **A figure the figure check could not confirm** (`check: unverified` in the result's `figures`, matched by page and bbox, so a moved figure keeps it; [parsing.md](./parsing.md) § Figure check) carries a short note under its picture, *Crop not verified*.
  - The note is chrome (`data-chrome`), so it is never copied, found or read as the document's text.
  - The crop stays as it is; the note only says the reader should judge it.
  - Beside it stands *See original* (*看原檔*), a text button that shows the figure's box on its page in the Original view, as the block menu's *Show in original* does (§ Editing, *The block handle and its menu*). It is not drawn when the original was not kept.
- **A crop that 404s** (a crop that failed) falls back to the dashed placeholder frame in the same slot: a result must not render as a grid of broken images. While a parse is still running that failure is provisional — a partial result can expose a placeholder a beat before the worker has written its crop — so each new snapshot forgets past failures and retries, and only a failure that outlives the final result stays a placeholder.
- **An inserted image renders as a figure does**: centered, its caption under it, the dashed frame when it cannot be loaded.
  - It is the reader's own picture rather than a crop: `![alt](figures/img-<hash>.png)` with an optional caption line (`img` blocks, [workspace.md](./workspace.md) § Inserted images), loaded from `/api/library/documents/{id}/images/{name}`.
  - The parser reads only that shape as an image — `figures/img-`, sixteen hex digits, `.png` or `.jpg` — so a URL in a document, typed or written by an agent, stays text and nothing is fetched from elsewhere.
  - Copy hands the line back. The alt text is not drawn; the caption is.

### Find and copy

- **The find bar floats over the document and never reflows it.** It is absolutely positioned inside the pane, so opening it leaves every line of text exactly where it was: a reader who opens a search to find the paragraph they are looking at must not have that paragraph move first.
- **Ctrl+F finds in the document.**
  - The header's Find button opens a find bar over the document. Ctrl/Cmd+F does the same while the viewer has focus, and the browser's own find is suppressed only there: the viewer is a scroll region inside a dialog, and the native bar cannot reach into it usefully.
  - Enter and Shift+Enter step through the hits, and the counter reads `n / total`.
  - Escape closes the bar without closing the dialog.
  - A hit inside a collapsed section counts like any other, and becoming the current one expands that section, so stepping never lands on text the reader cannot see.
  - Matches are painted with the **CSS Custom Highlight API**, not by wrapping hits in `<mark>`: the rendered document is never rewritten, so the `data-src` / `data-tex` sources copy-as-markdown reads back cannot be cut in half by a search.
  - Every hit takes the accent as a wash and the current one takes it solid (`--find`, `--find-current`).
  - A browser without the API still steps and scrolls through the hits, just without the paint.
  - A match may span elements — a phrase running through a bold word is one hit — because the search runs over the document's text with an offset map back into its nodes, not node by node.
- **Two things find deliberately does not search:**
  - KaTeX subtrees: a typeset formula is a tree of per-glyph spans plus a hidden MathML twin, and searching it yields fragments and doubled hits.
  - The viewer's own controls drawn among the blocks — handles, collapse chevrons, fold notes, backlink markers, the drop line (§ Editing, § Notes).
- **The Original view of a PDF has its own find**, in the same bar (`ViewerFindBar`), over the file's own text ([pdf-viewer.md](./pdf-viewer.md) § Stage 2: find and the jump to the original). The Find button and Ctrl/Cmd+F open whichever belongs to the view that shows. An image's Original view has none, and Ctrl/Cmd+F is the browser's there.
- **The viewer's controls are `data-chrome`.** They are Vue-rendered siblings of a block's rendering, never written into it, and each carries `data-chrome`, which every walk over the rendered text skips: find's, copy's serializer, the selection the agent reads, `selectionEdge`, locate's and a block link's first words. They are not the document, and *4 blocks collapsed* must never be a hit, a copied line or a passage's text. Find's `MutationObserver` ignores a mutation that only adds, removes or changes `data-chrome` elements, so a handle drawn and taken away under a moving pointer does not rescan the document.
- **Ctrl+C copies markdown.** A `copy` listener on the document pane serializes the selection back to markdown (`app/lib/copy.ts`):
  - pipe tables from the selected rows and cells;
  - headings at their source depth: the viewer draws two sizes, but `data-level` keeps the original `#…` count;
  - list markers;
  - `$$`/fenced blocks verbatim;
  - figure placeholders with their caption;
  - inline math from `data-tex`;
  - display math from its block's `data-md` — always the fenced form, whichever form the source used; it re-renders identically;
  - rendered emphasis/code/`<br>`/`<sup>`/`<sub>` from `data-src`;
  - a quote as `> ` lines over its inner blocks' markdown (`>` alone on a blank line).
- Blocks a collapsed section hides and `data-chrome` elements are skipped, so a copy across a fold copies what the reader sees.
- A selection inside one paragraph copies as the plain text it looks like. A selection inside a code or display-math block copies verbatim, line breaks and indentation kept. Anything structural copies as source a markdown editor will re-render.
- The serializer walks the cloned selection fragment, so a partial table selection yields a valid partial table.

### Partial and degraded results

- **A partial result is read page by page.** Files never shows a parse's result before every page has succeeded (§ Files; a failed parse opens on its original only), so a document is read whole. But the control plane answers with a partial result while a job runs ([api.md](./api.md) § Partial results (control plane only)), and a result read in the moment its parse finishes — the job still read as running, its result not yet there — is one. The viewer then shows:
  - the pages that exist;
  - a progress note in the header (`pages_done / page_count`);
  - a skeleton where the next page will land, rather than one spinner.

  It reads again until the result is whole. Nothing partial is ever cached.
- **A result that omits pages leads with a banner.** When `result.errors` is non-empty, the markdown view leads with a banner naming the missing pages: a degraded document must not read as a complete one. Only a result written before a failed page failed the whole job can list entries there. A new result never needs the banner: a parse with a failed page has no result to open (§ Files).

### Views and editability

- **Reading aids at once, block actions once the copy is editable.** The Markdown view adds two kinds of thing to the document:
  - The reading aids — the outline, collapsing a section and the way back after a jump (below) — are there from the first page shown, because they change nothing but the view.
  - Everything that acts on blocks — the handle and its menu, dragging, keyboard block selection and its undo, the selection toolbar, the slash menu, excerpts and backlink markers, links to a block (§ Editing, § Notes) — comes only once the document's copy is editable.
  - Until then, while the copy loads or when it cannot be read, the viewer is read-only, with no notes and no agent, and Ctrl+C already copies markdown.
  - Every rule of these that can be pure is, in framework-free `app/lib/*.ts` with vitest tests ([testing.md](./testing.md) § Frontend); the components only measure, draw and route events.
- **A markdown document opens straight onto its copy.**
  - It has no result to fetch (the result route answers 404 for it): the viewer reads `GET …/content` at once and is editable from the start, with the same blocks, notes, agent and reading aids as a parsed document.
  - It has no parse facts and no original, so More stays disabled — except on a phone, where it holds Find and Download Markdown (§ Result viewer, *On a phone and a tablet*) over the two views, Original disabled with its reason.
  - It has no figure route: a `sightread://` placeholder pasted in reads as the dashed placeholder.
  - **Pages it never had are not added.** `app/lib/markdown.ts` reads text before the first `<!-- page: N -->` marker as an unmarked first page and writes it back unmarked, so a document with no markers saves with none: an edit never puts `<!-- page: 1 -->` at the top of a reader's own file. A marker the reader types is a page like any parsed one.
- **Original and Markdown.** A PDF or an image has two views, chosen from the header's More menu.
  - **Original** is the file itself — a PDF in the app's own viewer ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, which holds everything the view does); an image in the image view ([media-viewer.md](./media-viewer.md) § The image view). It is read from `…/file` while the row is a file kept as it is, and from `…/original` once it is a parsed document ([api.md](./api.md)).
  - **Markdown** is the document.
  - Notes and Agent are hidden while the original shows, and so is everything the Markdown view adds. Find stays on a PDF's original and searches the file. The same menu's *Markdown* goes back to where the reader was in the document, and *Original* back to where the reader was in the PDF ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Layout and scrolling*).
  - **A PDF or an image not yet converted** opens on Original and has nothing else to show. Choosing *Markdown* there opens the *Convert to document* dialog over the viewer (§ Files), and the document opens on Markdown by itself when the parse succeeds.
  - **A failed parse** opens on Original too, whatever was remembered and whatever a block link names, with *Markdown* disabled and *Once a retry succeeds* beside it: there is no document until a retry succeeds (§ Files, *A failed parse opens on its original*).
  - **A converted document** opens on the view it was last read in: the row's `view`, written by `PUT …/view` each time the reader switches, never by the opening itself. Until it has been switched once, it opens on the reader's default from Settings › Preferences (`default_view` in `GET /api/me`, Markdown unless changed).
  - **A parsed document whose original was not kept** (`original: false` in the library read — a workspace at its quota when the parse ended, [workspace.md](./workspace.md) § Layout) opens on Markdown whatever was remembered, and *Original* in its menu is disabled with the reason under it.
  - **An image the parse agent does not accept** (a GIF, say — `accepted_media_types` in `GET /api/me`) opens on its original all the same, with *Markdown* disabled and the reason under it.
  - **A block link** (§ Files, *A block can be linked to*) opens a converted document on Markdown whatever it remembers, since it names a place in the document. A PDF or an image not yet converted opens on Original all the same: it has no document to name a place in.
  - **A markdown document** has Markdown alone.

### Outline, collapse and the way back

Three reading aids, editable copy or not. None of them writes anything. All three answer the same need: finding a place in a long document that has no page to steer by.

#### The outline

**The outline floats; it never takes width.** It is a column of short ticks, one per heading, at the document pane's left, over the gutter, so the document's shape and the reader's place in it read at a glance and cost nothing.

- **The ticks.** 8px from the pane's left edge, centred top to bottom in the room the ticks fit (*The ticks fit the pane*, below). A tick is 16px wide for a `#` or `##` heading and 10px for `###` and deeper, 2px high and 8px apart, the ticks centred on one another. They are drawn in `--edge`, the current section's in `--ink`.
- **The whole is a `nav`** named *Document outline* (*文件大綱*).
- **The pointer resting about 150 ms on the ticks opens the panel** over them. Not at once, so a pointer only crossing the gutter on its way to a handle does not throw a panel over the text.
- **The ticks and the panel are one hover region.** The pointer leaving both closes the panel after a short delay (300 ms); coming back to either within it keeps the panel open. While the panel is open, the column of the ticks' width from the pane's top down to the end of their room belongs to the region too, so a pointer moving from the ticks up into a panel that ends above them never closes it on the way.
  - That is a mouse's or a pen's region. A finger leaves it each time it lifts or starts scrolling the panel, so on a touch screen the panel closes as a menu does: by a press elsewhere, Escape or focus leaving.
- **The panel** is the menu surface (§ Design system), 264px wide, `--radius-menu`. It enters as the find bar does, with opacity and a 4px slide from the left over `--duration-fast` (none under `prefers-reduced-motion`). It holds a faint header *Outline* (*大綱*), then a row per heading.
  - A row is one 30px line cut with an ellipsis, the whole heading its tooltip. A `###` row is 12px further in and in `--muted`.
  - The current row, whatever its level, is semibold in `--ink` with a 2px `--ink` bar at its left (`aria-current="location"`).
  - Hovered or holding focus, a row fills with `--fill-weak`, not the accent: it holds two more buttons, and an accent fill would claim the whole row is one action.
- **The panel stands where the cards stand.** It opens at the rail's left, over the ticks, with its top at the pane's top — the top the notes and agent cards share, since the columns give the pane and the cards one top. It runs at most down to where the cards end, the cards' 16px margin above the pane's foot. So a long outline lines up with the notes card top and bottom, scrolls inside itself and opens scrolled to the current row, while a short one ends early. Its geometry is the pane's, not a card's, so it holds with the notes card closed and on History.
- **For the keyboard the ticks are one button** (*Outline*, `aria-expanded`).
  - Focus on it alone opens nothing, so a reader tabbing past it into the document does not get the first lines covered.
  - Enter, Space or ↓ opens the panel with focus on the current row.
  - The rows are buttons in a list; Tab moves through them and their actions, and the panel stays open while focus is inside it.
  - Escape closes it and returns focus to the button, where it stays closed. Tab past the last action, or a press elsewhere, closes it as focus leaves.
- **A row's click is a jump.** The heading lands near the pane's top (`LOCATE_MARGIN_PX`, as a section link lands), any collapsed section holding it expands first, and the way back is set (below). It is not washed: the reader picked it by name, and it lands where their eye already is.
- **Row actions, once the copy is editable.** On hover or focus a row shows two icon buttons, 24×24 with 15px glyphs in `--faint` that turn `--fill` and `--ink` when hovered. Each opens the agent column (§ The agent panel, *Asked from the document*).
  - **Translate this section** (*翻譯這一節*, `languages`; `ask({section, command: 'translate', send: true})`), shown only when a user-invocable `translate` skill exists.
  - **Add to the Agent’s context** (*加入 Agent 脈絡*, `message-circle-plus`; `ask({section})`).
- **The current section** is `currentSection()`: the last heading above a third of the pane. It is the rule the composer's *Current section* uses, so the two never disagree. It is recomputed on scroll in a frame callback.
- **Drawn only where it fits.** The ticks are drawn when the document has at least two headings (one heading has no shape to show), and when the gutter left of the column has room for them beside a heading's own controls — its chevron, and once the copy is editable its handle — about 40px past them. Otherwise the ticks are not drawn. The layouts under 900px never have that room (*On a phone and a tablet*, below). A thing that floats over the gutter must never cover what the gutter already holds.
- **Where the ticks do not fit, the header carries the outline**. A narrow window, the tablet layout and *Body margins* at *None* or *Narrow* leave the gutter too little room.
  - While the document has at least two headings and the gutter is short of the room above, an **Outline** button (*大綱*, `list-tree`, `aria-expanded`, `aria-controls` naming the panel) stands in the header's capsule after Find.
  - It opens **the same panel** — the faint header, a row per heading, the row actions, the current row — under the button: its right edge at the button's, 8px below it, held inside the window with 8px to spare, and running at most down to 16px above the window's foot, where the cards end. It is the panel a pointer would open from the ticks, so it is the menu surface and slides in the same way.
  - A press opens and closes it, as More does; it is not a hover region. A click opens it with focus left on the button. Enter, Space or ↓ on the button opens it with focus on the current row, and ↓ on the button while it is open moves focus there.
  - Escape, a press elsewhere, focus leaving the button and the panel, a jump and a row action each close it. Focus that was in the panel goes back to the button, as a menu's does; a row action sends it on to the composer.
  - On a phone the header has no capsule for it: the filename is the button, and the panel opens across the window (*On a phone and a tablet*, below).
  - **The ticks and the button are never both drawn**: one gutter test decides, and it is taken only once the first page is laid out, so neither shows for a frame before the other.
- **The ticks fit the pane.** Their room runs from 24px under the pane's top down to where the pieces at the pane's foot begin — 8px above the hint bar, the pill or the status note, or 24px above the pane's foot while it holds none. They never run under those pieces.
  - The rail is centred in that room, one position derived from the pane rather than a fixed offset from its top. So a short outline sits beside the middle of the text the reader is looking at instead of in a corner, and a full one fills the room from end to end. As pieces come and go at the foot the room changes, and the rail is centred in it again.
  - Each heading has its own tick while they fit 8px apart. Past that the gap closes, down to 2px. Past that only the `#` and `##` ticks are drawn, the current one being the tick of the `#` or `##` heading the current section falls under. A document with more top-level headings than even that holds draws the `list-tree` glyph in their place, the same button.
  - The ticks are a glance at the document's shape, not a list — the panel lists every heading and scrolls — and packed tighter they would be a texture rather than a shape.
  - What the pointer rests on is the ticks' own box, or the glyph's, never the whole gutter.

#### Collapsing a section

**Collapse hides a section; it is a view, not an edit.**

- **The chevron.** Each heading has a chevron in the gutter just left of its text: a 24×24 button named *Collapse section* / *Expand section* (*收合這一節* / *展開這一節*, the block menu's labels) with `aria-expanded`. It shows `chevron-down` while open and `chevron-right` while collapsed, and is filled with `--rail` and inked when hovered.
- **When it is drawn.** On hover or focus within the heading. Always on a touch screen (`hover: none`), which has no hover and, while the copy is read-only, no focus to give. Always while collapsed, so a fold is never invisible.
- **Under 900px the gutter holds one control, not two.** A heading's handle takes the chevron's place only while the heading is open in its editor, selected, moving or has its menu open — which is how a touch screen reaches a handle anyway (§ Editing) — and the chevron has it the rest of the time. On a phone the document keeps a 32px side padding, the room a 24px chevron needs.
- **What it hides.** The heading's section: the blocks after it up to the next heading of the same or a higher level, across page markers — the extent `sectionSource` reads.
- **The fold note.** Under a collapsed heading a fold note in `--text-sm` and `--faint` reads *4 blocks collapsed* (*已收合 4 個區塊*), comments not counted.
  - The note is itself a button, named for what pressing it does: *Expand section, 4 blocks collapsed* (*展開這一節，已收合 4 個區塊*).
  - Since it goes away as it expands, focus moves to the heading's block (while the copy is read-only, to its chevron) rather than falling to the page, where the next Escape would close the dialog.
- **Nothing is written into the document.** The collapsed headings are remembered in the browser (`localStorage`), per document, by their slugs, which survive the edits that move indices.
  - Slugs the document no longer has are forgotten once it has loaded whole, never from a partial result, which lacks the pages still to come.
  - Only the most recent 100 documents are kept, since `localStorage` is small and shared by everything the app keeps there.
- **Hidden blocks are `[hidden]`**, as the blocks an open editor holds are, so `.block` must never be given a `display`: an author `display` outranks the attribute, and collapsed and held blocks would both show.
- **What the reader cannot see is never acted on unseen.**
  - Keyboard block selection and the editor's arrow navigation skip hidden blocks (`neighbour()` steps over them).
  - A drag selection never opens an editor holding one (§ Editing, *Selecting is editing*).
  - A copy across a fold copies what is visible.
  - Deleting a collapsed heading expands its section first and deletes the heading alone (§ Editing).
  - Backspace at the start of a block whose previous block is hidden — the heading after a fold — expands that section before it joins, so the join happens in sight.
  - An emptied block hands its caret back to the previous visible block, never into a fold.
- **Nothing moved or typed disappears into a fold.** A section runs to the next heading of its level, so whatever lands after a collapsed section's last hidden block is inside it. That is where *Move down* past a fold puts a block, and *Move up* over the heading that follows one, and a drop on a collapsed row's lower half, and Enter at the end of a collapsed heading's own editor.
  - When a move, a drop or an edit puts a block there, the section expands as it lands, so the reader keeps sight of the block and of focus.
  - A heading of the section's level or higher ends the section, so one moved there lands outside it and keeps its own fold.
- **What leads into a fold opens it.** Each of these expands the section holding the target: a find hit becoming current, an outline row, a section link, an excerpt's locate, a block link, and an agent edit that changes a block inside a collapsed section. An agent edit is placed by comparing the reloaded blocks' sources with the ones before the reload.
  - **They open the view, not the memory.** What is remembered is what the reader set with the chevron, the fold note and the block menu. So the next time the document opens it shows the reader's folds as they left them, however many a find or a long translation opened meanwhile.
- **A fold follows its heading through an edit.** Repeated headings are numbered in document order — *Exercises*, `exercises-1`, … — so deleting, moving or adding one, or renaming a heading, changes the slugs after it. A fold kept by slug alone would move to another chapter or spring open as the rename is written back.
  - So whenever the shown document changes — a block action, an edit, an undo, the agent's edit — the viewer pairs the blocks before and after (`followBlocks`):
    1. The blocks both versions open and close with keep their order.
    2. Between them, a run moved past another is the same blocks rotated.
    3. Anything else was replaced, and its headings are kept by their source, in order, a renamed one paired with the new heading between the same two kept ones where as many came as went.
  - Each fold, remembered and shown alike, moves to its heading's new slug. One whose heading is gone is dropped. One whose heading the document before did not hold yet — nothing loaded, or a page still to come — stays as it is, kept or forgotten once the document has loaded whole.
  - Text alone cannot tell twins apart where one is deleted right before the other, and a document opened after an edit the viewer never saw has only its slugs to go by. There a fold can land on a repeated heading's twin, and that costs the reader one click.
- **Where the chevron goes.** Once the copy is editable it sits between the heading's text and its handle, so a heading's handle is further out than a paragraph's.
  - Where the gutter has no room for both — the layouts under 900px and *Body margins* at *None* — the chevron and the handle take turns in one slot, as above, and collapsing is also the block menu's and the fold note's.
  - While the copy is read-only there is no handle, and the chevron is drawn wherever its own 28px fit.
  - Once the copy is editable the chevron is not a tab stop, since the block menu has the same item and each block stays one tab stop. While it is read-only, with no menu, it is.

#### The way back after a jump

A jump — an outline row, a section link in an answer, an excerpt's link in the notes, a block link — moves the reader somewhere they did not scroll to, and the place they left is the one most often wanted next. So after one a pill at the bottom center of the pane offers it.

- **The pill.** 32px high, `--radius-full`, the menu surface, `--text-sm`. It holds the `corner-up-left` glyph, its text and its key in a `Kbd`: ⌘[ (Ctrl+[ elsewhere, `aria-keyshortcuts`).
  - The text is *Back to “1 Introduction”* (*回到「1 Introduction」*) — the section the reader was in before the jump, by the same `currentSection()` rule — or *Back to the top* (*回到開頭*) above the first heading.
  - Its heading is cut with an ellipsis so the pill stays inside the pane, at most the pane's width less `--space-8`, the whole text its name.
  - On a coarse pointer the `Kbd` is not drawn, since it would name a key the reader has no keyboard for.
- **Going back.** Its click or its key restores the reading position from before the jump and hides the pill. A pill pressed hands focus to the block at the restored position, since the control that held it is gone. That position is kept as the block at the pane's top and how far into it the reader was, not a raw `scrollTop`, since the jump may have expanded a section above it.
- **Replaced and hidden.** The pill is replaced by the next jump, pointing back to where that one started. It hides when the reader scrolls back near that place themselves (within a third of the pane's height), switches to Original, or closes the viewer.
- On a phone a jump made from the notes or the agent offers that pane instead (*On a phone and a tablet*, below).
- **A jump to the original has the same pill**, at the foot of the Original view: *Show in original* and a figure's *See original* leave the Markdown view, and the pill goes back to it ([pdf-viewer.md](./pdf-viewer.md) § Stage 2: find and the jump to the original, *The jump from the document*).
- **One step, no history**: a back stack would be a second navigation system for a document that has none, and the step that matters is the last one.
- A backlink marker scrolls the notes, not the document, and sets none (§ Notes).
- **The viewer takes ⌘[ from the browser for as long as it shows the Markdown view**, pill or not, and on the Original view while the pill shows: on Apple platforms it is the browser's Back, and a reader who has learned the key must not be thrown off the document by pressing it once too often.
- **The pane's foot.** The pill shares it with the hint bar and the status note (§ Editing). They stack upward — the hint bar lowest, then the pill, then the note — and never overlap. Alone, the hint bar stands `--space-4` above the pane's foot and the pill `--space-6`; stacked, each keeps `--space-2` from the one under it.

### Editing

The document is editable as soon as it opens; there is no mode to enter. What the viewer renders is the document's **editable copy** from the user's workspace (`GET /api/library/documents/{id}/content`, [workspace.md](./workspace.md)), not the parse result. The result stays the API's contract (`…/result`).

**Editing is in place, never in source** — the way Typora or Notion edit, not a textarea of markdown.

- Clicking a paragraph, heading, list, quote, table, display formula, code block or figure or image caption puts the caret where the click landed in that same block, drawn exactly as it was read.
- Selecting text by dragging opens it with the same text selected (*Selecting is editing*, below).
- A finger is the exception: its first tap selects the block and its second opens it (*On a phone and a tablet*, *Two taps to edit*, below).
- Underneath, the clicked block becomes a rich-text editor (`app/components/RichEditor.vue`, TipTap 3 over ProseMirror) styled with the same `md-*` classes the rendered block uses, so opening it moves nothing.
- Leaving it (blur, Escape, a click on another block) renders it again. A blur that follows a press on one of the viewer's own controls among the blocks is not a leave (*The block handle and its menu*).
- One editor is open at a time, because a parsed book can be thousands of blocks and one editor per block on load would be thousands of editors.

The editor's rules:

- **Markdown is typed, not shown.** The shortcuts turn into what they mean as they are typed:
  - `# `, `## `, `### ` start a heading, and so do `#### ` to `###### `.
  - `- ` or `* ` starts a bulleted list and `1. ` a numbered one.
  - `**bold**`, `*italic*` / `_italic_` and `` `code` `` become the styled text when the closing marker is typed.
  - `$x$` becomes a typeset formula.
  - `$$ ` at the start of an empty line becomes a display formula.
  - ```` ``` ```` becomes a code block.
  - `> ` at the start of a top-level paragraph becomes a quote — not in a list item or a table cell, which the parser reads as one line of text. Backspace at the quote's start lifts it back out.
  - `/` in an empty paragraph opens the slash menu (*The slash menu*, below).
  - Ctrl/Cmd+B, I and E do the same for a selection.
  - Backspace straight after a conversion undoes it, the editor's own undo for an input rule.
  - Superscript and subscript are marks as well (TipTap's own extensions), so an affiliation mark stays raised while its line is edited. Ctrl/Cmd+. and Ctrl/Cmd+, toggle them; nothing typed turns into one.
  - Lists stay one level — Tab does not nest — and so do quotes, whose schema node holds no quote of its own. The reason: the parser reads both flat (§ Result viewer, *Known limitation*), and a nesting the reader cannot see again after leaving the block is not an edit.
- **Selecting is editing.** A drag that selects text in the rendered document opens the blocks it covers as one editor, with the same text selected.
  - Delete or Backspace removes the selected text, typing replaces it and Ctrl/Cmd+B styles it.
  - The selection is still a selection, so Ctrl+C, the selection toolbar (*The selection toolbar*, below) and the agent's `selection` read it as they read one in the rendered document.
  - A selection made with a finger is the exception, and stays a read-only selection (*Two taps to edit*).
  - **The selection is carried into the editor by text position, not by screen point.** `selectionEdge` reads each boundary as three numbers:
    1. the block it lies in;
    2. the textblock within that block — a paragraph, a heading, a list item, a table cell, a code block's text, and these inside a quote, in reading order;
    3. the character offset within that textblock. An inline formula and a `<br>` each count as one character; a boundary inside a formula or a display block snaps to its nearer side.
  - `openSelection` hands the three numbers to the editor, which resolves them in its own document: it holds the same textblocks in the same order, because it was built from the same parse.
  - The screen point under each boundary (`posAtCoords`) is not resolved instead, because resolving it goes wrong wherever the editor draws a hair differently from the rendering — a formula typeset at another width, a table's cells. A drag across a table with formulas, or across paragraphs after one, would open with a different stretch of text selected than the reader made; the toolbar acts on that selection, so it has to be exact.
  - A single click still places the caret at its point, which is all a click has.
  - A selection spanning several blocks deletes across them as one document would, joining the first block's head to the last block's tail.
  - Only a run of rich-text blocks on one page opens. A selection that crosses a page marker, a contents page, a figure or a block a collapsed section hides stays a read-only selection: the first three because none has a place inside one rich editor, the last because an editor would show and change text the reader folded away.
  - Left unchanged, the run is written back as nothing; changed, the blocks it held are replaced by the editor's text.
- **A formula stays typeset while it is edited.** Clicking an inline or display formula opens a small floating TeX field beside it, on the context menu's floating surface (opaque, hairlined, rounded).
  - The formula re-renders on every keystroke, so the field is the source and the block is its live preview.
  - An inline formula's field is one line, `min(420px, 100%)` wide from the formula's left edge and held inside the editor.
  - A display formula's field spans the editor's width. Its text area opens one line taller than the TeX it holds, counted in the lines it wraps to there (three lines at least). It grows with what is typed, by the text's own scroll height, up to twelve lines or 40% of the window's height, whichever is less; past that it scrolls.
  - **The field opens under the formula, or above it** where the pane has no room below for the field at its tallest and more room above — the slash menu's rule (*The slash menu*, below). Above, it stands on its bottom edge, so it grows upward, away from the formula.
  - Where neither side has room for it at its tallest, its text area is held to the room on the side it opens to, as the slash menu is, so the line under it stays in the pane.
  - The side is chosen once, as the field opens, and kept while the reader types. After each re-typeset the field moves to the formula's new edge (a display formula grown taller pushes a field under it down) and never flips mid-edit.
  - A field that move takes past the pane's edge scrolls the pane just enough to bring it back in, never so far that its other edge leaves.
  - Under the text a faint line names the key that finishes, and wraps where the field is narrow: *Enter to finish* (*按 Enter 完成*) inline, *⌘↵ to finish* (*按 ⌘↵ 完成*; Ctrl+↵ off Apple platforms) for a display formula.
  - Enter (inline) or Ctrl/Cmd+Enter (display), Escape, or a click away closes it.
  - A display formula's `\tag` and every repair `app/lib/math.ts` applies are the viewer's, because the editor typesets through the same `renderTexHtml`.
- **Blocks behave as one document.**
  - Enter at the end of a paragraph starts a new one in the same editor; it becomes a block of its own when the editor closes.
  - Backspace at the start of a paragraph or heading joins it to the text block before it on the same page. Not across a page marker: one editor holds one page's blocks, and *Move up* is how a block crosses one (*Moving blocks*, below).
  - ArrowUp on the first line and ArrowDown on the last move into the neighbouring visible block, caret and all; a collapsed section's hidden blocks are stepped over.
  - Escape leaves the editor and selects the blocks it held (*Keyboard block selection*, below), so the keyboard keeps its place in the document instead of dropping it on the dialog.
  - A figure's image and a contents page are the exceptions. The image is not text (its caption is edited like any paragraph). A contents row's dot leader has no rich-text form, so a `toc` block opens as its lines in the prose face.
- **One parser, and only edited blocks are rewritten.**
  - The editor never reads markdown with a parser of its own: `app/lib/richdoc.ts` builds its content from `parseResultMarkdown` and `parseInline`. So what the editor shows is exactly what the viewer renders: `$5 and $6` stays two prices, `\[87]` stays `[87]`.
  - It writes the content back with a serializer of its own.
  - Every top-level node remembers the source it was built from and the canonical form of that source.
  - On the way back, a node whose canonical form is unchanged is written as its original bytes. Only a node the reader actually changed is written in the canonical form: one line per paragraph, `**` / `*`, `<sup>` / `<sub>` outside them, `-` / `1.`, fenced `$$`, pipe tables with `---` rules, `<br>` for a line break, `> ` before each line of a quote and `>` alone on its blank ones, and the characters markdown would read as syntax backslash-escaped.
  - That canonical rewrite of the edited block is the one normalisation editing makes. A block opened and left without a change is not written at all.
  - TipTap's own markdown package is not used: it is beta, and its parser disagrees with this one on dollars, escapes and tables.
- **Copy from inside an open block is markdown too**: the editor's clipboard text is the same serializer's output, so Ctrl+C reads the same whether the block is open or rendered.
- **No spellcheck.** The editor sets `spellcheck="false"`, block and notes alike. A parsed paper is full of names, acronyms and Chinese a browser dictionary flags on every line (Firefox underlines the whole open block), and the squiggles say nothing about the parse.

#### Writing back and saving

- An HTML comment that is not a page marker is a block of its own, kept in the source and drawn as nothing, so an edit elsewhere leaves it in the file.
- `app/lib/markdown.ts` keeps each block's source lines (`src`). `serializeDocument` joins the blocks and page markers back into the one markdown string the API stores.
- A round trip through parse → serialize is byte-stable for every shape the parser knows, laid out as a parse writes it: each page marker on its own line before its blocks, the blocks one blank line apart, no newline at the end.
- A copy spaced otherwise, which an agent's edit can leave, is written back in that layout by its first edit.
- A block emptied in the editor is deleted.
- A document with no block left to draw (none at all, or only comments, which draw as nothing) keeps a way back in: *Add text*, a control in the block's place. So the editable empty state is never the read-only one.
  - It is drawn once for the whole document, however many emptied pages its markers keep.
  - It opens an editor past the last page's last block; `appendBlockSource` makes its text a new block (page 1, for a document with no page).
- A page emptied of its blocks draws nothing: its marker stays in the file, and the blocks around it are the way in. So a move or a delete that empties a page — one that held only a full-page figure is common — leaves no dashed *Add text* where the reader saw a figure, at a page boundary they never see.

Saves are automatic and **silent while they succeed**:

- A debounce of 1.2 s after the last change sends `PUT …/content` with the `base_revision` the document was loaded at.
- The one-word status (*Editing*, *Saving…*, *Saved*, *Not saved*) is kept in a `role="status"` live region, but drawn only when it is *Not saved*: beside the title, in the danger colour, over the banner that gives the reason. A word that flips on every keystroke tells a sighted reader nothing an autosave has not already promised, and the one state that needs their attention is the one where it broke.
- A **409** of type `revision_conflict` ([api.md](./api.md)) reloads the content and tells the reader the document changed underneath them (another tab, or the agent). A block editor open at that moment is closed and its draft dropped, since the block it was editing may no longer be where it was; the notice says the document changed.
- A save that fails for any other reason keeps the reader's text as unsaved work — a reload replaces only what is saved — so nothing typed is lost to a reload in between.
  - The next edit retries it.
  - Closing the viewer retries it once more.
  - A save still in flight when the viewer closes and failing after it is retried once as well — once for the document and once for the notes, each on its own.
- The `edit` event of an open conversation reloads the content the same way, so an agent's edit appears in place.
- A reload that arrives while a save is in flight is noted and repeated once the save has settled, per file. The save's revision is older than the agent's, so the fetched text is newer than the save's answer; repeating it means the viewer never keeps a revision the next save would 409 against without having shown the change.

#### The block handle and its menu

**Every rendered block but a comment has a handle**, once the copy is editable (§ Editing).

- It is a 24×24 button with the six-dot `grip-vertical` glyph (16px, `--faint`), in the gutter left of the block's first line, 4px from the text, with `--radius` and a grab cursor.
- The viewer draws it inside the block's `div.block`, positioned against the block and beside its rendering rather than in it, with `data-chrome`, so copy and find pass over it (§ Result viewer).
- **It exists only where it can be used now**: on the block under the pointer, the focused block, the blocks in the selection, the block whose menu is open and the one being dragged.
  - It is drawn on demand rather than kept on every block at opacity 0. A column of grips beside every paragraph is the noise this reading surface refuses everywhere else, a screen reader would hear *Block actions* and a block's first words before every paragraph, and a book would carry a button per block.
- Hovered, it fills with `--rail-active`. While its menu is open it keeps that fill, with the glyph in `--ink`.
- Its name is *Block actions: {name}* (*區塊動作：{name}*), the name `blockName` gives (*Moving blocks*, below) — *Block actions: “An attention function…”*, *區塊動作：公式 (1)*. It carries `aria-haspopup="menu"` and `aria-expanded`.
- It is `tabindex="-1"`: each block stays one tab stop — the block itself — and the keyboard opens the same menu with ⌘/ (*Keyboard block selection*).
- The blocks an open editor holds get one handle, beside the editor's first line. Pressing it writes the editor back (`commitEdit`) and acts on the blocks the text became, found again by their source near where the editor was, as a click is (indices move on a commit).
- On a touch screen (`hover: none`) a handle is reached that way: a tap selects the block, which draws its handle, and a second tap opens its editor (*On a phone and a tablet*, *Two taps to edit*).
- A heading's handle sits beyond its collapse chevron (*Outline, collapse and the way back*).
- In the phone layout (§ Result viewer, *On a phone and a tablet*) the document's side padding is `--space-8` rather than `--space-10`: the room a handle and a backlink marker need and no more. A 20px gutter would push both off the pane.

**Pressing the handle reaches nothing else.**

- Its `pointerdown`, `mousedown` and `mouseup` stop at it, so neither the block's press handler nor the pane's `mouseup` (`onBlockClick`) sees them, and no editor opens under a menu.
- Its default is never prevented, because a prevented press starts no native drag and the handle is `draggable`; so the press may take focus.
- The viewer notes a press on any of its controls among the blocks (`data-chrome`: the handle, the chevron, the fold note, a backlink marker) on `pointerdown`, before the blur it causes. Safari focuses no button on a click, so the blur's `relatedTarget` cannot be trusted.
- An open editor's blur that follows such a press is not a leave, so nothing is written back or re-rendered under the press.
- The control's own action writes the editor back when it runs: the handle's click (`commitEdit`, then the menu) or its `dragstart`, and the chevron's, the fold note's or the marker's click.

**A click opens the block menu**; a press that drags moves the block instead (*Moving blocks*).

- The menu is `UiContextMenu`, named *Block actions* (*區塊動作*), beside the handle: to its right, top-aligned with the block, flipped up where there is no room below.
- Its first item is highlighted when the keyboard opened it (`focusFirst`).
- While it is open the block takes the selection's wash and is the selection, so it is plain what the menu acts on. The hint bar is not drawn for it, unless the keyboard made the selection.
- The handle of a block already in a selection opens the menu for the whole selection; any other handle opens it for its own block alone.
- A faint header names what it acts on: the block's kind — *Paragraph*, *Heading*, *Formula*, *List*, *Table*, *Code*, *Figure*, *Image*, *Quote*, *Contents*, *Rule* (*段落*, *標題*, *公式*, *清單*, *表格*, *程式碼*, *圖*, *圖片*, *引用*, *目錄*, *分隔線*) — or *3 blocks* (*3 個區塊*) for a selection.

The items follow in four groups under rules:

1. **Ask the agent** (`message-circle`), labelled by what it asks about: *Ask the Agent about this paragraph* (*問 Agent 這一段*), *Ask the Agent about this section* for a heading (*問 Agent 這一節*), *Ask the Agent about this formula* (*問 Agent 這個公式*), *Ask the Agent about this block* for a list, a table, code, a figure, an image, a quote, a rule or a contents run (*問 Agent 這一塊*), *Ask the Agent about these blocks* for a selection (*問 Agent 這些區塊*).
   - A heading adds its section as a section chip, exactly as *Add context* adds one (`ask({section})`, its text from `sectionSource`).
   - Anything else, a selection holding headings included, puts the blocks' markdown in the composer as the selection (`ask({selection})`).
   - Nothing is sent: the agent column opens if it was closed and the composer takes focus, because the question is the reader's to write. While a turn is running, focus stays on the block (§ The agent panel, *Asked from the document*).
2. **Translate** (`languages`), labelled the same way (*Translate this paragraph*, *this section*, *this block*, *these blocks*; *翻譯這一段*, *翻譯這一節*, *翻譯這一塊*, *翻譯這些區塊*), with `/translate` in mono where a shortcut sits.
   - It is the same request with `command: 'translate'` and `send: true`: sent at once only when nothing is running and the composer holds nothing else, otherwise left ready in the composer (§ The agent panel, *Asked from the document*).
   - It is offered only where `/translate` has something to translate: a paragraph, a heading, a list, a quote, a figure or an image with a caption, or a selection holding one of them. Never on a formula, code, a table, a contents run or a figure or image without a caption, which the translator leaves as they are ([chat.md](./chat.md) § Translation), since the item would start a paid turn that writes nothing.
   - It is shown only while the viewer's skills list holds a `translate`; hidden while the list loads and when there is none, since a command that may not exist is not offered. The list is `listSkills()` filtered on `user_invocable`, read when the copy becomes editable and again as each block or slash menu opens.
   - A menu shows the list as it was last read: a read that answers while a menu is open changes the next one, never the open one, for the reason the header's More waits for the facts (§ Result viewer): a menu that grew under the pointer would no longer fit where it was placed.
3. **Quote in notes** (`notebook-pen`, *引用到筆記*): the blocks' source as an excerpt (§ Notes, *Excerpts*).
4. **See the excerpt in notes** (`quote`, *看筆記裡的摘錄*), only in a block's own menu and only when the block carries a backlink marker: what the marker does (§ Notes, *Backlink markers*), here for the keyboard and the screen reader, which the marker — no tab stop — leaves without a route.
5. **Copy as Markdown** (`copy`, *複製為 Markdown*, ⌘⇧C): the blocks' source joined by blank lines — a figure's placeholder and caption included — to the clipboard as text, confirmed with *Copied*.
6. **Copy link to block** (`link`, *複製區塊連結*): a reference to the block, never a bare address.
   - It is the block's name as its handle names it (*“Routers, firewalls and load balancers…”*, *Formula (3)*, *Figure “…”*), linking to `/files?document=<id>&block=<anchor>` on the app's own origin and in the current locale (§ Files, *A block can be linked to*).
   - It is written to the clipboard as markdown (`[“…”](https://…)`) and as HTML, so pasted into a markdown file it is a citation; pasted into a rich text field, a link labelled with the words; pasted into this document's notes, a chip that locates the block (§ Notes, *Quotes and section links*).
   - For a selection, it is the reference of its first block.
   - Confirmed with *Link copied*.
7. **Show in original** (`file-search`, *在原檔中顯示*): the Original view at the block's page, a figure's box outlined ([pdf-viewer.md](./pdf-viewer.md) § Stage 2: find and the jump to the original, *The jump from the document*).
   - Not drawn for a markdown document. Disabled, with *Original not kept* under it, when the parse kept no original.
   - For a selection, it is the place of its first block.
8. **Turn into…** (`repeat`, *轉換成…*) with a chevron, opening a submenu (*Turning a block into another*, below).
9. **Move up** (`arrow-up`, *上移*, ⌘⇧↑) and **Move down** (`arrow-down`, *下移*, ⌘⇧↓), disabled at the document's first or last visible block.
10. **Collapse section** / **Expand section** (`chevron-down` / `chevron-right`, the chevron's own glyph for the state it changes; *收合這一節* / *展開這一節*), on a heading only.
11. **Delete** (`trash`, *刪除*), in the danger colour: removes the blocks. A collapsed heading is deleted alone — its section expands first — so nothing out of sight is removed.

The groups:

- Ask and Translate are the first group.
- The items that lead to the notes, the clipboard or the original are the second.
- Turn into, the moves and Collapse are the third.
- Delete stands alone under the last rule.

**A collapsed section is its heading, except to a move.** In a selection, a collapsed heading's row stands for the heading alone for every action but a move.

- *Copy as Markdown*, ⌘C, *Quote in notes*, *Ask*, *Translate* and *Turn into* take the heading line, as a copy across a fold copies what is visible.
- A move — the menu's, ⌘⇧↑ or ⌘⇧↓, a drag — carries the whole section, since what the reader sees as one row moves as one.
- *Delete* expands the section and removes the heading alone, so nothing out of sight is removed.
- On its own, a collapsed heading is asked about and translated as its whole section, by the section chip items 1 and 2 add for any heading.

**Focus after the block menu.** When the menu closes, chosen from or not, focus goes to the first of the blocks it acted on, found again by their source:

- After *Delete*, the block now in their place, as the Delete key leaves it (*Keyboard block selection*).
- After a move or *Turn into*, the moved or converted blocks.
- After *Collapse* or *Expand*, the heading.

The exceptions are the actions that move focus themselves:

- *Ask* moves it to the composer (§ The agent panel, *Asked from the document*).
- *See the excerpt in notes*, chosen from the keyboard, moves it to the notes.

What stays selected depends on how the menu opened:

- A menu opened from the keyboard, or over a selection the keyboard made, leaves those blocks selected, with the hint bar.
- A menu the pointer opened on a lone block leaves it focused and nothing selected, the selection having been only the menu's.

`UiContextMenu`'s own restore is not enough here. What had focus when the handle was pressed is often the editor that opening the menu wrote back, or the notes or the composer, where the ⌘Z the status note offers would undo something else.

**Every action that changes the document takes the path every edit takes:**

1. `commitEdit()` first.
2. The blocks are found again by their source.
3. The document is rewritten through the parse and `serializeDocument`, so everything else keeps its bytes.
4. Then it is saved.

So the 409 and the agent's reload treat a block action as any other edit, with one difference: **a block action is saved at once**, not after the typing debounce.

- It is one deliberate change rather than a run of keystrokes. The less time it waits, the less room an agent writing the document meanwhile — a translation writes for minutes — has to turn it into a 409.
- A save that meets a 409 drops the action with the notice that the document changed underneath, as unsaved typing is dropped, and its undo goes with it (*Undo and the status note*). The reader sees the document as it now is and can make the move again.

**A reload closes what was open over the blocks** — the block menu and its submenu, the selection toolbar and its skill list, a drag in the air — since the blocks they named may have moved. It keeps a block selection only where every one of its blocks is found again by its source.

#### Turning a block into another

*Turn into…* opens a submenu of these kinds, each with its markdown in mono where a shortcut sits:

| Kind | zh-TW | Markdown |
|---|---|---|
| **Paragraph** | *段落* | |
| **Heading** | *大標題* | `##` |
| **Subheading** | *小標題* | `###` |
| **Bulleted list** | *項目清單* | `-` |
| **Numbered list** | *編號清單* | `1.` |
| **Quote** | *引用* | `>` |
| **Display formula** | *公式區塊* | `$$` |
| **Code** | *程式碼* | ```` ``` ```` |

- **The current kind is checked.** A `#` heading checks *Heading*. A selection checks a kind only when every block in it has that kind.
- **Only the text kinds can be turned** — paragraph, heading, list, quote, formula, code. On a figure, a table or a contents run the item is disabled, since none of them has one text to carry over.
- **A selection turns each block it can** and leaves the rest as they are.

**A conversion is a pure function over a block's source** (`convertBlock(src, to)` in `app/lib/richdoc.ts`), built through the same parser and serializer as editing, so what it writes reads back as exactly the block it meant:

- Paragraph, heading and subheading turn into one another keeping their inline text — emphasis, formulas and all.
- A paragraph or a heading becomes a one-item list.
- A list becomes one paragraph (or heading) per item.
- A bulleted list turned numbered counts from 1, and a numbered one turned bulleted drops its numbers.
- *Quote* wraps the block's source in `> ` lines.
- A quote turned into a paragraph is unwrapped, its inner blocks becoming blocks again. Turned into a heading or a list it is unwrapped and each inner block turned as a selection's would be.
- A paragraph whose whole text is one inline formula becomes that formula as a display block. Any other text becomes a display formula whose TeX is the text as written (a list's items one per line, code's text as it stands).
- *Code* takes the block's markdown source as its text verbatim — a formula's `$$` and a quote's `>` included — because code is where markdown is shown rather than read.
- A formula or a code block turned into a paragraph becomes literal text, escaped so it reads back as the same characters. The exception is a formula, which keeps its `$…$` and so stays a formula, inline, its lines joined by spaces, since an inline formula cannot break a line.
- A formula or a code block turned into a heading or a list goes through that paragraph first.

Only the converted block is rewritten, in canonical form; the rest of the file keeps its bytes. A conversion to the kind a block already is writes nothing.

#### Moving blocks

**A move is a pure splice** (`moveBlocks(markdown, run, target, place)` in `app/lib/markdown.ts`: parse, splice, `serializeDocument`). A contiguous run of blocks goes before or after another block, and everything not moved keeps its bytes.

**Moves cross page markers**, because pages are the pipeline's fact, not the reader's, and ordering the document is the reader's.

- The markers stay where they were. A page a move empties keeps its marker and draws nothing, as any emptied page does (§ Editing).
- What a block still needs its page for travels with it: a figure keeps its own (§ Result viewer).

**A move steps over one visible item.**

- A comment travels with the block before it, so it is never stranded and never counted as a step. One at the head of a page, with no block before it there, stays put.
- A collapsed section is one item, so *Move down* steps past the whole fold — into the section, which runs to the next heading of its level, so the section expands as the block lands (*Outline, collapse and the way back*).
- Moving a collapsed heading moves its whole section, because what the reader sees as one row moves as one. An expanded heading moves alone, being one row.

After a move from the keyboard the moved blocks stay selected and in view. Every move says *Moved* (*Undo and the status note*).

**Drag to reorder.** The handle is `draggable`; dragging it moves its block, or the whole selection when its block is in one.

- **What is dragged.**
  - The drag image is a small card rather than the browser's screenshot of the block: the grip glyph and the block's first line, one line with an ellipsis, at most 280px, on `--paper` with an `--edge` hairline, `--radius` and the menu's shadow.
  - In the air the moving blocks stay in place at opacity 0.4, so the reader still sees what they picked up.
- **Where it lands.**
  - A **drop line** marks it: a 2px `--accent` line in the gap between two blocks, across the column, with an 8px ring (a 2px accent border on `--paper`) at its left end.
  - Before or after is the pointer against the hovered block's vertical middle. A collapsed section is one row here too.
  - A drop inside the moving run, or where it would move nothing, draws no line and does nothing.
  - The pane scrolls by itself while the pointer is near its top or bottom edge.
- **What a screen reader hears.**
  - A polite live region names the target as it changes — *Moving: drop before {name}* (*搬移中：放到{name}之前*) or *Moving: drop after {name}* (*搬移中：放到{name}之後*), so *Moving: drop after “3.2 Attention”* (*搬移中：放到「3.2 Attention」之後*).
  - The name is `blockName`'s (`app/lib/blocks.ts`), the one naming the handle uses too. It returns one of two things:
    - A bare label for a block named by its kind: a formula as *Formula (1)* (*公式 (1)*) by its `\tag` and *Formula* (*公式*) without one; a figure without a caption as *Figure* (*圖*) and an image without one as *Image* (*圖片*).
    - A block's words in the locale's quotation marks from the catalog (“…” in en, 「…」 in zh-TW), the ellipsis inside the marks when the words are cut: a heading's text, anything else's first words, a figure's caption's first words after *Figure* (*圖*), and an image's after *Image* (*圖片*).
  - The templates take the name as it comes and add no marks of their own.
- **What it carries.**
  - `dragstart` writes an open editor back first, so no editable surface is under the drag and the run is the document as it stands.
  - As on Files, `dragover` decides (`app/lib/dnd.ts`, a `block` claim; no `dragleave`).
  - The drag carries a custom type with the run, and the blocks' markdown as `text/plain`. Dropped on another text field — the composer, the notes — it inserts the markdown, as a copy and paste would.
  - The notes column is not a special target (quoting is the menu's job). The agent panel's drop zone, which answers to files only, stays down.
  - An answer block dragged from the agent panel carries the same type with no run, and one of its own. The document takes it as a copy on the drop line, never as a move (§ The agent panel).
- **Ending it.**
  - Escape, or a drop outside the document, cancels.
  - A copy's drop line whose drag ended out of the viewer's sight — its source gone from the page first, as an answer's block is when the answer is stored — goes at the next pointer move.
  - Touch screens do not drag. *Move up* and *Move down* in the menu are the single-pointer alternative a dragging movement needs (WCAG 2.5.7).

#### Keyboard block selection

Blocks can be selected as whole blocks — the run a move, a delete, a copy or a question acts on — from the keyboard, or by opening a block's menu. A selection is always one contiguous run of visible items, a collapsed section being one, and may cross page markers as moves do.

- **Entering.**
  - Escape in an open block editor closes it and selects the blocks it held — the blocks its text became — with focus on the first.
  - A block focused with Tab becomes a selection of one at its first arrow key, which selects it rather than moving past it, so the reader sees where they are before anything moves.
  - A block focused with Tab also becomes a selection of one at a block shortcut, which then acts on it.
  - Opening a block's menu with the pointer selects that block while the menu is open, without the hint bar.
- **The look.**
  - Selected blocks take `--block-selected` with `--radius`, drawn as a layer behind the block reaching 4px past it above and below and 6px to each side — the located heading's technique (a `::before` on the block), so the text does not move.
  - The focused block also has the focus ring when focus came from the keyboard.
- **Keys**, with focus on a selected block and no editor open:
  - ↑ and ↓ select the previous or next visible block.
  - ⇧↑ and ⇧↓ extend or shrink the selection from its anchor.
  - ⌘⇧↑ and ⌘⇧↓ move the selection one visible item (*Moving blocks*).
  - ⌘/ — and Shift+F10 and the ContextMenu key, the library's menu keys — opens the block menu for the selection at the focused block's handle.
  - Enter opens the focused block's editor with the caret at its end.
  - Delete or Backspace deletes the selection. Focus moves to the block now standing in its place (the one before it, at the document's end), selected as one so the keyboard keeps a place — or to *Add text*, when no block is left.
  - ⌘⇧C copies the selection as markdown. So does ⌘C while no text is selected — the plain key for a browser that keeps ⌘⇧C for its developer tools; with text selected, ⌘C copies the text.
  - ⌘Z and ⇧⌘Z undo and redo block actions.
  - Escape clears the selection and stops there rather than closing the dialog. With nothing selected, Escape closes the dialog.
  - A click anywhere else clears the selection.
- **Escape steps out one layer at a time** — editor, selection, dialog — and each layer's handler stops the key, since the modal's own Escape listens on `document`.
- **The hint bar.**
  - While a selection made from the keyboard exists, a bar at the bottom center of the pane — the menu surface, `--radius-menu`, `--text-xs` in `--faint`, each key a `Kbd` — reads *↑↓ Select · ⇧↑↓ Extend · ⌘⇧↑↓ Move · ⌘/ Menu · Esc Cancel* (*選擇 · 擴大選取 · 搬移 · 選單 · 取消* after the same keys).
  - A polite live region says *3 blocks selected.* (*已選取 3 個區塊。*) as the count changes.
  - It is a legend, not a control: it takes no pointer focus from the document, hides with the selection, and wraps on a narrow screen.
  - A selection made by the pointer has no hint bar — that reader has the menu.

#### Undo and the status note

**Block actions have an undo of their own.** Move, delete, turn into, drag and *Quote in notes* happen outside any editor, so no editor's history holds them. The viewer keeps its own:

- ⌘Z (Ctrl+Z), while no editor is open and focus is in the document pane, undoes the last block action. The file it changed, the document or the notes, is put back as it was before it and saved like any edit.
- ⇧⌘Z (Ctrl+Shift+Z, Ctrl+Y) redoes it.
- Undo and redo select what they put back in the document and scroll it into view, since an undone move can land off screen.
- A step on the notes scrolls the notes to it and washes it instead.

**A step undoes only while its file is exactly what the action left.**

- A change to a file that is not itself a block action — typing in a block or in the notes, an agent's edit, a reload — clears every step on that file, undo and redo alike. Putting text back over a change the stack never saw would silently undo that change too.
- A stale step is removed, never skipped.
- Steps on the other file stay, still in order: a move in the document can be undone after the reader has typed in the notes; an excerpt quoted before that typing cannot.

**What a step keeps** (`app/lib/blocks.ts`):

- Its file.
- The span the action changed — where it starts, the text it removed, the text it put there. A move is two.
- Hashes of the text before and after the action, which is what *exactly* is checked against: an undo against the text the action left, a redo against the text before it.

So the stack holds spans rather than copies of a book that may be 8 MiB.

**A document step starts from the file as `serializeDocument` writes it**, which the action writes anyway. On a copy spaced otherwise its first action rewrites the layout of the whole file, and a span over that would put back, select and scroll to every block. From the rewritten text, the span is the action's own blocks.

**At most 50 steps** per open document, far past any run a reader takes back, gone when the viewer closes.

**The status note.** An action with nothing else to show confirms in one short line at the foot of the pane — the hint bar's surface, centered, `--text-sm` in `--ink` — for about 1.6 s, in a polite live region:

| Note | zh-TW |
|---|---|
| *Copied* | *已複製* |
| *Link copied* | *已複製連結* |
| *Moved · Undo (⌘Z)* | *已搬移 · 復原 (⌘Z)* |
| *Turned into Heading · Undo (⌘Z)* | *已轉換成大標題 · 復原 (⌘Z)* |
| *3 blocks deleted · Undo (⌘Z)* | *已刪除 3 個區塊 · 復原 (⌘Z)* |
| *Already in notes* | *筆記裡已有這段摘錄* |
| *Undone* / *Redone* | *已復原* / *已重做* |
| *Couldn't copy* | *無法複製* |

- *Undo* is a text button. *Turned into* names the kind as *Turn into…* names it.
- A copy the browser refuses — the clipboard write rejected — says *Couldn't copy*, never *Copied*.
- **A note that carries *Undo* stays until the reader's next action, or for 8 s**, and the pointer resting on it holds it longer. On a touch screen it is the only way back, with no ⌘Z and no hover, and 1.6 s is too short to reach it after a delete.
- **Every document block action that changes the file carries it** — a move (from the menu, the keys or a drag), a conversion and a delete — because Safari on macOS is reported to take ⌘Z for its own *Edit › Undo* (*Undo Close Tab*) while focus is on something that is not a text field, a focused block among them, so the page never hears it. ⌘Z in a text field — an open block or the notes — reaches the page as everywhere. That is users' reports, not checked against a real Safari; on such a Safari the note's button is the way back.
- A move in the notes keeps its note without *Undo*: it is the notes editor's own history, which ⌘Z in the notes, a text field, takes back.
- Every counted string has its plural forms in the en catalog — *1 block deleted · Undo (⌘Z)*, *1 block selected.*, *1 block collapsed* — and one form in zh-TW.
- A plain Ctrl+C of a text selection stays silent, as copying is everywhere. The note is for the copies that otherwise show nothing — a block's and the toolbar's.
- It stacks above the hint bar and the return pill, never over them (*Outline, collapse and the way back*).

#### The selection toolbar

**A text selection gets a toolbar.** A non-collapsed selection in the document pane shows it: over rendered blocks, or inside the open block editor, which is where a drag usually ends up (*Selecting is editing*).

- **The look.** A glass capsule with 4px of padding (§ Design system), over the selection's first line and centered on it, flipped below the selection when it would leave the pane's top — under the selection's first line where the pane has no room for it under the whole selection. Its buttons are 32px capsules in `--text-sm`, an icon and a word each; a hovered button is on `--fill`.
- **The buttons**, in order:
  - **Ask the Agent** (*問 Agent*, `message-circle`).
  - **Quote in notes** (*引用到筆記*, `notebook-pen`).
  - **Copy** (*複製*, `copy`).
  - A rule.
  - **Skills** (`square-slash`, with its word: a list of skills is named as one, never hidden behind an ellipsis). It opens a list of the user-invocable skills under the toolbar, named *Run a skill on the selection* (*對選取執行 Skill*). Skills is shown only when there is a skill to list.
- **The skill list's rows.** Each row is the skill's glyph, its name in mono and its description, as in the slash menu. Each skill is sent with the selection and its command (`ask({selection, command, send: true})`). The name is never cut for the description: it keeps its width, up to most of the row, and the description takes what is left, ending in an ellipsis.
- **There is no Translate button.** `translate` is one of the skills, listed only when the selection touches a block it translates (*The block handle and its menu*, item 2).
- **It stays inside the pane.** Centered on the selection's first line, it is shifted to stay `--space-2` inside the pane's edges. Where it is still wider than the pane, as on a phone in English or on a narrower one in Chinese, its buttons drop their words, which stay their names, as the viewer's header does under 640px. On a coarse pointer it sits under the selection instead, the side the platform's own selection callout leaves free.
- **When it shows.**
  - On the pointer's release, never during a drag: a toolbar chasing a selection that is still being made is in the way of the drag making it.
  - Once a keyboard selection has stopped changing for about 300 ms, so it does not flicker under each Shift+arrow.
  - A press the browser takes over — a touch that turns into a scroll, or a long press that turns into the platform's own text selection (`pointercancel`) — counts as released, so a selection made by touch gets its toolbar as one made with a mouse does.
  - A press with another button — a right click, for the browser's own menu — neither hides it nor holds it: the browser's menu opens over it, and the toolbar is still there when that menu closes.
  - It follows the selection as the pane scrolls.
  - It hides when the selection collapses, the editor closes, or the selection leaves the pane.
  - It is drawn in the pane over the document, never inside the scroller, whose `mouseup` would otherwise take a press on it for a press on a block.
- **It keeps the selection.** Pressing a button does not move focus (`mousedown` is prevented, as on the agent panel's reply toolbar). An open editor therefore stays open until the action itself closes it or moves focus: an ask writes it back first and, unless a turn is running, moves focus to the composer (§ The agent panel, *Asked from the document*).
- **Its buttons are not tab stops.** The toolbar is a pointer surface; the keyboard reaches the same actions on whole blocks through the block menu, and copies any passage with ⌘C. A passage smaller than a block has no keyboard route to *Ask*, a skill or *Quote in notes*.
- **What it reads is markdown.**
  - Inside the editor, the selection's markdown is the editor's own clipboard serializer over its selection (`selectedMarkdown()`, which `RichEditor` exposes: `sliceToMarkdown` over its own selection).
  - Over rendered blocks, it is the fragment walk Ctrl+C makes, one function that `onCopy` and the toolbar both use (`selectionMarkdown`).
  - *Ask the Agent* puts it in the composer as the selection chip.
  - A skill sends it with its command (`ask({selection, command, send: true})`), once the save has answered (§ The agent panel, *Asked from the document*).
  - *Quote in notes* writes an open editor back first and makes the passage an excerpt in the section the selection starts in, as the document then has it: a heading renamed in the draft is named as renamed. Focus goes to the first block the editor became, where ⌘Z takes the excerpt back (§ Notes).
  - *Copy* writes it to the clipboard and says *Copied*.
- **The skill list is part of the toolbar.**
  - It is drawn under the toolbar's right edge, 300px wide or the pane's width where that is narrower, shifted to stay `--space-2` inside the pane, and flipped above the toolbar where the pane has no room below for it and more room above.
  - Like the toolbar's buttons it takes no focus (`mousedown` is prevented): the selection and an open editor stay exactly as they were while it is open, and the toolbar stays with them.
  - A second press on Skills closes it, and so does anything that hides the toolbar.
  - The passage a skill is sent is read at the moment its row is pressed, as the other buttons read theirs.
- **The notes have it too.** A text selection in the notes card (§ Notes) shows the toolbar in the card.
  - **Where.** Over the notes, never over the card's head, kept `--space-2` inside the card as the document's is inside the pane, following the notes' own scroll. It shows on either view of the document, since the notes are beside both.
  - **When.** Under the same rules: on the release, or once a keyboard selection rests. It hides on a press in the notes, on the selection collapsing, or on the notes closing.
  - **What it offers.** **Ask the Agent** and **Copy** only. *Quote in notes* is left out because the passage is in the notes already. *Skills* is left out because every skill acts on the document — `/translate` writes its translation into it ([chat.md](./chat.md) § Translation) — where a notes passage is not, so a skill sent one would start a paid turn that writes nothing. The notes' block menu leaves both out for the same reasons (§ Notes, *The menu*).
  - **What it reads.** The notes editor's own selection as markdown (`selectedMarkdown()`, the call the document's editor answers).
  - *Ask the Agent* puts it in the composer as the selection chip (`ask({selection})`). The notes keep focus when a running turn leaves the composer unfocused, since the toolbar took none.
  - *Copy* says *Copied* on the status note at the document pane's foot, where the notes' menu's copy says it.
  - **Its surface.** The notes card is a glass pane, so there the toolbar is the opaque menu surface (`--menu-surface`, `--menu-edge`, `--shadow-menu`), as the agent panel's reply toolbar is: nothing glass sits on glass (§ Design system).

#### The slash menu

**Typing `/` in an empty paragraph at the top level of an open block editor** — not in a list item, a table cell or a quote — opens a menu under the slash. So does a full-width `／` an input method commits there, which a reader writing Chinese may type in its place.

- **Its box.** It is the menu surface, 300px wide or the editor's width where that is narrower (`min(300px, 100%)`), held inside the editor as the TeX field is. It is at most about 432px high, with its own scroll. It is flipped above the line where the pane has no room below for it and more room above, standing on its bottom edge there, so a filter that shortens it keeps it against the line.
- **Focus stays in the editor.** The menu is a child of the editor's root, as the TeX field is, so focus never leaves the editor and the block stays open. It is a `listbox` named *Slash commands* (*斜線指令*), with a group for each header; the editor names its highlighted row as its active descendant, as the composer does for its command menu.
- **What follows the slash filters it.**
  - The conversions by prefix over keywords in English and Chinese alike, whatever the interface language: `/標` finds the headings, `/引` and `/quote` the quote. The keywords are matching data in `app/lib/slash.ts`; the labels come from the catalog.
  - The skills by `matchCommands`: `/tr` finds `translate`.
- **The filter is read only outside a composition.** Chinese is typed through an input method, and a keyword like 標 arrives only when it is committed; the keys before it (`ㄅㄧㄠ`, `biao`) match nothing. While a composition runs the menu keeps the rows of the last committed filter, and neither closes nor picks; the committed text then filters it.
- **Keys.**
  - ↑ and ↓ move; the first row is highlighted, since the menu opened from the keyboard.
  - Enter or Tab applies.
  - Escape closes it — only it, the editor stays open — and leaves the typed text.
  - Backspace past the slash, or a click elsewhere, closes it.
  - A committed filter that matches nothing closes it, and only a newly typed slash opens it again.
  - It has no footer of key hints: the keys are the ones every menu answers to.

Its groups:

- **Turn this block into** (*轉換這一塊*): Paragraph (`type`), Heading `##` (`heading-2`), Subheading `###` (`heading-3`), Bulleted list `-` (`list`), Numbered list `1.` (`list-ordered`), Quote `>` (`text-quote`), Display formula `$$` (`sigma`), Code ```` ``` ```` (`code`), Table (`table`) and, where images can be inserted (*Images*, below), Image (`image`). Each row is its glyph, its label and its markdown in mono where a shortcut sits.
  - Applying removes the typed `/query` and turns the empty paragraph into that block with the caret in it.
  - A display formula opens its TeX field.
  - A table is three columns with a header row and one body row, the caret in the first header cell.
  - Image opens the file picker, and the paragraph becomes the image once it has uploaded.
- **Skills · Run on this block** (*Skills · 對這一塊執行*): the user-invocable skills, read again as the menu opens, and *Loading…* until the first read has arrived, as in the composer's command menu.
  - Each row is its glyph, its name in mono after a slash, as the composer's command menu draws it (`/translate`), and its description.
  - The glyph is the action's own where the viewer has one — `languages` for `translate`, as on every other surface, `square-function` for `fix-math`, `image` for `check-figures` — and the composer's command glyph, `square-slash`, for any other skill.
  - Applying removes the `/query`, writes the editor back, and asks the agent with that command and the editor's text — its markdown, the emptied slash line gone — as the selection (`ask({selection, command, send: true})`), opening the agent column. It goes once the save has answered, under the rules every sending ask follows (§ The agent panel, *Asked from the document*).
  - The group is only in the document's block editor, and only when the editor holds text besides the slash line: there is nothing to run a skill on otherwise.
  - `translate` is listed only when that text holds something it translates (*The block handle and its menu*, item 2).

Anywhere else — a code block, a heading, a paragraph with text in it, the TeX field — `/` is just a character. The notes editor has the same menu with the conversions and *Image* only (§ Notes).

#### Images

**A picture goes into the document or the notes three ways**, all once the copy is editable:

- the slash menu's *Image* row (`/image`, `/圖片`), which opens the file picker;
- a paste of image files — a screenshot copied to the clipboard — into an open editor;
- image files dropped on the rendered document, on the drop line a dragged block draws (*Moving blocks*), or on the notes, between their blocks.

A paste that also carries text is the text's: a spreadsheet or a word processor puts a picture of what it copied on the clipboard beside the text, and the text is what was meant.

- **Each file is uploaded first** (`POST /api/library/images`, [api.md](./api.md)): PNG, JPEG, WebP, GIF or HEIC, at most `limits.image_max_bytes`, the size checked in the browser before it is sent.
  - It lands as one block per file, `![name](figures/img-<hash>.png)` (or `.jpg`), its name the file's without the extension.
  - While it uploads the editor says *Uploading image…* (*正在上傳圖片…*) in a polite live region.
  - A refusal is said on the status note (*Undo and the status note*): the server's message, or *The image is larger than {size}* (*圖片超過 {size}*) for a file the browser already knows is too large.
- **An image lands where it was put, whatever moved while it uploaded.** Its place is held by the blocks around it — the one it follows and the one it precedes, by their markdown, the nearest of several alike, compared without the spacing at their ends — and found again once the file is in.
  - What can move meanwhile: a drop's line is read after an open draft is written back, which may make that draft more blocks or fewer (a draft emptied away leaves the line where the block was, on its page); the reader may edit while the files upload; or the notes reload under their editor (an excerpt quoted, the agent's write).
  - A place at a page's edge stays on that page: before a page's first block is not after the last block of the page before.
  - An image whose editor closes before it has uploaded — the reader moved to another block, or closed the notes — still lands, in the document or the notes, where it was to go, as its own block action. Its place is the blocks around it in the editor, or around the editor in the document when it held no other.
  - In the document it waits while anything holds blocks by their place — another block's editor, a handle's menu, a drag, the selection toolbar — and lands once none does, after whatever closed the last of them has acted. The reason: landing writes the document, which would close the editor the reader is typing in, and moves every block after it down a place.
  - A block that held focus keeps it, found again by its markdown.
  - In the notes it goes in between their blocks, the rest of the text kept as written.
  - One still uploading when the viewer closes or turns to another document is not added, and the files after it are not sent. One already uploaded and waiting lands as the viewer closes.
  - Where neither neighbour is left it goes at the end.
- **The block editor stays open across the picker.** The file chooser takes focus from the page, which would otherwise read as the reader leaving the block. Until the picker answers — a file, or cancelled — a blur is not a leave, and focus comes back to the editor after it.
- **In an editor an image is one atom**, as a figure dropped into the notes is: the image and its caption drawn as the document draws them, the caret stepping over it and Backspace deleting it whole, its markdown kept byte for byte. Its caption is edited in the document, where a click on it opens the caption's editor as a figure's does.
- **The text never fetches.** The image's address is the document's route, built by the viewer from the name the line carries; nothing in the markdown is ever used as a URL.

### Notes

A card at the document's left holding the document's `notes.md`, toggled by the header's Notes button; on a phone a pane of its own (*On a phone and a tablet*, below).

- Whether the card is open is remembered in the browser (`localStorage`), across every document you then open and across visits.
- The notes are edited in place exactly as the document is (§ Editing): the same rich editor, the same typed markdown shortcuts, the same formula field, and the same rule that only changed blocks are rewritten.
- The slash menu is the document's, with its conversions and *Image* only: its skills are the document's, and the notes ask the agent from a block's handle menu (below) or from the selection toolbar (§ Editing).
- Unlike the document, the whole file is one editor, always open, since notes are short and written rather than read.
- An empty file shows a faint placeholder line.
- The notes are saved with the same debounce and `base_revision` rule, through `PUT …/notes`.
- A reload of the notes (another tab, the agent) replaces the editor's content only while nothing in it is unsaved.
- The card's head is its name, *Notes*, and a button that closes it. Under that there is no toolbar row: the rest of the card is the notes, where a text selection gets the selection toolbar with *Ask the Agent* and *Copy* (§ Editing, *The selection toolbar*).

#### The side columns keep a hierarchy of their own

The notes and the agent's answers draw three heading levels where the document draws two: the `md-side` class in `app/assets/css/markdown.css`, on the notes editor and on each answer.

- A `#` heading is the column's title, in the display face at `--display-sm`.
- A `##` heading opens a section: the UI face at `--text-base`, semibold, under a hairline rule (`--line`) with `--space-4` above the text. As the first block it has no rule, where a rule would only underline the column's top edge.
- A `###` heading or deeper is a label in the UI face at `--text-sm`, semibold, `--ink-soft`.
- List items sit `--space-1` apart rather than `--space-2`, so the gaps between sections are what read as structure.
- Only the side columns: the document keeps its two sizes, and a copy still hands each heading back at its source depth.

The document's two heading sizes are right at reading size and flat in a 320px column: there a `#` title, a `##` section and a `###` subsection would come out within a pixel of each other, each with the same gap around it as a list item.

#### Excerpts

*Quote in notes* — on the selection toolbar or a block's menu (§ Editing) — appends the passage to the notes as an **excerpt**: a blockquote of the passage, every line prefixed `> ` and blank lines `>`, then a paragraph that is only a section link to the section the passage is in — its heading's text and slug, the shape answers use:

```
> We suspect that for large values of $d_k$, the dot products grow large in magnitude, …

[3.2.1 Scaled Dot-Product Attention](#321-scaled-dot-product-attention)
```

- **Where it goes.** At the end of the notes' **Excerpts** section: a `##` heading reading *Excerpts* or *摘錄*, in either language whatever the interface's, case and spacing ignored, ending at the next heading of the same or a higher level.
  - Without one, the section is made at the end of the notes in the reader's language (`## Excerpts` / `## 摘錄`).
  - A reader's excerpts gather in one place they can find and move as a whole. A heading in the other language is still theirs, so a reader who switches language does not grow a second section.
- **What is quoted.** The passage's markdown: a selection's, or a block's source from the menu.
  - A passage before the first heading has no section: its link reads *Beginning of the document* (*文件開頭*) with the bare anchor `#` (`[Beginning of the document](#)`), which locate reads as the whole document.
  - Every quote within the passage is unwrapped first, and every figure or image in it is given as its caption, one with none left out. So the excerpt stays one level and holds only text: a `>` inside it would read as text, and a figure's placeholder inside a quote as a line of literal placeholder (§ Result viewer).
  - A passage that is only such a figure or image has nothing to quote, and *Quote in notes* is disabled.
- **Never twice.** An excerpt whose passage is already in the notes is not added again.
  - Already there means a blockquote anywhere in the notes whose whole text equals the passage, compared as locate compares.
  - Equal, not containing it: one sentence of a paragraph quoted whole can still be quoted on its own.
  - The section is not compared.
  - The existing one is scrolled to and washed instead, as a new one would be, and the status note says *Already in notes*.
- **Then the notes show it.** The notes column opens if it was closed, scrolls the excerpt into view and washes it once (700 ms, the located heading's wash, drawn as an editor decoration rather than written into the text).
  - The notes are saved like any notes edit.
  - The append is a block action the viewer's undo takes back (§ Editing, *Undo and the status note*).
  - It is appended to the notes' text, which the open notes editor takes as a reload of its source kept out of its own history (`addToHistory: false`; the steps before it map away across the replaced text). So its caret and its undo start over, and an excerpt has one undo, the viewer's, rather than two that disagree about it.
  - The reader is in the document at that moment, not in the notes.
  - On a phone the notes are another pane, so the reader stays in the document and the status note says the excerpt went in (*On a phone and a tablet*, below).

All of it — the excerpt's markdown, where it goes, the duplicate check — is pure, in `app/lib/excerpts.ts` (`excerptMarkdown`, `appendExcerpt`).

#### Quotes and section links in the notes

- **Quotes.** The notes editor's schema has the document's quote (§ Result viewer): a blockquote node holding blocks, one level.
  - `> ` at a line's start starts it; Backspace at its start lifts it out.
  - It is drawn as a 2px `--edge` bar on the left with a `--space-3` inset, at the column's text size.
- **Section links.** A section link anywhere in the notes — under an excerpt or not — is drawn as the answers' chip (§ The agent panel, *Section links*): the locate glyph and the heading on the rail surface, pressed (`--rail-active`, `--ink`) while the document shows what it located.
  - In the editor it is one inline atom (`sectionLink`) that keeps its markdown source byte for byte: the caret steps over it and Backspace deletes it whole, since half a link is neither a link nor the text it was.
  - `richdoc.ts` reads section links for the notes only (`parseInline` with `cites`). In the document a link stays the text it was: answers and notes are where links are read.
  - A click on a chip **locates**, and so does Enter with the chip selected, as Enter on a selected formula opens its field.
- **An excerpt's link stays a chip while its passage or its heading can be found.** An excerpt's link is a section link right after a quote.
  - The passage is the excerpt's own anchor; the heading only says where the search starts. So renaming a heading (an OCR slip fixed in *3.2.1 Scaled Dot-Product Atention*) leaves every excerpt under it working, as the markers leading the other way keep working.
  - Only when neither can be found is it drawn as the heading's plain text, the same atom, and a click on it does nothing. The matcher that draws the markers says which (`matchExcerpts`).
  - A section link with no quote before it follows the answers' rule: plain text once its heading is gone.
  - The *Beginning of the document* link (`#`) always resolves.
  - An excerpt's link paragraph sits `--space-1` under its quote, with its chip's glyph aligned to the quote's text, so the two read as one excerpt rather than a quote and a stray link.
- **A block reference is a chip too.** *Copy link to block* (§ Editing) pasted into the notes — the markdown link to this document's `/files?document=<id>&block=<anchor>` — is rewritten as the editor reads it to `[name](#anchor)`, the anchor as the address carried it, so the notes keep a reference and not an address.
  - It is drawn as a chip while the anchor still resolves (§ Files, *A block can be linked to*).
  - A click on it reveals the block as opening the link does: near the pane's top, washed, its fold opened, the way back set.
  - A link to another document stays the text it was.

#### A block dragged into the notes lands as blocks

The handle's drag (§ Editing, *Moving blocks*), or an answer block's (§ The agent panel), dropped on the notes inserts the blocks' markdown as whole blocks, rendered, between the notes' blocks — never into the middle of a paragraph, where dropped text would land as text.

- The blocks land before or after the block under the pointer, by its vertical middle, and at the end of empty notes.
- A figure arrives whole — its placeholder and caption, drawn in the notes as its crop from the document's figure route — and so does an inserted image.
- A page marker does not arrive at all.
- An excerpt still takes a figure or an image as its caption: a quote holds only text.
- The document keeps its block: a drop on the notes is a copy, and the notes are saved like any notes edit.

#### The notes' blocks have handles, and move by them

Only the notes card asks for this (`RichEditor`'s `blocks`); the Agent section's instructions and check editors, the same editor, have no handles. The card's left padding is `--space-8` (32px) rather than `--space-5`, a gutter for the document's handle (§ Editing, *The block handle and its menu*), drawn as an answer's is (§ The agent panel): the six-dot grip in `--faint`, 20×24, 4px from the text and level with the unit's first line, filled with `--fill` when hovered and while its menu is open, its glyph inked then.

- **What moves is a unit**: a top-level block — a paragraph, a heading, a whole list, a quote, a table, a formula, code, a figure or an image.
  - **An excerpt is one unit**: a quote right before a paragraph that is only a section link, the pairing `matchExcerpts` reads (*Excerpts*), has one handle and always moves, copies and is deleted whole, so a passage never parts from its link.
  - An empty line and a comment have no handle, having nothing to carry.
  - The units, the gap a drop lands in, the moves and the unit selection are pure over the editor's document (`app/lib/note-blocks.ts`).
- **One handle at a time**: on the unit the pointer is over or level with, and on the unit whose handle is pressed, whose menu is open, that is selected or that is being dragged.
  - With the pointer in the gutter, or in the gap under a unit, that unit stays, so the pointer on its way to the handle keeps it.
  - A change to the text hides the handle until the pointer moves again.
  - On a touch screen (`hover: none`) it is on the caret's unit while focus is in the notes.
  - It is a `div` with `role="button"`, draggable, `tabindex="-1"`, named *Block actions: {name}* (*區塊動作：{name}*) by `blockName` — an excerpt by its quote — with `aria-haspopup="menu"` and `aria-expanded`.
- **The drag** carries a type of its own (`application/x-sightread-notes-block`) and no `text/plain`, so the copy a document or answer block makes when it is dropped on the notes (above) is untouched and nothing else takes it: the document, the composer and other text fields ignore it.
  - Its picture is the document's drag card; in the air the unit stays in place at opacity 0.4.
  - The document's drop line — the 2px `--accent` line with its 8px ring — marks the gap it lands in: before or after the unit under the pointer by its vertical middle, midway between two units.
  - The gaps either side of the unit itself would move nothing, so they draw no line and a drop there does nothing.
  - A polite live region names the target as the document's does (*Moving: drop after {name}*).
  - Escape cancels.
- **A move** is one editor transaction — the unit deleted, then inserted at the gap — and one step of the notes editor's own history, so ⌘Z in the notes takes it back.
  - It is saved as any notes edit is, on the debounce with `base_revision`.
  - Focus returns to the notes with the caret at the start of the moved unit, and the status note says *Moved* (§ Editing, *Undo and the status note*), without an *Undo*, which belongs to the viewer's own stack.
  - Two lists that become neighbours stay two in the editor and may read back as one list on the next load, as markdown reads them; the move is still one undo.
- **The menu.** A click on the handle opens `UiContextMenu` beside it, named *Block actions*. Its header is the unit's kind as the document's menu names it (*Paragraph*, *Heading*, *List*, *Quote*, …) or *Excerpt* (*摘錄*). While it is open the unit takes the selection's look. **Its items are the document's menu's, in its groups, less what has no meaning in the notes** (§ Editing, *The block handle and its menu*):
  - First, **Ask the Agent** (`message-circle`), labelled by the unit's kind as the document's is: *Ask the Agent about this paragraph*; *about this section* for a heading; *about this formula*; *about this block* for a list, a quote, a table, code, a figure or an image; and *Ask the Agent about this excerpt* (*問 Agent 這段摘錄*) on an excerpt.
    - The unit's markdown goes into the composer as the selection (`ask({selection})`, § The agent panel, *Asked from the document*). A heading's goes with the units under it, to the next heading of its level or a higher one, as the document's heading asks about its section (`sectionMarkdown` in `app/lib/note-blocks.ts`). An excerpt's goes as its quote and link line, the shape the agent's prompt describes as an excerpt ([chat.md](./chat.md) § System prompt).
    - Nothing is sent: the agent column opens and the composer is focused, unless a turn is running, when focus goes back to the unit.
    - The agent is not told the passage is the notes' rather than the document's: a question about it needs no more, and a request to change it may send the agent to the document first.
  - Then, under a rule, **Locate in document** (`locate`, *在文件中顯示*), on an excerpt only, doing what a click on its chip does, disabled while the link is drawn as plain text; and **Copy as Markdown** (*複製為 Markdown*), the unit's source, confirmed with *Copied* in the status note (*Couldn't copy* when the clipboard refuses).
  - Under the next rule, **Turn into…** (`repeat`, *轉換成…*) with the document's submenu (§ Editing, *Turning a block into another*): the same eight kinds in the same order, the unit's kind checked.
    - Each conversion is `convertBlock` over the unit's markdown, read back as blocks in its place (`convertUnit` in `app/lib/note-blocks.ts`), so a paragraph in the notes turns exactly as one in the document does.
    - It is disabled on an excerpt, whose quote and link stay paired, and on a figure, an image or a table, which have no one text to carry over.
    - A conversion is one transaction and one step of the notes editor's own history, like a move, and is saved as any notes edit is.
  - Then **Move up** and **Move down** (*上移*, *下移*, ⌘⇧↑, ⌘⇧↓), one unit each, disabled at the first and the last.
  - **Delete** (*刪除*), in the danger colour, stands alone under the last rule. The status note says it as *1 block deleted*.
  - Not offered:
    - *Translate*, since `/translate` writes the translation into the document ([chat.md](./chat.md) § Translation), where a note's passage is not, and would start a paid turn that writes nothing;
    - *Quote in notes*, the unit being in the notes already;
    - *Copy link to block*, since only the document's blocks have an address (§ Files, *A block can be linked to*);
    - *Collapse section*, the notes having no folds.
  - When the menu closes on a choice or Escape, focus returns to the notes with the caret in the unit acted on — after a delete, the unit now in its place; after a conversion, the first block it yielded — or, when the keyboard opened the menu, with that unit selected.
  - After *Ask*, focus is the composer's, as above.
  - A press elsewhere or Tab leaves focus where it went.
- **The keyboard.** Escape with a text caret in the notes selects the caret's unit whole, where it is, scrolling nothing, since the unit is on screen already. The selected unit is drawn as the document's selection: `--block-selected` on a layer `--space-1` past it above and below and `--space-2` to each side, with `--radius`, the browser's own highlight hidden. With a unit selected:
  - ⌘⇧↑ and ⌘⇧↓ move it one unit and keep it selected.
  - ⌘/, Shift+F10 and the ContextMenu key open its menu with the first item highlighted.
  - Delete or Backspace deletes it and selects the unit now in its place.
  - Enter puts the caret at its end; ⇧↵ and ⌘↵, a line break elsewhere, do nothing.
  - ⌘C copies it as markdown.
  - An arrow key leaves it for the text beside it.
  - Typing does nothing to it — except through an input method, whose composition the browser starts before the editor can hold it back, so it replaces the unit as it would any selection, and ⌘Z puts the unit back.
  - Escape again leaves the notes.
  - Focus leaving the notes puts the caret back at the unit's start.
  - ⌘⇧↑ and ⌘⇧↓ are never taken from a text caret, where macOS selects to the start or the end of the text.
- **Unchanged by units.** Units only group top-level blocks: appending and washing an excerpt, `focusBlock` and every route into the notes address top-level blocks. Section-link chips, block-reference paste, drops from the document and the answers, a reload of the notes while nothing in them is unsaved — which closes an open menu and ends a drag, as the document's reload does — image slots and backlink markers work as they would without handles.

#### Locate

Clicking an excerpt's link scrolls the document to the passage and washes the passage's own text for 700 ms, then lets it fade over `--duration-slow` where the browser animates a highlight's colour; elsewhere the wash simply ends.

- The wash is the find highlight's accent wash (`--find`), painted through the CSS Custom Highlight API under its own name (`sightread-locate`) and never by rewriting the DOM, for the reason find never does (§ Result viewer).
- The passage is the quote right before the link, found by its text — markdown removed, formulas compared by their TeX, spacing ignored (`findPassage` in `app/lib/excerpts.ts`).
  - It is looked for within the linked section first, then anywhere, over the same text walk find makes but with each formula read as its TeX.
  - An open block editor is written back first, so the passage is looked for in the rendered blocks, where each formula carries its TeX; an editor's formula views carry none.
- A passage no longer there leads to its heading, washed like a located heading. With neither there, the chip is plain text already (above).
- A link with no quote before it locates its heading, as an answer's does.
- A collapsed section holding the target expands first, and the jump sets the way back (§ Result viewer, *Outline, collapse and the way back*).
- A browser without the Highlight API washes the passage's block instead, as a located heading is washed.

#### Backlink markers

A document block holding a passage quoted in the notes gets a small marker beside its last line, in the right gutter.

- It is 24×24: the `quote` glyph at 14px in `--faint`, filled with `--rail-active` and inked when hovered, named *See the excerpt in notes* (*看筆記裡的摘錄*).
- A passage that runs over several blocks is marked on the block it ends in.
- A passage the document holds twice is marked once, on the block locate lands on — the first match in the linked section — so a marker and a locate never disagree.
- Clicking the marker opens the notes column if it was closed, scrolls the notes to that excerpt and washes it once, leaving focus where it was.
- A block quoted by several excerpts leads to the first, and each further click to the next.
- The marker is `tabindex="-1"`, like the handle, since one tab stop per block leaves no room for a gutter button. The keyboard's and the screen reader's route is the block menu's *See the excerpt in notes* (§ Editing):
  - chosen from the keyboard, it moves focus into the notes editor at the start of the excerpt, so what was reached is read out;
  - chosen with the pointer, it does what the marker does.
- **Markers are computed, never stored**: a pure matcher over the notes and the document (`matchExcerpts` in `app/lib/excerpts.ts`, the comparison locate makes) feeds the viewer, which draws them as `data-chrome` siblings of the block's rendering.
  - Nothing is written into `doc.md`, the file the agent and the translators edit.
  - Copy, find and the agent's `selection` never see them.
- A marker leads into the notes, not around the document, so it sets no way back.

### Column widths

The notes and agent cards are **resized by dragging the grip on their inner edge**: the notes card's right, the agent card's left.

- Each card opens at the width it was last dragged to: 320px for the notes and 360px for the agent until a drag.
- The grip is the 16px gap between the card and the document; the whole gap is the hit area.
- **At rest the grip draws nothing**: hovered, it shows only the column-resize cursor. A pill in every gap reads as a control asking to be used, on a screen whose resting state is the document, and the cursor already says what a press there does, as the system's split views say it.
- The mark is a 5×56px pill in `--grip-active`. It appears when the gap is pressed and stays for the whole drag, while the column-resize cursor holds over the whole page wherever the pointer goes.
- The mark is drawn too while the grip holds keyboard focus (`:focus-visible`, with the standard focus ring, § Rules).
- On a touch screen (`hover: none`), which has no cursor to tell the gap by, the mark is always drawn: 5×40px in `--grip` at rest.
- The grip is also a focusable `separator` (with `aria-valuenow`). ArrowLeft and ArrowRight move the edge by 16px, with Shift by 64px.
- A double-click returns the card to its default.
- Widths are clamped: notes 240–560px, agent 300–640px.
- The document pane keeps at least 360px, so a card dragged past that stops rather than squeezing the document out.
- At 900px and below the cards never stack under the document: from 700px one shows beside it at a time, and below that each is a pane of its own (*On a phone and a tablet*, below).

**Dragging a card below half its minimum hides it, live**: under 120px for the notes, under 150px for the agent. It is the rule the system's split views and VS Code's sidebars follow, so the way to put a card away is the gesture already in the hand.

- The card goes as the drag crosses that line, and the document takes its room. Dragging back past the line brings it back at its minimum.
- Focus the card held as it hid — the notes editor, the composer — is given back as it returns, since a hidden card drops focus to the page, where the next Escape would close the viewer.
- Released while hidden, the card closes exactly as its close button closes it, remembered closed. It keeps the width it had before the drag — the minimum it passed through is never saved — so the header's Notes or Agent toggle opens it again as it was. That toggle takes the focus the grip held, since the grip goes with the card.
- A cancelled drag (`pointercancel`) puts the width back and never closes the card.
- The arrow keys stop at the minimum: only a pointer the reader is moving hides a card.

**Remembered as chosen.** Like the cards being open, the widths are remembered in the browser (`localStorage`, `sightread.viewer.layout`: the two open flags, the two chosen widths and the body margins, below).

- A width is saved when the reader drags, steps or resets a grip. A press or an arrow key on a grip that moves nothing saves nothing.
- A width is never saved when the window clamps a card, so a visit on a narrow window does not shrink the width chosen on a wide one, and a card the window narrowed grows back to its chosen width as the window widens again.
- The viewer and Settings share that one state (`useViewerLayout`), so a viewer on screen follows a choice made in Settings at once.

### Body margins

The document is read in a column centred in its pane (`.page`): 70% of the pane's width, so 15% of the pane is left at each side of the text, on top of the pane's own 40px padding.

The column never scrolls sideways. Prose breaks a run too long for it — a URL, an identifier in inline code, a long word — wherever it has to (`overflow-wrap: anywhere` on `.prose`), so a swipe on a touch screen moves the document only up and down. Code blocks, formulas and tables, which must keep their lines, each scroll sideways in their own box.

How much room the text has is the reader's to choose. Settings › General has a *Reader* group (*閱讀器*), below the *Appearance* group, with one row, **Body margins** (*內文左右間距*): a segmented radio group *None · Narrow · Standard · Wide · Widest* (*無 · 窄 · 標準 · 寬 · 最寬*).

| Step | Column, of the pane's width | Left at each side |
|---|---|---|
| *None* (*無*) | the whole pane | — (side padding 32px) |
| *Narrow* (*窄*) | 85% | 7.5% |
| *Standard* (*標準*) | 70% | 15% |
| *Wide* (*寬*) | 55% | 22.5% |
| *Widest* (*最寬*) | 40% | 30% |

- At *None* the pane's side padding goes from 40px to the 32px the phone layout keeps (*On a phone and a tablet*, below). A heading's chevron and handle share that one slot there too, and the outline, whose ticks have no room, moves to the header's *Outline* button (*Outline, collapse and the way back*, above) — as it does at *Narrow* in a pane too narrow for its ticks.
- The row names no pixels: a reader picks how much room the text has, and the window decides the rest. Under the group: *A narrow window gives the text its whole width.* (*視窗太窄時內文會占滿整個寬度。*), since at 900px and below the column is the whole pane whatever the step (*Column widths*, above).
- The step applies at once, to a viewer already open too, and to the Markdown view of every document. The Original view is the file itself (*Original and Markdown*, above).
- The step is remembered with the viewer's layout (`paperMargin` in `sightread.viewer.layout`, *Standard* until chosen). A stored value that is no step reads as *Standard*.
- The viewer carries the step as the document scroller's `data-margin`, which sets the column's width (`--page-width`).

### The agent panel

The agent panel is the `chat` agent's thread about this document ([chat.md](./chat.md)): a card at the document's right, toggled by the header's Agent button (remembered like the notes), and on a phone a pane of its own (*On a phone and a tablet*, below). The Files page holds the same panel in a library mode, about the whole library (§ The Files page's Agent card); what is said here holds there unless that section says otherwise.

**The head.** At its top a conversation title with a chevron opens the document's conversation list (*Conversations*, below); beside it are a *New conversation* button and one that closes the card. The head is the card's heading, the thread scrolling under it.

**Following a live turn.**

- A conversation opened with a turn still queued or running is followed from the start (`expectTurn` on load, with that turn's id). A stream dropped before its `turn_start` arrives is then reopened rather than left showing *working* until the panel is reopened.
- The stream knows the turn it waits for by id, so the terminal events of earlier turns it replays from 0 do not end the wait. If they did, a drop before the live turn's `turn_start` would read as idleness.

**The thread** renders `messages` plus the live `chat_events` stream:

- The user's turns: right-aligned in an accent bubble with white text, exactly as typed (line breaks kept, nothing interpreted — as in Claude's own chat).
- The assistant's text: markdown through the viewer's own parser and `MdBlock`, so `$G_t$`, a `$$` display formula, a list, a table or `**bold**` reads as it would in the document rather than as its source.
- Its tool calls, and the notes between them (`thinking` events): **steps**.

**Step groups.** The run of steps between two texts of an answer is one **step group**, shown as a one-line summary of what it did, counted by kind — *Read 5 times, searched once, edited 7 times* — with a chevron that opens it.

- While its turn is live the group is open — the trailing one, and any with a call still running beside a later item — and its summary is the step in flight (*Editing document · step 9*, with a spinner).
- A message that ran a command opens its answer's first group with a *Use skill NAME* step.

**Steps.** A step is one line — a glyph for its kind, a verb, its target in mono and a detail — read off the call by the client, never the raw tool name or a command's boilerplate (`app/lib/steps.ts`). A shell command loses a leading `cd "<path>" &&` or `;` and is read by its first program.

| Call | Step |
|---|---|
| shell `sed -n A,Bp FILE`, `head`, `tail`, `cat` | *Read FILE · lines A–B* |
| shell `grep`, `rg` | *Search PATTERN · FILE* |
| shell `ls`, `find` | *List* |
| shell `wc` | *Count* |
| shell, any other program | *Run*, with the program named |
| editor `view` | *Read*, with the file's name |
| editor `str_replace`, `insert` | *Edit*, with the file's name |
| editor `create` | *Create*, with the file's name |
| `view_page` | *View page N* |
| `view_figure` | *View figure · page N* |
| `skill` | *Use skill NAME* |
| `web_search` | *Search the web QUERY* |
| `search_papers` | *Search papers QUERY* |
| `read_url` | *Read URL*, with the URL |
| `download_file` | *Download NAME*, with the name the call asked for, else its URL |
| `convert_file` | *Convert NAME*, with the file's name |
| `convert_file` with `retry` | *Retry NAME* (*重試 NAME*) |
| `insert_image` | *Insert image NAME* (*插入圖片*), with the image's name and *in document* or *in notes* for where it goes |

- A write carries the lines its diff added (`+N`, in the accent).
- The web tools ([chat.md](./chat.md) § Tools) — `web_search`, `search_papers`, `read_url`, `download_file` — are each counted in the group's summary by its kind.
- A retry is counted as *retried a conversion*, since it sends the failed pages again.
- An `insert_image` is counted as *inserted an image*.
- The workspace's file names are the agent's business, not the reader's. The document's own `doc.md` and `notes.md` are named for what they are — *document* and *notes* (*文件*, *筆記*), in the body font rather than mono — in a step's target, its *in …* detail, the live summary and a diff card's footer. Any other file keeps its name.

**Filed.** A `download_file` result that kept a file, and every `convert_file` result, makes the panel tell the viewer so (`filed`), and the Files page behind it reads its library again. Every `convert_file` result counts: a conversion that failed or goes on after the turn has made the file a parse all the same, and a retry has queued it again. The file and the folders made for it are there when the viewer closes, with no refresh asked of the reader.

**A step's state and detail.** A finished step carries a check (accent) or a cross (danger), a running one a spinner. Opening a step shows its detail on the sunken surface:

- A shell step: the whole command with a copy control, the output (the tool result's text, scrolling past a few lines) and its exit.
- A write: the diff card. Removed lines are on the danger wash, added lines on the accent wash, wrapped rather than scrolled sideways. Each line is as tall as its wrapped text: the lines stack as blocks in the card's scrolling box, so a wrapped line is never squeezed to one row and drawn over the next.

**Revert.** The diff card's footer says *Applied* with a **Revert** text button (`POST …/revisions/{commit}/revert`); after it, *Reverted* and **Apply again**.

- The Files page's card has no **Revert**: the diff stands alone there, since the route is a document's.
- Both wait while a turn is running, since the route refuses a revert under an unfinished turn.
- The card's state — reverted or not, and the commits that undo and redo it — is kept per tool call for as long as the page is open, so switching conversations and back finds the card as it was left rather than offering to revert the original commit a second time.
- Edits are undone one at a time, from each edit's own diff card. A finished answer carries no summary of its edits and no turn-wide revert.

**Subagent cards.** A `subagent` call is a **subagent card** rather than a step.

- It has the card's border and shows the subagent's name in mono, its task, then how many steps it has taken (once stored, the record's `tool_calls`), how long it has run and what it does now (live) or what it reported (done).
- How long it has run is live, counted from when the panel first saw it start, since events carry no time; once stored, it is the record's `elapsed_ms`.
- It starts closed, running or not: a turn of thirteen translators is thirteen lines, not thirteen step lists.
- A click opens its own steps — from the `parent` events while it runs, from the result's `subagent` record once stored — and the report it returned.
- A step of a subagent that wrote opens like a step of a group: its diff card with **Revert**, or a shell step's command and output.

**Copy.** The last answer of a finished turn has a copy control under it, which copies its markdown.

**The composer** is one rounded field (22px radius, `--radius-composer`) holding, top to bottom:

1. What goes with the message: the reply's quote as a chip (*Reply* and the passage, cut to one line, with a remove control), then the attachments as thumbnails and file chips, each with a remove control, a progress meter while it uploads and the reason in the danger hue when it was refused.
2. A two-row textarea.
3. A foot: the attach and command controls at the left, then the **model pill** and the **context ring** (below), and a round accent send button at the right.

**Attachments.**

- The attach control opens the file picker (`limits.attachment_extensions`, several at once).
- Files **dropped anywhere on the panel** are attached the same way. While something is dragged over it the panel shows a drop zone: a dashed accent outline over the whole column saying *Drop to attach* with the accepted kinds and the size cap.
- A pasted image is attached the same way.
- Each file is checked against `limits.attachment_max_bytes` and `limits.attachments_per_message`, then uploads at once (`POST /api/attachments`, its progress from the request's upload events). A refused one stays as a chip with the reason until removed.
- Send waits for the uploads in flight and is sent with `attachments`.
- While a send is posting, its attachments' remove controls are disabled, since the server is claiming them.
- A panel that closes deletes its unsent attachments, but not those of a send already posted: that send keeps them, and deletes them only if it is refused. A send still waiting for its uploads is dropped with the draft.
- In the thread a message's attachments sit above its bubble: images as square thumbnails (`GET …/attachments/{index}`), files as chips naming the file.

**Reply.**

- Selecting text inside an answer shows a small floating toolbar over the selection — **Reply** and **Copy** — with the context menu's opaque surface and shadow in a capsule's shape, a hovered button on `--fill`.
- *Reply* puts the passage in the composer as the quote — as the answer's markdown, so a formula stays `$…$` rather than the rendered glyphs — and focuses the textarea. The message is sent with `quote`.
- In the thread the quote sits above the reader's bubble, muted, after a reply glyph, cut to one line.

**Commands.** `/` typed at the start of an empty composer, or the command control, opens a menu over the field, on the context menu's surface, its first row highlighted since it opened from the keyboard. It lists:

- The skills that can be run as commands (`user_invocable`): the name in mono, the description, the argument hint.
- Under *Conversation*, `/new` and `/init`, and — with a conversation open, never on the draft — `/compact` and `/rename`.

The menu:

- Typing filters it, ↑ and ↓ move, Enter or Tab picks, Escape closes, and an input method's composition never picks.
- The list is fetched each time the menu opens, and the latest fetch is the one shown. Until the first has come back the menu says *Loading…*.
- While any fetch is in flight Enter and Tab pick only a skill already listed, and otherwise wait for the answer, so a command typed meanwhile is neither sent as text nor answered by `/new`.
- A picked skill becomes a mono chip at the start of the field with its description beside it, the textarea taking its arguments with the argument hint as placeholder. Backspace in an empty textarea removes the chip.
- The message is sent with `command`; in the thread it is the chip followed by the arguments.

Each built-in command:

- `/new` opens a new conversation, as the head's button does (*Conversations*, below).
- `/init` has the agent set up the folder's AGENTS.md or bring it up to date ([chat.md](./chat.md) § AGENTS.md). It is offered on the draft too. It is sent as `command: init` with the text after it as what the reader says about the folder, and nothing else: the selection, the sections, the quote and the attachments the composer holds are not sent and stay for the next message.
- `/compact`, with an optional focus as its arguments, is sent as `command: compact` ([chat.md](./chat.md) § Compaction).
- `/rename`, with an optional name as its arguments, renames the open conversation and sends no message.
  - A name goes as the list's *Rename* does (`PUT /api/conversations/{id}`, *Conversations*, below). No name asks the summary model for a title (`POST /api/conversations/{id}/title` with the reader's locale, [chat.md](./chat.md) § Conversations, turns, events).
  - Nothing enters the thread. The title in the head and the list take the new name. Send shows it working until the answer comes.
  - The selection, the sections, the quote and the attachments stay in the composer for the next message, since none of them went.
  - A refusal is said as a send's is — the credits dialog for a 402, the composer's error line otherwise — the command and its arguments kept.
  - The `/rename` chip does not follow the reader to the draft: on *New conversation* it goes, what was typed after it staying as the draft.

**Sending.**

- **Enter sends and Shift+Enter starts a new line**, as in Claude's own chat; Ctrl/Cmd+Enter sends too.
- An Enter that confirms an input method's composition (Chinese, Japanese) only confirms it: a key event with `isComposing` set, or the legacy `keyCode` 229, never sends.
- Sending posts the message (`POST /api/conversations/{id}/messages`), appends it locally and opens the SSE stream from the last seen `seq` — for the conversation the message was sent to.
- A reader who switched threads while the send was in flight finds it in the thread it belongs to, not the one now open. The composer is cleared all the same, since the text and selection were accepted there and are no draft of the thread now open.
- A turn error renders in the thread as a red line.
- The composer is disabled while a turn is running except for **Stop** (`cancel`).
- The panel subscribes with `useConversationStream` (`app/composables/useConversationStream.ts`), which owns reconnects and the `after` cursor.

**The selection**, when there is one in the document at send time, goes with the message as `selection`.

- It is read on the pointer's way into the composer (before the click collapses it) and on keyboard focus.
- It is not read on a press or a focus that starts inside the composer itself (Send, a chip, the textarea again), which would otherwise read a collapsed selection and drop the passage just as the message goes out.
- Each reading replaces the last. A reading that finds no selection clears the one before, so a passage the reader selected, then deselected, is never sent as context.
- The focus that follows a pointer capture is skipped, since by then the click has collapsed what the pointer already read.
- What is read is the passage's text, a line per block and a tab between a table's cells, with each formula as its TeX source (`$…$`, from the `data-tex` copy reads too).
- Never read: the glyphs KaTeX drew and the MathML it hides beside them, which would reach the model as a column of single letters; the viewer's own controls drawn among the blocks (`data-chrome`); a block a collapsed section hides.

**Editing a sent message.** Under a user bubble, shown when the pointer rests on it or a control in it has focus — and always on a touch screen — sits a row of small controls: *Copy* and *Edit* icons at the right and, when the message has more than one version, a pager at the left — *‹ 2 / 2 ›*, the version shown over how many there are. The row is hidden while a turn of the conversation runs; what it does is Claude's own chat's.

- *Edit* turns the bubble into an editor in place: the text in a textarea on a sunken surface, the chips and attachments the message carried shown as they were and not editable — they are sent again as stored — and *Cancel* and *Save* under it, nothing else.
- Enter saves and Shift+Enter breaks the line, as in the composer; Escape cancels.
- An edit that would leave the message with no text, command or attachment keeps *Save* disabled.
- *Save* is `POST …/messages/{id}/edit` ([api.md](./api.md) `…/messages/{message_id}/edit`): the answer is a new turn, and the panel reloads the thread and follows the turn as it follows a send. What shows is the new branch — the messages up to the edit, the edited message, its answer streaming — with the pager now reading *2 / 2*.
- The pager's arrows are `PUT /api/conversations/{id}` with `version`, the sibling's id ([api.md](./api.md)). The panel reloads the thread on the chosen branch, down to the newest turn that continued it, and the old answer is back, readable and quotable.
- The next message continues whichever branch shows.
- The old version is never deleted ([chat.md](./chat.md) § History is append-only, *An edited message starts a version*).
- A refused edit — a turn still running, the history cap, the credits, the Trash — shows the refusal under the editor, worded as the composer words its own, and the editor stays open with the text.

**The model pill and the context ring.** In the composer's foot, after the attach and command controls, a pill names the conversation's model and effort, and the context ring stands beside it. The pill is `app/components/chat/ModelPill.vue`, the ring and its card `ContextRing.vue`.

- **The pill** says the catalog name of `conversation.model` — or on the draft of the agent's saved model while the list holds it, else the models' `default` — and the label of the effort a turn would ask for: the agent's, or the model's first level when the model's `efforts` leave it out ([api.md](./api.md) § GET /api/agents/{agent}/models).
- **Its menu** is a context menu (`UiContextMenu`): the offered models (`GET /api/agents/chat/models`, read when the menu opens, with the agent's settings), each by its catalog name with its id after it, the current one checked; then, under a separator, *Effort* with a submenu of the levels the pill's model takes (its `efforts`, else all five), the one a turn would ask for checked.
- **Picking a model** saves it as the agent's model (`PUT /api/agents/chat/settings`), so new conversations start on it.
  - With a conversation open and no turn in flight, it moves the open conversation to it too (`PUT /api/conversations/{id}` with `model`, [chat.md](./chat.md) § History is append-only) — the conversation the pick was made in, whatever is open once the save answers.
  - The pill says the new name once the saves are answered, and the old one again when one is refused, with the reason under the composer.
  - While a turn runs the models are listed but disabled, since a conversation cannot move mid-turn.
- **Picking an effort** saves the agent's effort, which the next turn reads. Picking the level already ticked saves nothing: on a model that takes fewer levels it is the model's, not the reader's.
- **A send refused with `context_full`** says, under the composer, that the conversation reached the plan's context and that *Compact now* or a new conversation goes on (`errors.contextFull`).
- **The context ring** is a small ring filled to `context_tokens / context_window` of the open conversation.
  - It is empty on the draft, and after a compaction while the size is unknown.
  - It is drawn in the accent up to 70 %, the warning hue to 90 % and the danger hue past it.
  - Its tooltip is the fill as *62K / 200K · 31 %*.
- **A click on the ring** opens a floating card on the context card's surface, holding:
  1. the tokens and the percentage;
  2. the cache's state — *Cache warm · 42 min left*, counting down from `cache_warm_until` every half minute; *Cache expired · the next message re-reads about N credits* (`recache_credits`) once it has passed; *No cache on this model* while it is null on a conversation that has run; nothing on the draft;
  3. the switch **Compact idle conversations** (`idle_compact`, the agent's setting, saved on change, the same switch the Agent page has) with its line;
  4. the button **Compact now**, which sends `/compact` as the composer would — disabled on the draft, while a turn runs, and while there is nothing to compact (no assistant message since the last summary, `conversation.compactable`).
- **When they read.** The ring and the card read the conversation's payload, which the panel reloads as every turn ends.
  - An idle compaction the worker queues ([chat.md](./chat.md) § Compaction, *Idle compaction*) starts while the stream is closed. So, while no turn runs and the switch is on, the panel reads the open conversation again as the worker's window opens — `cache_warm_until` less `limits.idle_compact_lead_seconds` (`GET /api/me`), a few seconds past it — and then every minute, until the clock has passed by one (`app/lib/context.ts`, `idleReloadDelay`).
  - A turn the record then lists unfinished is followed like a reader's, and the clock the record no longer carries ends the reads.
  - A send the server refuses with a 409 reads the record again too: the turn in the way may be one the panel did not know of.

**Compaction in the thread** ([chat.md](./chat.md) § Compaction). A compaction turn draws no bubble for its message.

- **While it runs** the thread ends in *Compacting the conversation…*, with its steps shown as any turn's — the agent's write to `memory.md` among them, a diff card like any edit.
- **Done**, it is a **divider**: a hairline with *Conversation compacted* and, when the reader gave a focus, the focus after it.
  - The divider carries **View summary**, which opens under the line the summary the turn stored, as markdown.
  - Everything above the latest divider is dimmed, since the agent no longer sees it.
  - The turn's credits show under the divider as under an answer.
- **Failed or cancelled**, it is the usual error or cancellation line, and nothing changes.

**Conversations.** There is never an empty conversation to list.

- **The draft.** *New conversation* — the head's button, the list's foot, `/new` — makes nothing on the server: it closes the open thread onto the empty **draft** (the stream closed, the thread and its cards cleared), and keeps whatever the composer holds.
  - The panel also opens in the draft when the document has no conversation yet.
  - On the draft already, *New conversation* only focuses the composer.
  - The conversation is made by the draft's first send (`POST …/conversations`, then the message), and joins the list only once that message is accepted.
  - A send refused — credits, storage, the turn cap, an error — keeps the row it made as the panel's draft, and the next send from the draft goes to that same row rather than making another.
- **The list** (`GET …/conversations`) holds only conversations with a message ([chat.md](./chat.md) § Conversations, turns, events), the one continued last first.
  - The panel opens on that one, or on the draft when there is none — unless the reader has sent from the draft before the list came back, whether that send is on its way or was refused.
  - No search, no date groups.
  - The list is read again each time it opens (unless a read is already on its way), with *Loading…* or the failure and *Retry* standing inside the popover. A Retry that brings the list back leaves focus on the popover, so the arrows still reach the rows.
  - With no conversation yet the popover is the foot alone.
- **The popover.** The title opens the list as a popover inside the card, not a menu, since its rows carry actions of their own.
  - A second press on the title closes it again — in Safari and Firefox on macOS too, where a press on a button gives focus to the nearest focusable ancestor (the viewer's dialog) instead of the button. A press on the title is the title's own toggle, so neither the press nor the focus it moves closes the popover before the title's click does, which would only open it again.
  - It is the context menu's opaque surface (`--menu-surface`, `--menu-edge`, `--radius-menu`, `--shadow-menu`) under the title, 8px in from the card's sides.
  - It is as tall as its rows need and at most down to 8px above the composer's field, never less than about five rows. The rows scroll inside it, and **New conversation** stays fixed at its foot under a hairline.
  - A row is one line — a check on the open conversation, the title cut with an ellipsis and whole in its tooltip — `--control-height-sm` tall: 30px, and 38px under a coarse pointer, the context menu's row height in both.
  - A row is filled with `--fill-weak` on hover and focus rather than the accent, as the outline panel's rows are, since each holds a second button.
  - ↑ and ↓, Home and End move between the rows and the foot; Enter opens one; Tab reaches the row's **⋯**; Escape closes the popover back to the title. A press outside it, or focus leaving it, closes it too.
  - While it is open the thread stops following a live answer under it, since the scroll would close a row's menu. It follows again as it closes if it was following when it opened and the reader has not scrolled it since.
- **⋯** — drawn on the row under the pointer or holding focus, and always under `(hover: none)` — opens a menu of **Rename** and **Delete**.
- **Rename** turns the row into a text field holding the title.
  - Enter or a click elsewhere keeps what it holds, Escape leaves the title as it was, and a field left empty or blank changes nothing.
  - It takes at most `limits.conversation_title_max_chars`.
  - The row shows the new title at once and the server's cleaned one when it answers (`PUT /api/conversations/{id}`).
  - A rename refused puts the old title back, with a line saying why just above the popover's foot, where it shows however far the rows are scrolled. When the popover has already closed (a click elsewhere keeps the name and closes it), the line is a banner over the thread until the popover next opens and says it there.
  - A rename does not move the row, since the list orders by when a thread was last continued.
- **Delete** asks first (*Delete conversation*, the row's title in the question) and works on any row.
  - When it is the open one, the panel opens the first left in the list, or the draft.
  - A conversation whose turn is unfinished is not deleted (**409**), and the dialog says so.

**Context chips.** What goes with the message besides its text is a row of chips at the top of the field, above the quote and the attachments, under a group label for screen readers (*This message's context*). In order:

1. a **+** control (*Add context*);
2. a faint, fixed **This document** chip — the conversation is about it, and the chip carries nothing of its own. The Files page's card has its folder and selection chips instead, and no *Add context* (§ The Files page's Agent card);
3. the selection, when one was read (by the reading rule above), as a chip with the passage's first words cut to one line and a remove control;
4. each **section** the reader added, as *3.2 Attention (whole section)* after the heading glyph (*H*), with a remove control.

- ***Add context*** opens a menu above the **+** control, held to the room there — a long outline scrolls inside it rather than covering the control and the draft.
  - It lists *Current section* (the section the document is scrolled to) and then the document's headings, each adding its section.
  - A section is sent as `sections`: its markdown from the heading to the next heading of the same or a higher level, or `null` text when that is past `limits.selection_max_chars` ([chat.md](./chat.md) § What a user message carries).
- **Long headings.** A heading too long for its row or chip is cut with an ellipsis, its full text the tooltip. One longer than `limits.section_heading_max_chars` is clipped to it before it is sent, so a paragraph a parse mis-tagged as a heading cannot get the whole message refused.
- **At most `limits.sections_per_message`.** The headings are disabled at the cap, and a section already added is checked rather than added twice.
- **In the thread**, a sent message's selection and sections sit under its bubble as the same chips, without remove controls.

**Asked from the document.** The reader's view puts things in the composer through one call, the panel's `ask` (`AskRequest`: `selection`, `section`, `command`, `send`), which a block's menu, the selection toolbar, an outline row's actions, the slash menu and a notes block's menu make (§ Editing, § Result viewer, § Notes). A passage becomes the selection chip, a section a section chip exactly as *Add context* adds one, a command the command chip as if picked from the menu, and focus goes to the textarea (below). The viewer opens the column first when it is closed, and asks once the panel has mounted. On a phone an ask that waits in the composer switches to the agent's pane, and one that sends at once stays where it was asked (*On a phone and a tablet*, below).

A passage asked for this way is markdown — a block's source or the selection's markdown, formulas as `$…$` — not the plain reading the composer makes of a selection on its own (above): the reader chose blocks, and the agent should see them as the document has them. A command sent with a passage or sections runs on them alone, whatever its own text says of an empty range ([chat.md](./chat.md) § Skills, *A command keeps to what it was sent with*), so an action labelled *this block* never starts a run over every page.

- **A sending ask sends only what it just put there.** With `send`, the message goes at once only when nothing is running and the composer holds nothing besides what the ask put there: no draft, no command, and no selection, section, quote or attachment from before.
  - A command must act on what the reader just pointed at, never on a chip left over from earlier — a section added with *Add context* or a selection left there would be translated beside the section an outline row's *Translate this section* asked for, each a piece of its own ([chat.md](./chat.md) § Translation, *Range*).
  - Otherwise what was asked joins what is there and everything waits for Send, where the reader can see it; a draft is never sent for the reader.
- **An ask that sends waits for the save.** Before it posts, the viewer writes an open editor back and flushes the pending saves of the document and the notes, and it sends once both have answered.
  - The turn context then names the revision the reader sees, and the passage the agent is sent is in the file it reads. Otherwise a paragraph typed and run through the slash menu's `/translate` at once would anchor the translator on words not yet saved, and the reader's save, landing after the agent's write, would meet a 409.
  - A save that had failed is sent once more first: the send is the reader asking for it. A save that fails or meets a 409 leaves the ask in the composer unsent, under the save's own banner.
  - A message the server refuses leaves it there too, under the composer's error.
  - Either way it waits there like any ask that does not go, with focus (*Where focus goes*).
  - An ask that does not send writes an open editor back first too, so a section's text is read from what the reader sees — an outline row's ask finds its heading again where the written-back draft leaves it.
- **Where focus goes.** An ask that waits in the composer gives it focus.
  - One that goes at once leaves focus in the document where the reader was — on the block, for the block menu, and on the first block an open editor became when the ask wrote it back — since there is nothing left to type and the textarea is disabled while the turn runs.
  - For the same reason, **while a turn runs an ask still lands but takes no focus**: its chips are set and the column opens, focus stays in the document as it does for an ask that goes at once, and a sending ask waits for Send.
- **A passage too long to send is shown, not sent.** A selection chip past `limits.selection_max_chars`, asked for or read, says so in the danger hue, as a refused attachment does, and Send stays disabled until it is removed.
  - A sending ask waits rather than go out to be refused with a 400.
  - It is never cut, since a cut passage would pass for the whole one.
  - A long run is better asked about by its sections, which go without their text past the cap.
- **A section the composer cannot take is never dropped silently.** With `limits.sections_per_message` sections already in the composer, an asked section not among them is not added and the ask does not send. The status note says *At most 4 sections per message* (*每則訊息最多 4 節*), the number being the limit's.
- **A passage asked for stays.** It stays until the reader removes it, sends it, or comes back to the composer with a passage selected in the document, which replaces it.
  - A reading that finds no selection does not clear it: that rule is for a selection the reader made and then let go of, and this one was chosen by blocks.
  - The focus `ask` hands the composer is not read as the reader arriving either, so the selection it has just set is not replaced by a reading of the document's.

**Section links.** An answer's link to a section (`[3.2 Attention](#32-attention)`, [chat.md](./chat.md) § System prompt) is drawn as a small chip in the text — a locate glyph and the heading, on the rail surface.

- **A click** scrolls the document to that heading, expanding a collapsed section that holds it, and flashes its block with the accent wash for 700 ms — a background only, no outline or shadow: motion is on color and background alone (§ Design system).
  - The chip stays pressed (`--rail-active`, `--ink`) while the heading is washed, so the eye can go back and forth between the two.
  - The jump sets the way back (§ Result viewer, *Outline, collapse and the way back*).
- **Matching.** The heading is matched by its text, markdown removed and spacing and case ignored, else by the anchor (a GitHub-style slug of each heading), the first match in document order. A link whose heading the document no longer has reads as the heading's plain text.
- **Where.** Only links whose target is `#anchor` or `doc.md#anchor` are read this way, and only in answers and in the notes (§ Notes, where an excerpt's link also finds its passage). Everything else stays the text it was (§ Result viewer, *Inline markdown*).
- Copying or replying to an answer keeps the link's markdown.
- On a phone the link switches to the document first, and the way back leads to the agent (*On a phone and a tablet*, below).

**Links.** An answer's `[text](https://…)`, and a bare `http://` or `https://` address in its text (in angle brackets or not), are drawn as links — `http` and `https` only, opened in a new tab (`rel="noopener noreferrer"`).

- Any other target (`javascript:`, `mailto:`, a relative path — but for the two Files addresses the Files page's card draws, § The Files page's Agent card) stays the text it was, as every link does in the document (§ Result viewer, *Inline markdown*).
- The inline parser reads them only where the panel asks for them (`parseInline` with `links`): in the answers, a compaction's summary and a subagent's report.
- A bare address ends before trailing punctuation and before a closing parenthesis it did not open, and one standing inside a markdown link is that link's target, not a second link.
- A link keeps its markdown in `data-src`, so copying or replying to an answer keeps it, and its text is read like any other inline run, emphasis and math drawn.
- **A block link** is a link whose anchor holds `~`, as *Copy link to block* writes one (§ Files, *A block can be linked to*) and as the prompt has the agent name a figure it used ([chat.md](./chat.md) § System prompt).
  - It is drawn as the section links' chip while its anchor resolves (`resolveAnchor`, the rule an address follows). The words after the `~` are read as the agent writes them, spaces and balanced parentheses included, or escaped as an address carries them.
  - A click reveals that block as opening its address does: near the pane's top, washed, its fold opened, the way back set.
  - One that resolves to nothing reads as its text.

**An answer is blocks, each with a handle.** An answer is the document's blocks (the viewer's parser and `MdBlock`, above), and every block but a comment carries the document's handle (§ Editing, *The block handle and its menu*): the same six-dot grip, in the thread's 20px left gutter, 20×24 there, with `data-chrome` so a copy or a reply's selection passes over it.

- **When it is drawn.** As in the document it is drawn only where it can be used now, never kept on every block:
  - the block the pointer is over or level with (in the gutter, or in the gap under it, the last block stays, so the pointer on its way to a handle keeps it);
  - the block last tapped on a touch screen;
  - the block holding keyboard focus;
  - the block whose menu is open;
  - the block being dragged.
- A pressed handle stays until the press ends: a drag starts only once the pointer has moved, often off the block by then, and a handle already gone starts none.
- Its name is *Answer block: {name}* (*回答區塊：{name}*), by `blockName`.
- It is a tab stop while drawn, so from a link in a block Tab reaches its handle and Enter opens the menu. The window losing focus keeps it, so focus comes back to it.
- Its press stops at it, so it starts no selection and no reply toolbar.
- A live answer's blocks have handles too: a drag takes the block as it reads at that moment, and the menu's choice the block as it reads when chosen. When the answer is stored under it, the menu closes.
- **A drag is a copy.** The handle is `draggable`, and the answer keeps its block.
  - The drag carries the document's block type (`BLOCK_DRAG_TYPE`, with no run of the document's); a type of its own (`ANSWER_DRAG_TYPE`), so the document never takes one of its own drags, cut short by a reload, for an answer's; and the block's markdown as `text/plain`. It is drawn under the same small card as the document's (§ Editing, *Moving blocks*).
  - Dropped on the notes, it lands as blocks, as a document block does (§ Notes).
  - Dropped on the rendered document, it lands on the drop line, as dropped image files do (§ Editing, *Images*) — one block action the viewer's undo takes back, the status note saying *Block added* (*已加入區塊*).
  - Dropped on the composer or any other text field, it inserts the markdown.
- **Its menu.** A click on the handle opens *Add to notes* and *Copy*. The menu is the single-pointer alternative to the drag (WCAG 2.5.7).
  - *Add to notes* appends the block at the end of the notes as blocks, opens the notes on it and washes it — a block action the viewer's undo takes back.
  - *Copy* copies the block's markdown.
  - While it is open the thread stops following a live answer under it, since the scroll would close it, and follows again from its end once it closes.
  - A press on the handle whose menu is open closes it, and does not open it again; a press on another block's handle opens that block's menu.
  - Closing gives focus back to the handle, which stays drawn to take it — unless a press elsewhere closed the menu.

**Credits.** Under a finished turn's last answer, beside *Used*, the turn's credits (`turns[].credits`, the entry's amount) show as *12 credits* in the accent, since it is a cost figure (§ Design system).

- Nothing shows while it is null, which it is until the record is read again after the turn ends.
- A send refused with 402 opens `CreditsDialog` (§ Files) rather than an error line: the minimum a turn needs, what is left and the reset date, with *See plans*.
- A turn that ends `out_of_credits` says so in words (*The credits ran out during this turn. What was written stays.*) instead of the backend's token, since the token is a contract, not a sentence ([billing.md](./billing.md) § A chat turn).

**A send that would be refused is said before it is made.** A notice stands above the composer, and the composer's Send is disabled while it stands, when either holds:

- **No credits**: the balance is under the minimum a send needs — `credits_remaining` below `chat_min_credits` (`GET /api/me`).
- **No storage**: the workspace is at its storage — `workspace.bytes` at or past `workspace.quota_bytes` (`GET /api/sandbox`).

Both are read when the panel opens, when the window regains focus and after each turn ends, since a period may reset or files go while the panel stands. The notice reads:

- *No credits left this period*, with **See plans** (the pricing page, `/pricing`).
- *Your storage is full*, with what is used of what, and **See plans**.
- For a reader who can buy a pack (`pack_checkout_available`), the credits notice reads *No credits left this period. Top up, or wait until D* (`period_end` from `GET /api/me`), with **Top up** in place of *See plans*: the pack checkout, in this tab. It does so only once the catalog, read when the notice first stands, answered with a pack on sale. While the catalog has not answered, sells none or reports Pay's checkout closed, the notice and *See plans* are the plain ones.

While the notice stands the reader can still type, and the draft waits. The server's own refusals stay the authority: 402 (above) and **409** `storage_full`, which opens the same notice rather than an error line. The notice only saves the reader a send that could not run.

**A failed turn is said in the reader's words.** The `turn_error`'s `error` is the backend's, in English and written for the log; the thread never shows it bare.

- `turnErrorKey` (`app/lib/turnError.ts`) maps each error the worker writes to one catalog line, saying what happened and what to do next (*This conversation is too long to continue. Start a new one about this document.*). The errors it maps: `out_of_credits`, `storage_full`, `model_unpriced`, the timeout, the upstream's exhausted credits and rate limit, an answer cut at the output limit, a declined request, too many tool calls, a history past its cap, a document or parse gone, a worker restart, an internal error, a deployment without its upstream, and a compaction that wrote no summary (`compact_empty`).
- Anything else reads *This turn did not finish. Try sending it again.*
- `model_unpriced` — the conversation's model is no longer offered — sends the reader to the model pill under the message box (*This model is no longer available. Pick another one from the model menu under the message box, then send again.*), not to the Agent page. The pill is the one control that moves an open conversation to another model; the Agent page's model is only the one new conversations start on.
- The backend's text stays in the line's tooltip, for a bug report.
- `storage_full` and `out_of_credits` also carry **See plans**, except while the notice above stands for the same cause, which already carries it: **one cause, one See plans**. The line still says what happened to that turn; the notice says what to do.
- A turn that ran out of credits mid-way usually ends `succeeded` (it finishes within its bound, [billing.md](./billing.md) § A chat turn), so the notice alone says it.

**What the answer used, and memory lines.** Under a finished answer, beside its copy control, one muted line says what the turn was given beyond the document: *Used: your instructions · 3 memories*, from its `turn_start` event.

- Nothing is drawn when the turn was given neither; a `turn_start` without `instructions` and `memory_ids` reads as nothing used.
- Each part is a text button opening a small floating card on the context menu's surface: the instructions as they are now, or the memories the turn loaded (one since deleted says so), each with its kind, and a link to the Agent page.
- A `memory` call is not a step. Each is a quiet line under the answer with a memory glyph — *Saved to memory: Term · query → 查詢*, *Memory updated: …*, *Removed from memory: …* — and its text buttons, whose writes are the memories routes ([chat.md](./chat.md) § Memory).
- A memory's text, in the line, in its card and on the Agent page, renders its inline markdown and `$…$` math as an answer does.

A line is in one of these states:

- **Saved**: **View** (the card, for that memory) and **Undo**. After this line's own Undo it reads *Undone, this term won't be remembered*, with **Save again**.
- **No longer in memory**: the row is gone without this line's Undo — deleted on the Agent page, cleared, or forgotten by a later turn — so the line says so, neutrally, and offers **Save again** only while no identical memory exists.
- **Updated**: **View** and **Undo**, which puts the memory back as it was — *Undone, this term is back as it was* — with **Apply again**.
- **Forgotten**: **Undo**, which saves it again — *Undone, this term stays in memory* — with **Remove again**.

Which state a line is in is derived from the memories as they are, so a reload or another tab shows what is true rather than what was clicked:

- The memories are `GET /api/memories`, fetched when the panel opens, when a `memory` event arrives, after each Undo and after a memory is changed in the settings dialog open over the panel.
- The saved row is found by the call's `tool_use_id` (`source_ref`), an updated one by its id.
- A live `memory` event is applied to that list as it arrives, before the list reloads, so the line never reads the list from before its own call.

**The thread is the record plus the stream.**

- A turn is live while the record's `finished_at` is null, whatever its status (a cancelled turn still winding down is live).
- For a live tool-using turn whose earlier rounds are already stored, the panel draws the stored rounds and then the stream past the last tool call the record holds — the results and the rounds that followed — so a panel opened mid-turn shows what is happening now, not only what has been stored.
- Every `edit` frame reloads the open document, replayed ones included: the content was fetched on its own, and the stream's order says nothing about whether an edit came before or after that fetch.
- A send invalidates a record reload still in flight (a terminal event's, a dropped stream's): the record it fetched predates the message just accepted, and would replace the message and its queued turn with a thread that lacks them. The new turn's own terminal event reloads the record again.

**The thread follows a live turn only from its end.** While the reader is scrolled to the bottom, what arrives keeps the last line in view. When the reader has done any of these, the thread stays where it is until the reader scrolls back to the end:

- has scrolled up — a wheel turned up stops it at once, before the scroll lands;
- has opened a step or a group that runs past the bottom;
- has opened any card (closing a card settles it again).

A card follows its control as the thread moves under it, and closes when that control leaves the thread's view, on Escape, on a press outside it or when focus leaves it. Sending a message and opening a conversation go to the end. When the thread's box gets shorter — the on-screen keyboard coming up under the viewer, for one (§ Result viewer, *The on-screen keyboard*) — what stood at its foot stays there rather than what stood at its top, so the answer being replied to stays above the composer.

Both cards live inside the dialog beside the document pane, inset `--space-4` from the window's edges under the header, and never float over the document. They take their width from the pane, and closing either gives it back, the document re-centring in what is left. Scrollbars are hidden on all three regions (they still scroll). The document column keeps its measure (§ Body margins) of whatever width remains. On a tablet one card shows at a time, and on a phone each is a pane of its own (below).

### On a phone and a tablet

A phone has room for one thing at a time, and a card beside the text, or two stacked under it, leaves the text a strip. So the viewer has **three layouts**, chosen from the window by one pure function (`viewerLayout` in `app/lib/columns.ts`). It is read as the viewer opens and again whenever the window changes size — a rotation, a Split View resize — so the layout changes in place:

- **Phone** — narrower than 700px, or on a touch screen (`pointer: coarse`) no taller than 500px, a phone turned sideways: one pane at a time (below).
- **Tablet** — 700px to 900px, an iPad held upright: the desktop's header and cards, beside the document as on the desktop, never stacked under it, with **one card at a time**.
  - The card in front is the one opened or worked in last, so a rotation from the desktop keeps in front the card being typed in.
  - Opening the notes while the agent shows puts the notes in front and the agent behind them, still mounted — its conversation, draft and attachments kept, out of sight and out of the tab order (`inert`). Closing the card in front shows the one behind.
  - Which cards are open is remembered as on the desktop; which is in front is not, and the agent is in front when both open together.
- **Desktop** — wider than 900px: as above.

Under 900px the document's column is the whole pane, whatever *Body margins* says, with the gutter rules of *Outline, collapse and the way back* (one slot for a heading's chevron and handle). On a phone the pane's side padding is 32px.

**The phone's header.** The back button at the left, More at the right, and between them two lines: the filename over a glass segmented control, **Text · Notes · Agent** (*內文 · 筆記 · Agent*).

- The filename is semibold at `--text-sm`, cut with an ellipsis, followed by a small `chevron-down` while the document has an outline.
- On a phone turned sideways (no taller than 500px), which has width to spare and little height, the header is one line, the filename beside the control.
- The filename stays in the header (§ Result viewer); a press on it opens the outline (below).
- The control is a `tablist` named *Reading panes* (*閱讀區塊*): each segment a `tab` controlling its pane (`aria-controls`), ← and → moving between them, and the track's full 44px height its hit area.
- Notes and Agent are drawn from the first paint wherever the document can become editable, disabled until it is, so the header does not change shape under the reader's thumb. A viewer whose document can never be edited draws the filename alone.
- The control is not drawn on the Original view, which is the file alone. There the header is one line: the back button (*Close*), the filename centred, and at the right a capsule of **Download** and More ([pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Phone*). The file viewer draws the same one-line header on a phone ([media-viewer.md](./media-viewer.md) § The shell).
- Find, the *Outline* button and the Notes and Agent toggles leave the header: on the Markdown view and on a PDF's Original view **More's first item is *Find*** (*搜尋*), above the facts, and the outline is the filename's.
  - On the Markdown view **Download Markdown** follows *Find* in More, and leaves the header too.
- A save that failed says *Not saved* after the filename, in the danger colour, as it does beside the title on the desktop.

**One pane at a time, none unmounted.** The document, the notes and the agent stand in one grid cell under the header, full width, on the paper (no card surface, no radius, no shadow — a pane is the page, not something floating over it).

- The panes not shown are `visibility: hidden` and `inert`, never `display: none`: a pane out of layout reads as zero height and zero scroll, and the current section the composer offers, the way back, the outline and a thread following a live answer all measure the panes they are not showing. So switching keeps the document's scroll and an open editor's place, the notes' scroll and caret, and the agent's conversation, draft and attachments.
- The notes are mounted with the editable copy. The agent is mounted the first time it is shown or asked, then kept until the viewer closes: a reader who never opens it costs no conversation read, even where a wider screen left its card open.
- The notes card's head and both cards' close buttons are not drawn: the control is how a pane is left.
- The phone always opens on Text, and switching writes nothing to the remembered layout (*Column widths*).
- When the window leaves the phone layout, the pane that showed opens as its card (that card is then remembered open, as the toggle would remember it). An agent mounted behind another pane stays mounted, hidden, until its toggle opens it or its close button closes it — a rotation never drops a draft.
- Entering the phone layout shows the pane holding focus, else Text, and keeps an agent whose card was open mounted.
- Focus left in a pane a jump or a button hides goes to the switch's segment for the pane now shown, which raises no on-screen keyboard; a jump that lands on a block moves it on from there.

**The status note and the live region.** The status note stands at the foot of the text, as on the desktop. While Notes or Agent shows, a note raised there — *Copied*, a block deleted, an image too large, a section the composer had no room for — stands over that pane instead, under the header, since the agent's composer holds the pane's foot. The viewer's one polite live region sits outside every pane, so what it says is read whichever pane shows.

- **Back goes to the text first.** On Notes or Agent the back button is named *Back to the text* (*回到內文*) and shows Text, as Escape does; on Text both close the viewer.
- **Find and the way back belong to the text.** More › *Find* and Ctrl/Cmd+F show Text and open the find bar there. On a PDF's Original view they open the original's own bar.
- **The selection stays with the text.** The composer reads the document's selection (§ The agent panel) only while Text shows, so a passage left selected behind another pane is never sent unseen; a passage goes to the agent through *Ask the agent*.

**What crosses panes.** Each route the desktop has into a card has its phone form. The rule: a reader is taken to another pane when what they asked for is there, and is left where they are when the work happens in front of them.

- **An ask that waits in the composer switches to Agent** — *Ask the agent* from the selection toolbar, a block's menu, the notes' toolbar or a notes block's menu, and an outline row's *Add to the agent's context* — with the passage or section in the composer, as on the desktop.
- **An ask that sends at once stays where it was asked** — a skill from the toolbar or the slash menu, an outline row's *Translate this section*: the reader keeps reading while the agent works, and its edits land in the text they are looking at.
  - The Agent segment says what happens there: **a spinner while a turn runs, then a dot until Agent is shown** — an answer, or a failure, waiting.
  - Its name says it too (*Agent, answering* / *Agent，回答中*; *Agent, new answer* / *Agent，有新回答*).
- **Quote in notes stays on Text.** The status note says *Added to notes · View · Undo* (*已加到筆記 · 查看 · 復原*).
  - *View* shows Notes on the excerpt, washed.
  - *Undo* takes it back as ⌘Z would, the reader staying in the text and the dot going with it.
  - The Notes segment carries a dot until Notes is shown (*Notes, new content* / *筆記，有新內容*).
  - An excerpt already there says *Already in notes · View*.
  - An answer block's *Add to notes* stays on Agent, and the same dot says it went in.
- **A link to the text switches to Text** — an answer's section or block link, an excerpt's link or a block reference in the notes, an outline row picked from Notes or Agent — and leads there as on the desktop: the heading or passage near the pane's top and washed, once the pane has been drawn, so the wash is seen.
  - **The way back is then the pane the reader came from**: the pill reads *Back to Agent* (*回到 Agent*) or *Back to notes* (*回到筆記*).
  - A press on the pill, or ⌘[, shows that pane again where it was — or, once the window has widened out of the phone layout, opens its card or brings it forward.
  - A way back within the text that ⌘[ takes while Notes or Agent shows shows the text first, so the reader sees where it lands.
  - The way back goes on the next jump, on a switch made with the control, and once the reader has scrolled more than a screen from where the link led — they have started reading there.
- **A backlink marker, and the block menu's *See the excerpt in notes*, switch to Notes** on the excerpt, washed, focus not given to the notes editor, which would raise the on-screen keyboard.

**The outline on a phone** is the filename's panel, opened under the header across the window — 8px from each side, down to 16px above the window's foot. Its rows are 44px, and each row's two actions are always drawn, 44px each, since a finger has no hover to reveal them. A jump from another pane shows Text first (above).

**Two taps to edit, with a finger.** A click opens a block's editor (§ Editing), which on a phone raises the on-screen keyboard over half the text on every tap, while a finger on a phone mostly reads — it scrolls, it taps to dismiss. So:

- A tap with a finger **selects** the block it lands on: the block selection's wash and its handle, without the keyboard selection's hint bar, and no editor. A finger is the press's own `pointerType`, not the layout: a pen or a mouse keeps the click, on any layout.
- **A second tap on that block opens its editor**, the caret where the tap landed.
- A tap that ends a native text selection only ends it.
- The first three times a tap selects a block the status note says *Tap again to edit* (*再點一下即可編輯*), counted in the browser (`localStorage`).
- A long press still makes the platform's own text selection, which gets the selection toolbar and stays a read-only selection rather than opening an editor; the handle's menu has the same actions for whole blocks.

**Touch sizes.** Under a coarse pointer:

- Every text field the viewer focuses is at least 16px — the block editor and the notes, the formula field, the find field, the composer, the editor of a sent message, a conversation's name, the PDF's page field — since Safari on iOS zooms the page into a smaller one and leaves it zoomed.
- The pill and the status note's text buttons are 44px tall.
- An outline row's actions are always drawn, without hover.
- On a phone the notes, a full pane, are set at the document's reading sizes rather than the card's.

**The on-screen keyboard.** Safari on iOS — 26 and 27 alike — lays the keyboard over the page: the layout viewport, `100dvh`, `innerHeight` and a fixed box keep their size, only the visual viewport (`window.visualViewport`) shrinks, and a field focused near the foot pans the visual viewport, which carries the header off the top. No shipped Safari has `interactive-widget` or the VirtualKeyboard API. Chrome on Android since 108 and Firefox on Android since 132 do the same by default (`interactive-widget=resizes-visual`), and the page does not opt out of it, so what follows holds there too.

So while a text field inside the viewer has focus — the block editor, the notes, the composer, the find field, the PDF's page field — the viewer's box follows the visual viewport:

- **The box.** When the visual viewport is at least 100px shorter than the viewer's box (a keyboard, not the shortcut bar an iPad shows over a hardware keyboard), the box stands at the visual viewport's top (`offsetTop`) at its height. So the header stays on screen and the pane — the agent's composer at its foot — ends where the keyboard begins.
- **The overlay.** Meanwhile the overlay behind the box is drawn in the paper's colour rather than the scrim, so the strip a keyboard still sliding up leaves uncovered is not the library under it.
- **The caret.** Then the caret's line is scrolled into its pane, 24px clear of the pane's foot, but never past the top of the box revealed, which for a caret with no box of its own is its element's and can be taller than the pane. In a textarea, a contents page's line editor, the line is measured on a hidden copy of the text before the caret, since those lines wrap on a phone. The agent's thread keeps its foot where it was (§ The agent panel).
- **When it is measured.** On the visual viewport's `resize` and `scroll`, and again every 50ms for 600ms after a field takes focus, since WebKit fires one `resize` as the keyboard's animation starts.
- **When it is dropped.** At once when focus leaves the fields, since WebKit reports the close only after its animation:
  - on `blur`, read on capture rather than from `focusout`, which Chrome sends a field unmounted as it loses focus (a block's editor closed by a tap on another block) only once it has left the page;
  - on focus arriving anywhere else, since WebKit sends no `blur` at all for a field unmounted with focus (the editor closed by Escape);
  - when the page is hidden.
- **When it does nothing.**
  - Under a pinch zoom (`scale` above 1.01).
  - Where the browser has already shrunk the layout for the keyboard (a page that opts into `interactive-widget=resizes-content`, an Android web view that resizes), since the box and the visual viewport then agree.
  - When the visual viewport is under 320px — a phone held sideways, where the viewer's header and the agent's composer alone would fill it. The browser's own pan then shows the field, carrying the header off the top.
- The other dialogs, bottom sheets on a phone, do not follow it.

**Safari's bottom bar.** The viewer's box is its overlay's — `position: fixed; inset: 0` — rather than `100dvh`: since Safari 26, WebKit ends a fixed box at the top edge of the floating tab bar, so the foot of a pane is never under the bar, and nothing pads for it.

**No `viewport-fit=cover`.** The page does not opt into `viewport-fit=cover`. In a portrait Safari tab the safe-area insets are 0 either way, and a page that opts in has to pad all four edges on every screen — the app's shell and the public pages too — so a phone held sideways keeps Safari's margins beside the notch.

## Rules

- **Auth state comes from `GET /api/me`.**
  - Unauthenticated → the sign-in page.
  - Signed in on `/` → `/files`, or the destination the tab kept for after sign-in (§ The pricing page); locale-aware, client-side.
  - Login is a plain link to `/api/auth/login` (server redirect flow, no client OAuth).
- **The web app calls only `/api/*`,** plus the one full-page navigation of the server redirect flow (`/api/auth/login`).
  - Session cookie, `credentials: include`.
  - A custom `X-Requested-With` header on mutations (CSRF pairing with SameSite=Lax).
- Frontend renders only what the backend returns — empty states are real states, never fabricated sample data.
- **Uploads never pass through a Nuxt route.**
  - `/files` posts its multipart body to `/api/library/documents`, which Caddy sends to FastAPI like every other `/api/*` request.
  - There is no server route, no Nitro handler and no Node buffer in the path.
  - The one local-development caveat is the dev proxy rather than an exception to that. `nuxt dev` pipes `/api` and `/v1` to `http://localhost:8000` — the native `uv run uvicorn` default and the port `docker-compose.yaml` publishes for `api` — so the session cookie stays same-origin. It streams the body through without touching it.
  - The proxy's target is fixed on purpose: the proxy exists only under `nuxt dev`, never ships in a build, and the root `.env` does not reach `nuxt dev` (Nuxt reads `.env` from `apps/web`).
  - The conversation stream ([chat.md](./chat.md)) takes exactly these two paths. `EventSource` opens the relative `/api/conversations/{id}/events` URL, which Caddy routes to FastAPI in production and the dev proxy pipes through in development, with no Nitro handler or Node buffer on either. A separate API origin for the stream would put the session cookie cross-origin, which is the one thing the same-origin split exists to avoid.
- `curl` and connector instructions live in the settings dialog's *API keys* and *MCP Connector* sections (`?settings=keys`, `?settings=mcp`) — the library is for reading a document, not for learning the API.
- **Every control has a visible focus ring:** a 2px accent outline at 2px offset, never removed, never replaced per component.
  - A region is not a control. One focused only to hold or move focus, a dialog's panel or the layout's `main` (the skip link's target), draws no ring.
  - The Files list and the PDF viewer's pane, regions that are also tab stops, draw their ring inside their edge and only while the keyboard moves focus (§ Files, *A menu is not mouse-only*; [pdf-viewer.md](./pdf-viewer.md) § Stage 1: the Canvas 2D viewer, *Accessibility*).
- **A tab left open across a deploy moves to the new build by itself.** The authed pages are client-rendered and long-lived — `/files` is a tab people keep for days — so without this a release changes nothing for them until they happen to reload, and a fix to the viewer looks like it never shipped. Code: `app/lib/build-update.ts`, `app/plugins/build-update.client.ts`.
  - **Detecting a new build.** The app compares its own build id with `/_nuxt/builds/latest.json` (Nuxt's app manifest; nothing new is served) whenever the tab becomes visible. It also listens to Nuxt's own periodic check. A failed check is silence, never an error — the next one will do.
  - **When it reloads.** Once a newer build exists the page reloads at the first moment that costs nothing: immediately if the page is idle, or when the page's last *hold* is released.
  - **Holds.** A hold is how a page says "not now".
    - `/files` holds while its upload queue is non-empty, while a name is being edited, while the result viewer is open, and while its Agent card — open or closed, since a closed one keeps them — holds an unsent draft, a picked command, a quote or attachments, or a turn runs in it (§ The Files page's Agent card), because a reload would drop files still waiting to upload, lose the reader's place or drop what the card holds.
    - The console's *Redeem codes* holds while a batch is being created and while its codes are shown, the one time they are ([admin.md](./admin.md) § Pages).
  - **A navigation under a hold** is not turned into a reload by this check either. It runs as a client-side one — or not at all, when the holding page refuses it, as the created codes' dialog refuses Back. The reload follows the last release; a page that is left releases its holds as it unmounts.
  - **Nuxt's own reload is outside that.** Once Nuxt's periodic check has found the new build, its chunk-reload plugin (`experimental.emitRouteChunkError`, `automatic` by default) turns every navigation that goes on into a full load of its target, hold or not. So only a navigation the holding page refuses keeps what it holds, and `/files` with uploads still queued loses them to a folder opened then.
  - **Parts outside a page's first load:**
    - on `/files`, the result viewer and the Agent card's chat (`ResultViewer`, `ChatPanel`);
    - in the signed-in layout — `/files` and every `/admin` page alike — the settings dialog's Agent section, the only part with the rich editor (TipTap/ProseMirror, KaTeX), its own chunk (`LazySettingsAgentSection` in `SettingsDialog.vue`).
  - Each such part is fetched at idle once its page has mounted (`useIdleWarmUp`: `requestIdleCallback` with a 3 s timeout; a 1.5 s `setTimeout` where the browser has none, Safari), so it opens at once later. Every signed-in page still downloads the editor's chunk, after the load rather than with it.
  - **A warm-up that fails runs the build check** (`$buildUpdate.check()`), which reloads onto the new build under the page's holds, a non-empty upload queue kept. Nuxt's chunk-error reload covers only a chunk that fails during a route navigation — opening Settings is a query push — so without this a lazy part whose chunk a deploy has since replaced would render nothing.
- **The browser tab title is the site name (`app.name`) on every page,** set once in `app.vue`. Authed pages do not set per-page titles, so the tab reads "Ema Paper" across tab switches. The public pages override it with their SEO titles.
- **i18n:** every user-visible string goes through the catalog; en and zh-TW ship together.
  - Locale switching lives on the sign-in footer and, once signed in, behind the account menu's Language row (§ The account menu). Both are real links, since the locale lives in the URL: every page is under `/en` or `/zh-TW`, and the bare root is sent to the browser's language (§ Search engines, *The locale in the URL*).
  - A locale's own name comes from the i18n config; its name in the language being read comes from the catalog (`language.<code>`), so adding a locale means adding that line to every catalog and the locale to the API's `WEB_LOCALES` (`apps/api/src/sightread/config.py`), which is the list sign-in may return the visitor to ([auth.md](./auth.md) § 1).
  - The sign-in link passes the locale to `/api/auth/login`, which returns the visitor to `WEB_URL/<locale>`, the same one ([auth.md](./auth.md) § 1).
