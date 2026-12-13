# The app's settings

The native apps' settings (iPhone, iPad, and the Mac app's Settings window): the web's settings dialog ([web.md](./web.md) § The settings dialog) without anything that buys. The Mac app follows it ([mac.md](./mac.md) § Screens, *Settings*). The models are `apps/shared/EmaCore/Settings/`; the iOS views are `apps/ios/EmaPaper/Settings/`.

## The screen

- The entry is `SettingsView`, which takes no argument and reads `AppModel` from the environment.
- It brings its own navigation, so a host shows it as a root: a tab, a sheet or the Mac's settings window, never pushed inside another stack.
- In a regular width (an iPad, the Mac) it is a sidebar and a detail, as the system's Settings app is: the sections in the sidebar, the open one in the detail.
- In a compact width (an iPhone) it is a list of the sections, and a row pushes its section.
- Each sidebar row has its glyph white on a small rounded square of the section's own colour, as the web's section list and the system's Settings have.
- The open section is kept per scene (`@SceneStorage("settings.section")`); *General* until one was picked.
- `SettingsDetail(section:)` is one section with no navigation of its own, for a host that has its own.
- The seven sections are the web's, in its order: General, Preferences, Account, Usage, Agent, API keys, MCP connector.
- Every figure, model and setting shown is the API's. Empty is a real state, and says so.

## General

- **Theme**: a segmented *System · Light · Dark*. It is kept in the app's settings per user id (`settings.theme.<user id>`), so another account on the device keeps its own.
- The theme applies to the whole app through `preferredColorScheme`, by the modifier `.settingsAppearance()`. The host puts it on its root view; `SettingsView` carries it too, so a settings window follows it.
- Signed out, or before the account is known, the theme is the system's, and the control is disabled.
- **Language**: the language the app shows, by name. The row opens the app's page in the system's settings (`UIApplication.openSettingsURLString`), where the system keeps a per-app language. The app has no language list of its own.
- **Reader › Body margins**: a segmented *None · Narrow · Standard · Wide · Widest*, the web's five steps ([web.md](./web.md) § Body margins).
  - It is kept in `@AppStorage("reader.margins")` as `none`, `narrow`, `standard`, `wide` or `widest`, which the document view reads.
  - A stored value that is no step reads as `standard`, which is also the value until one is picked.
  - On iPhone and iPad the line under it says a narrow window gives the text its whole width. On the Mac a narrow pane narrows the margins first, then the text, and its line says the margins narrow before the text does ([mac.md](./mac.md) § Screens, *Document*).

## Preferences

One group, *PDFs and images*, of two rows ([web.md](./web.md) § The settings dialog, *preferences*):

- **Convert on upload**: a switch, the parse agent's `auto_convert` (`PUT /api/agents/parse/settings {auto_convert}`). It shows `auto_convert` of `GET /api/me`.
- **Open on**: a segmented *Original · Markdown*, the reader's `default_view` (`PUT /api/me/preferences {default_view}`). It shows `default_view` of `GET /api/me`.
- A change shows at once and is saved. A refused save puts the control back and says why under the group.
- A saved change reads `GET /api/me` again, so the Files screen's size check and a document's first view follow it at once.
- The line under the group says a document remembers the view it was last read in, and that every other kind of file is kept as it is.

## Account

The Account tab's own content (`AccountView`, [ios.md](./ios.md) § Screens, *Account*): the address, the plan and the credits left, *Privacy Policy*, *Terms of Service*, *Acknowledgements*, *Sign Out* and *Delete Account*.

- On the Mac the two legal pages open in the default browser through `openURL`; the iPhone and the iPad keep the in-app browser.

## Usage

The plan, the credits and the limits the API reports, as facts ([billing.md](./billing.md) § The billing answer). App Store guidelines 3.1.1 and 3.1.3 shape it ([mac.md](./mac.md) § Platform and App Store):

- No *Upgrade*, *Subscribe*, *Manage subscription* or *Top up*; no checkout and no portal.
- No price, no plan to buy and no pack on sale; `GET /api/billing/catalog` is never read.
- No redeem code, no redeem field and no line that says where credits or plans are bought.
- A pack is never named by where it came from: a bought, a redeemed and a granted pack each read *Added {date}*.
- `checkout_available` and `pack_checkout_available` are not read.

**Reads.** `GET /api/billing` and `GET /api/sandbox`, both when the section opens, on a pull to refresh and on its refresh button.

**Plan**:

- The plan's name: *Free*, or the plan id as the API names it, capitalized.
- One line of what it gives: the credits per period, the storage, the parses at once, and a sandbox or none (`plan`).
- Under it, as facts:
  - a subscription that renews: *Renews {date}*;
  - `cancel_at_period_end`: the plan runs to the period's end, then Free;
  - a lapsed subscription (`status` not `active` or `trialing`): its status;
  - a granted period (`period.source` `grant`): the plan runs to its end, then Free, and how many banked days follow (`plan_grant.days_banked`);
  - under a subscription with banked days: they wait until it ends;
  - `pay_reachable: false`: the subscription shown may be behind.

**Usage limits**:

- **Credits**: `period.spent / period.granted` as a bar with *N% used*; under it, *Resets {period.end}* and *R of G left*. An overdrawn period reads 100 % and 0 left.
- **Storage**: `workspace.bytes / workspace.quota_bytes` of `GET /api/sandbox` as a bar; under it, *U of Q*, and *Files · Trash · Revisions* with the parts that hold anything.
- *Last updated* with the time of the last answer.

**Extra credits**:

- Shown on a paid plan's period (`plan.id` not `free`) and to any reader holding a pack.
- The heading carries the balance of the active packs (`packs.remaining`).
- One line: the plan's credits are spent first, and the pack expiring first next.
- The three newest packs, each with a dot lit while it is `active`, *Added {purchased_at}*, *Expires {expires_at}*, and granted, spent and left; a refunded one reads *Refunded* and an expired one *Expired* in place of what is left.
- *See all N* pushes the list of every pack.
- With none: *No extra credits.*

**Rates**:

- A parse's credits per page (`rates.parse_per_page`).
- A web search's credits per call (`rates.web_search_per_call`), when the deployment offers one.
- Each priced model's credits per 1K tokens of input, output, cache read and cache write (`rates.chat`), by model id, in id order. The app links to no web page, so the rates the web's `/rates` page carries are here.

**Sandbox**:

- On a plan that gives one (`granted`) and a deployment with a runner (`state` not `unavailable`): its state as a dot and a word, when it was last used, *Stop* (unless it is `stopped`) and *Reset*.
- *Reset* asks first: installed packages and shell state go, documents, notes and history stay ([sandbox.md](./sandbox.md)). `POST /api/sandbox/stop` and `POST /api/sandbox/reset` answer 204, and the sandbox is read again.
- On a plan without one: one line saying the chat agent works without it.
- With no runner: one line saying the deployment has none.

**Errors** show in the group whose read or action failed.

## Agent

A segmented control of the registry's agents (`GET /api/agents`: *Parse* and *Chat*); `check` is no tab, its settings are *Parse*'s *Format check* ([web.md](./web.md) § The Agent section).

**Saving.** A switch or a picker shows its change at once and saves the one field (`PUT /api/agents/{agent}/settings`). A refused save puts the field back and says why. A save answered after a later change of the same agent neither puts it back nor overwrites it. The answer, the stored settings, replaces the shown ones.

**Limits** are `GET /api/me`'s: `prompt_max_chars`, `instructions_max_chars` and `memory_max_chars`; the memory file's is its own `max_chars`. Every count is the trimmed text's code points, as the server counts. Save is disabled past the cap, and the count turns red.

**Parse**:

- **Model**: the deployment's parse model as a monospaced fact, or a line saying the deployment names none. Under it, the coordinate convention (`bbox.format`).
- **Prompt**: *Default* or *Edited*; it opens the prompt editor (below).
- **Failed pages**: the fallback model (`settings.fallback_model`) or a line saying there is none; the switch *Retry blocked pages on it automatically* (`auto_fallback`), disabled with no fallback; and the line that it is also the first choice when failed pages are retried.
- **Format check** (the `check` agent): the switch *Check automatically after converting* (`auto_check`) with its line; the check's model as a fact; *Effort* (the five levels); *Instructions for the check* with a count, *Cancel* and *Save*; and *Advanced: replace the whole system prompt* over the check's prompt editor.

**Chat**:

- **Model**: a picker of `GET /api/agents/chat/models`, each by its `name`, else its `id`. The current one is `settings.model`, else the models' `default`, else the first. A stored model the list does not carry is still shown as the current one. A pick saves `model`.
- **Effort**: a picker of the five levels, labelled as the composer labels them. A pick saves `effort`. The composer's model sheet reads the same setting.
- The line that a change of effort, prompt, instructions or memory rebuilds the next turn's cache.
- **Compact idle conversations** (`idle_compact`), with its line.
- **Instructions**: the saved `instructions` in a plain text editor with a placeholder, a count, *Answer language* and *Translate into* (*Follow the interface language* or one of the web's eight languages; a stored tag outside them is still shown), the line that a saved change applies from the next turn, and *Cancel* and *Save*.
  - Both are disabled until the text or a language differs from what is saved. Save is also disabled while changed text is past the cap.
  - Save writes the two languages and, only when the text changed, the instructions, in one `PUT`. Empty instructions are `null`.
  - *What the agent receives* opens `GET /api/agents/chat/context?locale=` as a list of the parts in their order, each with its size in characters, opening onto its text.
  - *Advanced: replace the whole system prompt* opens the chat agent's prompt editor, with the note on what a replaced prompt gives up.
- **Memory**:
  - The switch *Let the agent remember on its own* (`memory_auto`) and its line.
  - From `GET /api/memories`: filter chips *All*, *Terms*, *Preferences*, *About you*, *Documents* with counts, and a search field over the text.
  - Rows sorted by kind, then pinned first, then the most recently changed. Each shows the kind, the text with a pin when pinned, the scope (*All documents* or *Only in “<document>”*), the date it changed, the conversation it came from while it exists, and *Always loaded* when pinned.
  - A row's swipe and context menu hold *Pin*/*Unpin* (saved at once, put back when refused), *Edit* and *Delete* (asked first).
  - *Edit* opens a sheet with the text, the kind and, for a memory of one document, the scope; it saves `PUT /api/memories/{id}`.
  - *Add Memory* opens the same sheet empty, for every document, and saves `POST /api/memories`.
  - Two lines: `/translate` reads the terms and never changes memory; deleting a conversation keeps what was saved from it.
  - *Pause memory* or *Resume memory* (`memory_paused`); paused, a line says the memories are kept but not used, and the list dims.
  - *Clear all memories*, asked first (`DELETE /api/memories`).
- **Memory file**: `GET /api/agents/chat/memory-file` in a monospaced editor, a count against its `max_chars`, *Cancel* and *Save* (`PUT`). A 409 says a turn is running.
- **Tools**: the chat agent's `tools` as monospaced chips, read only.
- **Skills** (`GET /api/skills`):
  - A row: the monospaced name, *Built-in* for a built-in, the description, and the two toggles */ command* (`user_invocable`) and *Auto* (`model_invocable`), each saved at once and put back when refused.
  - A tap opens the skill editor: name (read only on a built-in), argument hint, when to use, the two switches, and the body with a count against `prompt_max_chars` and an *Insert $ARGUMENTS* button.
  - Its foot holds *Restore Default* on a built-in (disabled while every field is the default; it refills the fields and Save writes them) or *Delete Skill* on one of the reader's own, asked first.
  - *New Skill* opens it empty. A name must match `^[a-z0-9][a-z0-9-]{0,63}$`; one that does not is said under the field and Save is disabled. The server's refusals (a taken name, a reserved one, the cap) show in the editor, which stays open.
- **Subagents** (`GET /api/subagents`):
  - A row: name, *Built-in*, description, the model or *Follows the conversation*, and its tools' count with *read-only* or *can edit*.
  - The editor: name, model (*Follows the conversation* or the chat models), when to use, *Can change files* (`writes`), the tools (`view_page`, `view_figure`, the editor marked *view only* while `writes` is off, and `bash`, which needs `writes` and is unchecked when it is turned off), and the prompt; *Restore Default* or *Delete Subagent*. At least one tool is needed to save.
- A skill's and a subagent's editor sends every field it shows; a subagent with no model sends `model: null`, the conversation's.

There are no upstreams to choose and no keys to paste, as on the web.

## API keys

- The app creates no key. `POST /api/keys` takes the signed-in web session alone ([api.md](./api.md) § The app's bearer): a leaked app token must not mint a credential that outlives it.
- The active keys (`GET /api/keys`), newest first: the name, the prefix, when it was made and last used.
- A row's swipe and context menu hold *Revoke*, asked first (`DELETE /api/keys/{id}`, 204). A revoked key leaves the list.
- With none: one line saying a key authorizes `/v1` requests and is created in Ema Paper in a browser. It is text, not a link.
- **REST API**: the `curl` example for `POST {EMA_API_URL}/v1/parse` with a placeholder key, with *Copy*.
- The keys are not cached.

## MCP connector

- **MCP endpoint**: `{EMA_API_URL}/mcp`, monospaced, with *Copy*; *OAuth · no key* beside the heading.
- **How it connects**: the web's three numbered steps ([web.md](./web.md) § Pages, `?settings=mcp`).

## Caches

Kept in the account's cache folder ([ios.md](./ios.md) § Caches), each as the API sent it, and shown while the fresh answer loads:

- `settings/billing.json`, `settings/sandbox.json`;
- `settings/agents.json`, `settings/chat-models.json`, `settings/memories.json`, `settings/skills.json`, `settings/subagents.json`.

- A fresh answer replaces the cached one, and never a draft being edited.
- The memory file, the context, the keys and `GET /api/me` are not cached.
- A section's models are made for one user id; a model made for another account is dropped with its answers, so a late answer never shows under another account.
- A cache decides nothing: every action goes to the server.

## Code

```text
apps/ios/EmaPaper/
  API/SettingsAPI.swift              # the routes and payloads below
  Settings/
    SettingsView.swift               # the entry, the sections, the sidebar and the list
    SettingsStore.swift              # one account's section models, the cache helper
    SettingsComponents.swift         # shared rows: the count, the bar, the chips, the flow layout
    GeneralSection.swift             # theme, language, body margins, `.settingsAppearance()`
    PreferencesSection.swift
    UsageSection.swift, UsageModel.swift
    AgentSection.swift               # the tabs, Parse and Chat
    AgentSettingsModel.swift         # the registry, the saves, the memory file, the context
    AgentEditors.swift               # the prompt editor, the instructions, the context list, the memory file
    MemorySection.swift, MemoriesModel.swift
    SkillsSection.swift, ExtensionsModel.swift
    APIKeysSection.swift, APIKeysModel.swift
    MCPSection.swift
apps/ios/l10n/settings.json          # the part's strings, merged into Localizable.xcstrings
```

| Section | Routes |
|---------|--------|
| Preferences | `GET /api/me`, `PUT /api/agents/parse/settings`, `PUT /api/me/preferences` |
| Usage | `GET /api/billing`, `GET /api/sandbox`, `POST /api/sandbox/stop`, `POST /api/sandbox/reset` |
| Agent | `GET /api/agents`, `PUT /api/agents/{parse,chat,check}/settings`, `GET /api/agents/chat/models`, `GET /api/agents/chat/context`, `GET`/`PUT /api/agents/chat/memory-file`, `GET`/`POST /api/memories`, `PUT`/`DELETE /api/memories/{id}`, `DELETE /api/memories`, `GET`/`POST /api/skills`, `PUT`/`DELETE /api/skills/{name}`, the same for `/api/subagents` |
| API keys | `GET`/`POST /api/keys`, `DELETE /api/keys/{id}` |
| Account | `GET /api/me`, `DELETE /api/account` |

The app's bearer takes each of these ([api.md](./api.md) § The app's bearer). It never calls `/api/billing/checkout`, `/api/billing/packs/checkout`, `/api/billing/portal`, `/api/billing/redeem` or `/api/billing/catalog`.

## Tests

Swift Testing on stub `URLProtocol`s ([ios.md](./ios.md) § Tests), in `apps/shared/EmaCoreTests/SettingsTests.swift`, run by both apps:

- the real shapes of `GET /api/billing`, `GET /api/sandbox`, `GET /api/agents`, `GET /api/memories`, `GET /api/skills`, `GET /api/subagents` and `GET /api/keys` decode;
- the Usage section reads `GET /api/billing` and `GET /api/sandbox` and no other route; an overdrawn period reads full with nothing left; its cache is shown to the same account and never to another;
- a switch's save sends that field alone and takes the stored answer; a refused save is put back;
- the instructions' save sends the text only when it changed, `null` for empty text, and no language for the check; a prompt equal to the default is sent as `null`;
- a stored model the catalog no longer carries is still the current one;
- the memories' order, filter and search; a refused pin is put back; a memory widened to every document sends `document_id: null`;
- a skill's name rule, a subagent's tools in the API's order with `bash` only beside `writes`, and a refused skill toggle put back;
- the keys list from `GET /api/keys`, and a revoked key leaves it; nothing sends `POST /api/keys`;
- a refused preference is put back, the theme is kept per account, a stored margin that is no step reads as `standard`, and a count is the trimmed text's code points.
