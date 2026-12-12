# The app's agent

The native app's agent panel ([ios.md](./ios.md) § Screens, *Agent*), brought to the web panel's behaviour ([web.md](./web.md) § The agent panel, § The Files page's Agent card) on the iPhone, the iPad and the Mac ([mac.md](./mac.md) § Screens, *Agent*). It is the same conversation over the same routes ([api.md](./api.md) § Chat); this doc says what the app draws and does, and where it differs from the web.

Code: `apps/ios/EmaPaper/Agent/`, its routes and payloads in `API/AgentAPI.swift`, its strings in `apps/ios/l10n/agent.json`.

## The thread

The thread is the record (`GET /api/conversations/{id}`) plus the conversation's events, built by one pure function (`ChatThread.build`), the port of the web's `buildThread` (`apps/web/app/lib/thread.ts`). Its rules are the web's:

- A turn is live while the record's `finished_at` is null, or until its group of events holds `turn_done` or `turn_error`.
- A turn with stored assistant rounds draws from them; a live one also draws its events past the last tool call the record holds. A turn nothing of which is stored draws from its events alone.
- A `retry` drops what the abandoned attempt streamed, back to its scope's last `tool_result`; a subagent's `retry` (`parent`) restarts only that subagent's call.
- The events are read from 0 whenever a conversation is opened: the stream is the replay of the branch and then its live tail, and the server ends it once no turn is unfinished, so a finished conversation is one bounded read. What only the events say comes from it for every turn, stored or live: the commits of the diff cards, the memory lines and the *Used* line. The stream stays open, reconnecting with `after=` the last id held and backing off to 30 s, while a turn is unfinished and the view shows. An event whose id is not above the one held is never applied twice.
- When a turn ends, or the stream closes on one the record lists unfinished, the record is read again: its credits and its stored rounds replace the live ones.

**Items.** The user's message (a bubble at the right, exactly as typed), the answer's text (the reader page's renderer, below), a step group, a subagent card, a memory line, the foot of a finished answer, a failed turn's line, a cancellation, *Working…*, *Compacting the conversation…*, and the compaction divider.

**Step groups.** Every run of steps between two texts is one group: a one-line summary counted by kind in the web's order (`SUMMARY_ORDER` of `apps/web/app/lib/steps.ts`), *Read 5 times, searched once, edited 7 times*, and a chevron that opens it.

- A live turn's group is open while it is the trailing item or one of its calls still runs, and its summary is then the step in flight, *Editing document · step 9*, after a spinner.
- A message that ran a command opens its answer's first group with *Use skill NAME*.
- Thinking is a step (*Thought*), its text in the opened step.

**Steps** are read by the port of `steps.ts` (`Steps.read`): a glyph for the kind, a verb, the target in mono and a detail, never the raw tool name. A shell command loses a leading `cd "…" &&` or `;` and is read by its first program: `sed -n A,Bp`, `head`, `tail` and `cat` are *Read FILE · lines A–B*, `grep` and `rg` *Search PATTERN · in FILE*, `ls` and `find` *List*, `wc` *Count*, anything else *Run* with the program. The editor's `view`, `str_replace`/`insert` and `create`, the page and figure views, skills, the web tools, conversions, `insert_image` and the library tools each have their verb, as in the web's table. A document's own `doc.md` and `notes.md` are *document* and *notes* in the body font; a library conversation names them by the document's Files path (*notes of DL/iBOT.pdf*). A batch is *N items* with its destination.

- A finished step carries a check or a cross, a running one a spinner.
- A write carries the lines its diff added, `+N`, in the accent.
- Opening a step shows its detail on a sunken surface: a shell step's whole command (selectable, with Copy), its output, scrolling past a few lines; a write's diff card.

**The diff card.** Removed lines on a red wash, added lines on the accent's, each wrapped to its own height, hunk markers muted. A document conversation's card ends in *Applied* with **Revert** (`POST /api/library/documents/{id}/revisions/{commit}/revert`), then *Reverted* with **Apply again**, which reverts the revert's own commit, and so on. Both wait while a turn runs. The card's state is kept per tool call for as long as the panel's model lives, so switching conversations and back finds it as it was left. A card whose `edit` event has not been replayed yet shows the diff the call implies and no Revert. A library conversation's card has no Revert.

**Subagent cards.** A `subagent` call is a card: the name in mono, the task, the steps taken (the record's `tool_calls` once stored), how long it has run (live from when the panel first saw it start; the record's `elapsed_ms` once stored) and what it does now, or what it reported. It starts closed; opening it shows its own steps, from the `parent` events while it runs and from the result's `subagent` record once stored, then its report. Its write steps open their diff cards with Revert as a group's do.

**Filed.** A `download_file` result that kept a file, every `convert_file` result, an `edit` event and a library tool's result with its undo record tell the screen behind to read the library or the document again (`onChange`), once per batch of events.

**Library undo.** A library step whose result carries `library` has **Undo** at its end once the turn has ended: `POST /v1/library/undo` with the record as it came. It then reads *Undone* for as long as the model lives. A refusal shows the server's message under the step and Undo is not offered again.

**Answers.** An answer's markdown is drawn by the reader page (`ReaderView` in `.message` mode, markdown-it and KaTeX), one web view per answer, as before ([ios.md](./ios.md) § The document view). A link to `#anchor` or `doc.md#anchor` is a **section link**: the page draws it as a chip (a locate glyph and the heading on a quiet fill), and a tap hands the anchor to the screen behind (`onSection`), which scrolls the document to it. In a library conversation it reads as its text. `/files?folder=` and `/files?document=` open in the app; `http` and `https` open in the browser.

- The one page per thread the follow-up asked for is not done: the thread interleaves native rows (steps, cards, chips) between answers, and one page would have to draw them all. A page is made only for a row on screen (the list is lazy) and keeps its measured height.

**The foot.** Under a finished turn's last answer: *Copy* and *Share*, then the *Used* line and the turn's credits.

- **Used.** *Used: your instructions · 3 memories*, from the turn's `turn_start` (`instructions`, `memory_ids`); nothing when it was given neither. Each part opens a popover: the instructions as they are now (`settings.instructions` of `GET /api/agents`), or the memories by id from `GET /api/memories`, one deleted since saying so.
- **Credits.** *12 credits* in the accent, `turns[].credits`, nothing while null.

**Memory lines.** A `memory` call is not a step: each is a quiet line under its turn's answer, *Saved to memory: Term · text*, with **View** and the action its state offers, read from the memories as they are (the web's `memoryLineState`): saved → **Undo** (`DELETE /api/memories/{id}`); updated → **Undo** (`PUT` back `previous`); reverted → **Apply again**; forgotten → **Undo** (`POST` again with the call's id as `source_ref`); restored → **Remove again**; removed or unsaved → **Save again**; elsewhere and changed → View alone. The memories are read when the panel opens, when a `memory` event arrives and after each action.

**A failed turn** is said in the reader's words: the web's `turnErrorKey` table (`out_of_credits`, `storage_full`, `model_unpriced`, the timeout, the upstream's credits and rate limit, the output limit, a declined request, too many steps, a full history, a document gone, a restart, an internal error, no upstream, `compact_empty`), else *This turn did not finish. Try sending it again.* The backend's text is the line's accessibility hint. No line offers a purchase ([mac.md](./mac.md) § Platform and App Store).

**Compaction.** A compaction turn draws no bubble. While it runs the thread ends in *Compacting the conversation…* with its steps above. Done, it is a divider: a hairline, *Conversation compacted* and the focus the reader gave, **View summary** opening the summary as markdown under it, and its credits. Everything above the latest divider is dimmed. Failed or cancelled, it is the usual line.

## Following a live turn

- While the thread is at its end, what arrives keeps the last line in view.
- A drag on the thread stops the following at once; it resumes when the thread comes to rest at its end.
- Opening a group, a step, a subagent card or a summary stops it too.
- Sending, editing a message and opening a conversation go to the end.
- When the thread's box gets shorter (the keyboard) while following, the foot stays in view (`onScrollGeometryChange` on the container height); a reader scrolled up keeps their place.

## The composer

One rounded glass field, top to bottom:

1. **The context chips**, in order: the place — *This document* (fixed, faint) in a document conversation; the open folder (*All Files* at the top) in a library one, which cannot be removed — then the selection, each section, and the attachments. In a library conversation the app has no selected rows to send: `library.items` is empty.
2. **The command chip**, when a command was picked: its name in mono and its description, the field taking its arguments with the argument hint as placeholder. Backspace in an empty field, or the chip's ✕, removes it.
3. **The field.**
4. **The foot**: *Attach*, *Commands* (`/`), the model pill, the context ring, and Send, or Stop while a turn runs.

**The selection** is the document view's reading as the app passes it (`selection`), capped by `limits.selection_max_chars`: a longer one is shown in red with *Too long to send* and Send waits until it is removed. Removing the chip hides that reading until the document's selection changes. A passage an ask put there (below) stays until removed, sent, or replaced by a new reading that is not empty.

**Sections** come from an ask alone: the app has no *Add context* menu, the outline being the editor's. Each is `{heading, text}`: the heading clipped to `limits.section_heading_max_chars` with an ellipsis, the text the section's markdown from the screen behind (`sectionMarkdown`), or `null` past `limits.selection_max_chars` or when the screen gives none. At most `limits.sections_per_message`; one more is refused with *At most N sections per message*.

**Commands.** `/` typed at the start of an empty field, or the *Commands* control, opens a menu over the field. It lists the skills the reader can run (`GET /api/skills`, `user_invocable`, and in a library conversation not `document_only`), each by its name in mono, its description and its hint, then under *Conversation* `/new` and `/init`, and with a conversation open `/compact` and `/rename`. `/translate` is the built-in skill and so comes from the list.

- Typing filters it (names that start with the term, then names or descriptions that hold it); a tap picks. On the Mac ↑ and ↓ move, Return or Tab picks and Esc closes it.
- The list is read each time the menu opens, the latest read shown, *Loading…* until the first answers.
- A picked command is the chip; `/new` opens the draft at once.
- A draft typed as `/name args` whose name is a command the menu lists, with no chip, is sent as that command: on a touch screen the menu's Return is a newline.
- **Skills** are sent as `command: name` with the arguments as `text`, with the selection, the sections and the attachments.
- **`/compact`** is `command: compact` with the focus as `text`, and nothing else: no `library`, no selection, no sections, no attachments, which stay.
- **`/init`** is `command: init` with what the reader says as `text`, and in a library conversation the folder alone; everything else stays.
- **`/rename`** sends no message. A name renames (`PUT /api/conversations/{id}` `{title}`), none asks for a title (`POST /api/conversations/{id}/title` with the locale). Send shows it working; the chips stay; a refusal is said under the composer, the command kept. On a new conversation the chip goes, what was typed after it staying.

**Sending.** The draft, the chips and the attachments are taken when Send is pressed; what is typed meanwhile stays, and a refusal puts the message back ([ios.md](./ios.md) § The agent view). A conversation is made only to send its first message. On the Mac Return sends, ⇧Return starts a new line and ⌘. stops; on a touch screen Return is a newline and Send is the button.

**A send that would be refused is said before it is made.** A notice above the field, Send disabled while it stands: *No credits left this period* when `credits_remaining` is under `chat_min_credits` (`GET /api/me`), and *Your storage is full (used of quota)* when `workspace.bytes` reaches `workspace.quota_bytes` (`GET /api/sandbox`). Both are read when the panel opens, when the app comes to the front and after each turn. No *See plans*, no *Top up*: the app offers no purchase. The server stays the authority: a 402 or a `storage_full` 409 shows the notice's words as the error.

**`context_full`.** A send refused with `context_full` says that the conversation reached the plan's context and that *Compact now* or a new conversation goes on.

## Asked from the document

The screen behind puts things in the composer through one value, `AgentAsk` (`Agent/AgentAsk.swift`), which the editor makes (block menus, the selection toolbar, an outline row, the slash menu):

```swift
struct AgentAsk: Equatable, Sendable {
    var selection: String?
    var section: Section?
    var command: String?
    var send: Bool
    struct Section: Equatable, Sendable { let id: String; let title: String }
}
```

`AgentView` takes it as a binding (`ask`), handles it once and sets it back to nil. The rules are the web's (*Asked from the document*):

- A passage becomes the selection chip (markdown, as the editor gives it), a section a section chip (its text from `sectionMarkdown(section)`), a command the command chip as if picked (described from the skills list once read).
- **A sending ask sends only what it just put there**: at once only when no turn runs, nothing is being sent, and the composer held nothing before it — no draft, no command, no selection, section or attachment. Otherwise everything waits for Send.
- A passage past the cap is shown, not sent: the ask waits.
- A section past `sections_per_message` is not added and the ask does not send; the composer says *At most N sections per message*.
- An ask that waits gives the field focus, except while a turn runs. One that sends leaves focus where it was.
- The producer writes an open editor back and flushes its saves before it sets a sending ask, so the passage is in the file the agent reads.

## Editing a sent message

Under a user bubble — on hover on the Mac, always on a touch screen — a row of small controls: *Copy* and *Edit* at the right and, when the message's turn has more than one version (`turns[].versions`), a pager at the left, *‹ 2 / 2 ›*. The row is hidden while a turn runs.

- *Edit* turns the bubble into an editor in place: the text in a field after the command it ran, which stays and is not editable, the chips and attachments it carried shown as they were, *Cancel* and *Save*. On the Mac Return saves, ⇧Return breaks the line and Esc cancels. *Save* waits while the text is empty and the message carried no command or attachment.
- *Save* is `POST /api/conversations/{id}/messages/{message_id}/edit` `{text, locale}`: the record is read again, which shows the new branch, and its turn is followed as a send's is.
- The pager's arrows are `PUT /api/conversations/{id}` `{version}` with the sibling turn's id, then the record and the events are read again.
- A refused edit shows the refusal under the editor, which stays open with the text.

## The model pill and the context ring

- **The pill** is the existing model chip and its sheet ([ios.md](./ios.md) § Screens, *Agent*): the model a turn runs on and the effort it would ask for.
- **The ring** is filled to `context_tokens / context_window`: the accent to 70 %, orange to 90 %, red past it; empty on the draft and while the size is unknown after a compaction. Its accessibility value is *62K / 200K · 31 %*.
- **Its card**, a popover: the tokens and the percentage; the cache's state — *Cache warm · 42 min left* from `cache_warm_until`, counted every half minute; *Cache expired · the next message re-reads about N credits* (`recache_credits`) once passed; *No cache on this model* while null on a conversation that has run — the switch **Compact idle conversations** (`idle_compact` of the chat agent's settings, saved with `PUT /api/agents/chat/settings`), and **Compact now**, which sends `/compact`, disabled on the draft, while a turn runs and while `compactable` is false.
- **Idle compaction.** While no turn runs and the switch is on, the panel reads the open conversation again a few seconds after `cache_warm_until` less `limits.idle_compact_lead_seconds`, then every minute until the clock has passed by one; a turn it then finds is followed.

## Conversations

The list is a sheet from the bar (the history button on the tab, the thread button in a sheet or a column): the conversations newest first, the open one ticked, *New chat*. Each row's context menu and swipe hold **Rename** and **Delete**.

- **Rename** opens a field holding the title, at most `limits.conversation_title_max_chars`. The row shows the new title at once and the server's cleaned one when it answers; a refusal puts the old one back and says why. A blank field changes nothing.
- **Delete** asks first (*Delete “title”?* — the document and its revisions stay, or the files, in a library conversation) and is `DELETE /api/conversations/{id}`. When it is the open one, the first left opens, or a new conversation. A 409 says the conversation is still answering.

## Code

```text
Agent/
  AgentAsk.swift          # the ask the editor makes; an identical copy lives in the editor's tree
  Steps.swift             # steps.ts: reading a call as a step, groups, counts, diffs
  ChatThread.swift        # thread.ts: the thread from the record and the events; memory line states; turn errors
  ComposerRules.swift     # composer.ts: commands, sections, passages, the ask's decision
  AgentModel.swift        # the conversations, the stream, sending, the composer's state, edits, versions, rename and delete, reverts, memories
  StepLabels.swift        # useStepLabels: glyphs, verbs, targets, details, counted summaries
  AgentView.swift         # the panel: the thread, the bars, the following
  ThreadViews.swift       # step groups, steps, the diff card, subagent cards, memory and used lines, the foot, the divider
  ComposerView.swift      # the composer: chips, the command menu, the ring, the notice, keys
  ConversationList.swift  # the history sheet with rename and delete
API/AgentAPI.swift        # the agent's payloads and routes beyond Models.swift
```

## Tests

Swift Testing on stub `URLProtocol`s and recorded events ([ios.md](./ios.md) § Tests): reading shell commands and tool calls as steps, grouping and counting, a live group and its step in flight, a retry, the subagent card from events and from the record, the diff and the revert's commit chain, memory line states, command parsing and the menu's match order, section clipping and the passage cap, the ask's decision, the edit's request and reload, the version pager's request, rename and delete, and a `/rename` that sends no message.
