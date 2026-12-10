# Billing — plans, credits and Kano Pay

Ema Paper sells a subscription that **includes the model spend**: the operator runs every parse and every chat turn on one Kano Proxy account of its own, and what a user may run is measured in **credits** (點數) granted per period. Users connect no upstream and pick no model from a catalog; they pick a plan, and inside it a chat model from the few the operator offers.

This doc is the contract for all of that: what a plan grants, how credits are priced and kept, and how a subscription is bought and known. The numbers below are the operator's defaults, every one of them configuration.

## Plans

Two plans. Free is a platform policy, never a product at the payment provider. A paid plan is a row of `KANO_PAY_PLANS_JSON` joined to a real price in Kano Pay's catalog.

| | Free | Pro |
|---|---|---|
| Price | 0 | Kano Pay's catalog (never written into code or copy) |
| Credits per period | `FREE_CREDITS_PER_PERIOD` (150) | the plan's `credits` (5,000 in the launch configuration) |
| Period | the UTC calendar month | the subscription's paid period, as Pay reports it |
| Sandbox (`bash` in chat) | no | yes, the VM stops after 10 idle minutes (`SANDBOX_IDLE_SECONDS=600` on that deployment) |
| Workspace storage (*Storage counted* below) | `FREE_STORAGE_BYTES` (512 MB) | the plan's `storageBytes` (10 GB) |
| Parses at once | `FREE_MAX_JOBS` (1) | the plan's `maxJobs` (3) |
| Chat models | those of `FREE_CHAT_MODELS` the chat agent offers, the first named the default (*Chat models* below) | every offered, the first the default (§ Models) |
| Chat context | `FREE_CONTEXT_TOKENS` (96,000) on every model (*Chat context* below) | the model's whole window |
| Files | kept for as long as the account exists — **both** plans (*Files kept* below) |
| REST API and MCP | yes | yes |

- **Storage counted**: documents and the files of any kind kept beside them, each counted once ([workspace.md](./workspace.md) § Files), against the cap of [workspace.md](./workspace.md) § Quota.
- **Chat models**: Free runs only the models `FREE_CHAT_MODELS` names, and only while the chat agent offers them (§ Models).
  - `GET /api/agents/chat/models` lists only those to a Free reader, in the price table's order, with the first of `FREE_CHAT_MODELS` it holds as `default`.
  - Saving another as the agent's model, or moving a conversation to one, is **400**.
  - A saved model the plan does not run (kept from a paid period) is passed over: a new conversation starts on the plan's default.
  - A send or an edit to a conversation whose model the plan does not run is **400**: the reader moves it to one it does. A subagent named for such a model answers an error result, as for an unpriced one ([chat.md](./chat.md) § Subagents).
  - `FREE_CHAT_MODELS` empty gives Free every offered model.
- **Chat context**: on a plan with a cap, a conversation is held to it whatever its model.
  - The ring measures the conversation against the smaller of the model's window and the cap ([chat.md](./chat.md) § Compaction, *The cache clock and the context*).
  - A turn that leaves the conversation at `CHAT_AUTO_COMPACT_RATIO` of that window queues a compaction ([chat.md](./chat.md) § Compaction, *Compaction at the window*), so the cap below is rarely met.
  - A turn whose call reached the cap makes its next call its last, with no tool, so it answers with what it has.
  - A send to a conversation whose `context_tokens` reached the cap is refused with **409** `context_full` while it has something to compact (§ Refusals). `/compact`, idle compaction and an edit are not: they are how the conversation gets under it again.
  - The cap is held as far as `context_tokens` knows. An edit or a version switch clears it, so the next send is taken, and that turn's first call that reaches the cap makes the following call its last. A conversation can so run one or two calls past the cap per send, each billed as any call.
  - A paid plan has no cap. `FREE_CONTEXT_TOKENS` `0` gives Free none either.
- **Files kept**: everything but what the reader moves to the Trash, which is deleted for good 30 days later ([workspace.md](./workspace.md) § The Trash).
  - Nothing is deleted when a period ends or a subscription lapses.
  - A Free user over the storage cap can read and delete, not add ([workspace.md](./workspace.md) § Quota).
- **Storage is set in decimal bytes.**
  - The web app prints sizes 1000-based, as Finder does (`formatBytes`, [web.md](./web.md)), so a cap meant to read as a round number is one in decimal.
  - `512000000` reads as *512 MB* and `10000000000` as *10 GB*, where `524288000` (500 MiB) would read as *524 MB* and `10737418240` (10 GiB) as *10.7 GB*.
  - `WORKSPACE_QUOTA_BYTES` is only the ceiling a plan must fit under, so its default stays 10 GiB: no page a user sees prints it, and the console's Settings page prints it only as the bound in `FREE_STORAGE_BYTES`'s note ([admin.md](./admin.md) § Settings).
- **Every user has Free**, from the moment the `users` row exists, with no row of its own.
  - A user with no active subscription *is* on Free.
  - Empty Kano Pay configuration must not break Free.
- **Entitlements come from the plan the current period belongs to** (§ Periods).
  - The storage cap, the concurrency cap, whether the chat agent gets `bash`, the chat models it may run with their default, and the chat context cap are read from it (`ledger.storage_limit`, `ledger.jobs_limit`, `ledger.sandbox_granted`, `ledger.plan_chat_models`, `ledger.context_cap`), the first three never past `WORKSPACE_QUOTA_BYTES`, `MAX_JOBS_PER_USER` and `sandbox_configured`.
  - The worker's claim applies the same per-user cap ([jobs.md](./jobs.md) § Concurrency caps).
  - A deployment with no runner (`SANDBOX_URL` empty) gives nobody `bash`, whatever the plan says.
- **Without a sandbox the chat agent runs as it does on any deployment without one** (`TOOLS_WITHOUT_BASH`, [chat.md](./chat.md) § Tools): page and figure views, the editor, skills, subagents, memory and translation stay; only `bash` goes.
- **Only the intersection of configuration and catalog is on sale.** A paid plan whose `planId` Pay does not know, or whose price is missing from the catalog, cannot be bought and grants nothing.
  - `KANO_PAY_PLANS_JSON` says what a plan *is* (credits, storage, sandbox, concurrency); the catalog says what it *costs*.
  - [kano-proxy-cloud `billing.md`](https://github.com/yufeng-kano/kano-proxy-cloud) follows the same join.
- **Top-up packs**: a Pro user can buy more credits as a one-time purchase, a row of `KANO_PAY_PACKS_JSON` joined to a one-time product in Pay's catalog (§ Top-up packs). No third tier.
- **Redeem codes**: the operator hands out codes that grant credits — kept as a pack that was not bought — or days of a paid plan, banked and spent only while no subscription pays for the user (§ Redeem codes, § Periods *Granted days*).
  - A gift, never a sale: Free and Pro alike redeem.
  - Nothing about them goes through Pay, and nothing is refunded.
- **Operator grants**: the operator console gives an account credits — a pack that was not bought, as a code's — or days of a paid plan into the same bank, with no code in between (§ Operator grants, [admin.md](./admin.md) § Users and grants).

## Credits

**One credit is `CREDIT_USD` (US$0.002) of model cost at list price.**

- The rates below were set from 60 days of production's own usage:
  - a parse ≈ 5,150 input + 1,440 output tokens per page on `gpt-6-luna`, format and figure checks included;
  - a chat turn ≈ 115K input, nine tenths of it prompt-cache reads, plus ≈ 3K output.
- List price is the pricing reference, not the operator's cost, because the operator's Kano Proxy account runs on subscription pools.

### A parse

- A job costs **`PARSE_CREDITS_PER_PAGE` (1) per page it parses**, whatever the model, since the operator picks it.
  - The pages counted are those its `pages` spec selects, not the document's page count.
  - That covers the figure check and the format check, which are not charged on their own.
- **Charged when the job is queued**, not when it finishes: the credits are reserved then.
  - A user without enough credits never queues a parse; the refusal names the pages' cost and the balance (`402 insufficient_credits`, § Refusals).
  - A reservation becomes consumed when the job ends `succeeded`.
  - It is **released** when the job ends `failed` — the user got nothing.
- **A dedup hit costs nothing** — no model ran ([jobs.md](./jobs.md) § Dedup) — and neither does a second upload of bytes already on their way (the in-flight join, [jobs.md](./jobs.md) § Dedup cache).
- **A retry reserves the job's credits again** ([jobs.md](./jobs.md) § Retrying failed pages).
  - The job keeps its one entry, and the retry takes it back from the current period, dated then.
  - When the balance cannot cover it, the retry is refused with `402 insufficient_credits` and nothing is requeued.
  - The retry's own end consumes or releases it, as the first run's did.
  - A document is charged once, by the run that delivers it, and a job that never succeeds costs nothing however often it is retried.
  - A job with no entry — one queued before the ledger existed — reserves nothing on retry, as its first run did.
- **Re-converting** is a new job and is charged like one ([jobs.md](./jobs.md) § Re-converting a document).
- **Converting a file** kept in the library is a new job too, and is charged like one ([jobs.md](./jobs.md) § Converting a file); keeping a file costs no credits, only storage.
- A parse on a page spec that is a subset of an earlier one is a new job too.
- The worker releases a reservation in the same transaction that marks the job `failed`, and consumes it in the one that marks it `succeeded`.
- A job requeued after a crash keeps its reservation.
- Nothing refunds a `succeeded` job.

### A chat turn

- **A turn is charged by the tokens its model calls really used**, every call of the turn together; subagent calls carry the turn's `turn_id` and count with it.
  - The cost is `input × price.input + cache_read × price.cache_read + cache_write × price.cache_write + output × price.output`, each price the USD per 1M tokens `MODEL_PRICES_JSON` gives (§ Models), so each product is divided by 1,000,000.
  - The calls are summed in USD and **rounded up to whole credits once per turn**, never per call, with a floor of 1 credit.
  - A `/translate` turn is a turn like any other.
- **A turn needs a balance of at least `CHAT_MIN_CREDITS` (1) to be queued** (`402` otherwise), because its cost is not known in advance.
- **The runner settles the turn's entry after every model call**: the entry's `amount` becomes the rounded-up total so far, and the period's `spent` moves by the difference.
- **When the balance is gone mid-turn, the turn still finishes, within a bound.** The balance is gone when the settled remaining balance is zero or below, a subagent's call included.
  - From then on at most `CHAT_OVERDRAFT_MAX_TOOL_CALLS` (25) more tool calls run, the turn's own and its subagents' together, each counted as it starts.
  - A call past them answers an error result instead of running; a write already running finishes and commits as it would.
  - A subagent about to make another model call with none left stops there and reports what it has.
  - Once they are used, the turn's next model call is its last: it goes with `tool_choice: {"type": "none"}`, so the model answers with what it has, and the turn ends `succeeded` when it does.
  - Should that call still stop on a tool call, its tool calls are dropped, its text kept, and the turn ends with `turn_error` `out_of_credits`.
  - Every call is charged as usual, nothing is refunded, and the period ends in the red by what that tail cost.
  - That overdraft is not carried into the next period.
  - No screen shows a negative balance: an overdrawn period reads 0 left.
  - The bound is separate from `CHAT_MAX_TOOL_CALLS_PER_TURN`, which still caps every turn: a turn that runs out of credits stops at whichever comes first.
- **A turn the worker finishes on its own** (`fail_turn`: a shutdown, a restart, an escaped error) closes the entry at what it was charged so far, like any other terminal state.
- **A turn keeps the prices it was claimed with.**
  - The worker takes the settings in effect when it claims a turn — `MODEL_PRICES_JSON`, `CREDIT_USD`, `CHAT_MIN_CREDITS` — and the turn runs on them to its last settlement.
  - So a price changed on the console's Settings page mid-turn applies from the next turn ([admin.md](./admin.md) § Settings).
  - A turn on a model the claim's settings do not price — one priced on the page since the worker last read them — reads them again before it runs rather than fail `model_unpriced` on an old copy.
- **Usage and the ledger agree by construction.** The worker records every call's `usage_log` row ([chat.md](./chat.md)), and credits are computed from those same token counts.
- **A compaction turn is a turn like any other** ([chat.md](./chat.md) § Compaction).
  - The reader's `/compact` needs the same minimum balance and is charged by its tokens.
  - The worker's idle compaction is enqueued only when that minimum is there. A conversation it cannot afford is left as it is, and its reader pays the cold re-read with their next message instead.
  - What that re-read would cost is `recache_credits` in the conversation's payload: `context_tokens × price.cache_write`, rounded up to whole credits as a turn is ([api.md](./api.md) § Chat).
- **A web search is a flat price on top of the tokens.**
  - Each `web_search` call the turn makes ([chat.md](./chat.md) § Tools) adds `WEB_SEARCH_CREDITS` (3) to the turn's amount — the Brave Search API's list price, US$5 per 1,000 calls, rounded up to whole credits with a margin.
  - It is recorded as a `chat_tool_calls` row and settled in the same transaction, so the turn's entry carries it the moment the search is answered, whatever ends the turn after.
  - A search Brave did not answer is not recorded and not charged.
  - The settlement adds the searches to the token credits after the tokens' own rounding, so a turn of one search and a few hundred tokens costs 1 + 3.
  - Once the balance is gone the tool is refused rather than run on the overdraft: the allowance after the credits run out is for finishing the answer, not for spending more.
  - The other web tools — `search_papers`, `read_url`, `download_file` — cost no credits, only their tokens; their caps are counts, not money ([chat.md](./chat.md) § Tools).
- **A call cut short is charged for what it streamed** — a Stop, the turn's timeout, a stream that broke — and recorded ([chat.md](./chat.md) § Conversations, turns, events): stopping an answer does not make it free.
- **A title the model writes is charged as a turn's call.**
  - `/rename` with no name ([chat.md](./chat.md) § Conversations, turns, events) makes one call on the summary model (`SUMMARY_MODEL`, else the conversation's model).
  - The call is priced like any call by its tokens and rounded up to whole credits with the floor of 1, on a `chat` entry of its own with no turn.
  - The entry is reserved at nothing under the user's row lock, with `CHAT_MIN_CREDITS` as the minimum (**402** `insufficient_credits` under it); the call is made after that commit.
  - The entry is then consumed at its amount — spilling into the period, the packs and past the grant as a turn's settlement does — or released at nothing when the call failed before the upstream reported anything.
  - The bill is committed before the title is written, in a transaction of its own, so it never holds a conversation's lock with the period's.
  - A reader has **one title call in flight**, because the entry reserves nothing: calls made side by side would all pass the balance check and together run past it.
    - Another asked for while one of their title entries is still reserved is **429** `rate_limit`.
    - So the overdraft a title can leave is one call's, as a turn's tail is bounded.
    - An entry still reserved after twice `SUMMARY_TIMEOUT_SECONDS`, one a crash left, no longer counts.
  - Its `usage_log` row names no turn either (`agent` `chat`), so Usage counts it with the chat agent's.
  - A rename with a name makes no call and costs nothing.
- **A conversion the agent asks for is a parse.** `convert_file` ([chat.md](./chat.md) § Tools) queues the parse the Files page's *Convert to document…* would, charged as one (§ A parse).
  - It has its own entry on the job, reserved before the file leaves the tree, consumed or released by the parse's end; nothing goes on the turn's entry.
  - It is refused, the file untouched, when the balance cannot cover it or once the turn's credits are exhausted.
  - A dedup hit costs nothing.
  - A conversion put back on the queue when the turn ends keeps its one reservation.
  - A retry it asks for (`retry`) reserves the job's credits again as the Files page's does (§ A parse), and is refused the same way.

### Top-up packs

A **pack** is a one-time purchase of credits for a Pro user whose period is running out: one pack, bought as often as wanted, never a subscription. `KANO_PAY_PACKS_JSON` says what a pack *is* (`[{"packId": "credits", "credits": 2000, "validDays": 365}]`); Pay's catalog (`packs`, a one-time product each, `kano-pay/docs/integrating-apps.md`) says what it *costs*. Only the intersection is on sale. As with the plans, no price is written into code or copy.

- **Pro only.** A pack can be bought only while the current period's plan is a paid one (§ Periods).
  - `POST /api/billing/packs/checkout` answers **409** `plan_required` on Free.
  - No screen offers a pack to a Free user; the Free screens do not change.
  - A pack bought on Pro is still spent on Free's month if the subscription lapses: the credits are the user's.
- **A pack is valid for `validDays` (365) from the day it was paid**, not for the period: `expires_at = paid_at + validDays`.
  - It is not reset or topped up when the period rolls over.
  - What is left when it expires is gone.
- **Spending order.** A charge takes the period's grant first and the packs only once that is spent. Among the packs, the one that expires first goes before the others (`expires_at`, then id).
- **The balance.** What a charge is measured against — `available` — is the period's remaining (0 when overdrawn) plus every active pack's remaining.
  - `402 insufficient_credits` reports that sum as `remaining`, and so does `credits_remaining` in `GET /api/me`.
  - A pack is **active** while its `status` is `paid` and it has not expired.
- **The chat overdraft is unchanged** (§ A chat turn). A turn's settlement moves its delta into the period first, then into the packs. Only when both are gone does the period go negative and the `CHAT_OVERDRAFT_MAX_TOOL_CALLS` tail begin.
- **A release gives back where it took from.** A failed parse's reservation restores the period's share to the period and each pack's share to that pack, expired or not (an expired pack's credits are unusable either way). A retry takes again from the period and the packs as they stand then.
- **Refunds.** The policy the public page states: a pack none of whose credits were spent is refunded in full on request within 14 days of the purchase; nothing is refunded once any were spent.
  - The operator makes the refund at Dodo.
  - Pay reports it as `purchase.updated` with `status: refunded`, and the app marks the row `refunded`, which reads as 0 left.
  - Whatever was spent from it stays spent, and nothing is clawed back from the period.
- **Nothing is sold without Pay.** With Pay unconfigured or unreachable, Pay's checkout closed, or the pack unknown to either side, no pack is offered and a checkout for one is refused (§ Refusals).

### Redeem codes

A **redeem code** (兌換碼) is a code the operator hands out and a signed-in user types in: a gift, never a sale. A code grants one of two things, fixed when it is created:

- **credits**, kept as a top-up pack that was not bought (`credit_packs` with `source = code`, § Top-up packs);
- **days of a paid plan**, banked and spent only on days no subscription pays for the user (§ Periods, *Granted days*).

Free and Pro alike can redeem; Free still cannot buy a pack.

- **What a code is.** A `redeem_codes` row:
  - `kind`: `credits` or `plan`.
  - For credits: `credits` and `valid_days`.
  - For a plan: `plan_id` and `days`. `plan_id` is a plan of `KANO_PAY_PLANS_JSON` — the grants configured here, never a price — so a plan code works on a deployment with Pay unconfigured.
  - `max_uses`: 1 is a personal gift, more a campaign code.
  - `redeem_by`: optional; after it the code is dead.
  - `label`: the operator's note, never shown to a user.
  - `disabled_at`.
- **The code itself** is `REDEEM_CODE_CHARS` (12) characters of a 32-letter alphabet without `0`, `O`, `1` and `I`, printed and typed as `<REDEEM_CODE_PREFIX>-XXXX-XXXX-XXXX`.
  - What a user types is uppercased and stripped of everything but letters and digits, the prefix dropped, before it is looked up, so case, spaces and hyphens never matter.
  - Codes are stored in the clear — those characters, without the prefix and the hyphens — not hashed: the CLI lists them whole.
  - A code is never logged.
  - The operator console shows a code whole only in the answer that creates it, and masked after ([admin.md](./admin.md) § Redeem codes).
- **Who creates codes.** The operator, at either of two doors:
  - the console's *Redeem codes* page (`/admin/codes`, for an account holding `codes.write`, [admin.md](./admin.md) § Redeem codes);
  - `python -m sightread.codes` in the api container — `create`, `list`, `disable` ([self-hosting.md](./self-hosting.md) § Redeem codes).
  - Both doors call the same functions of `billing/codes.py`, which write into the caller's transaction and leave the commit to it: the CLI commits itself, the console with its audit record.
- **`create_codes` checks the batch** for both doors:
  - a known kind;
  - a count, uses and credits present, from 1 and within the 32-bit columns;
  - `valid_days` and `days` from 1 to 36,500, a hundred years, so `now + valid_days` and a granted period's end stay dates;
  - a plan whose `plan_id` is configured;
  - a label of at most 255 characters;
  - a `redeem_by` not already past;
  - at most `REDEEM_CODES_MAX_COUNT` (1000) codes at once.
- **Each code is printed once**, with its prefix: by the CLI on stdout, by the console in the create answer and its dialog.
- **Disabling.** A code is disabled by its printed form with the CLI, by its id in the console.
- **Redeeming** — `POST /api/billing/redeem {code}` (session + CSRF) — is one transaction under the user's row lock. The code row is locked and checked, in this order:
  1. unknown or disabled → **404** `code_invalid`;
  2. `redeem_by` passed → **409** `code_expired`;
  3. `uses ≥ max_uses` → **409** `code_exhausted`;
  4. a plan code whose plan `KANO_PAY_PLANS_JSON` no longer names → **404** `code_invalid`, until the plan is configured again (the console lists it as `plan_missing`, [admin.md](./admin.md) § Redeem codes);
  5. redeemed by this user before → **409** `code_redeemed` (one redemption per user per code, `UNIQUE (code_id, user_id)`).

  Then a `redemptions` row is written, `uses` raised, and the grant made:
  - **A credits code** adds a `credit_packs` row — `id = redeem-<redemption id>`, `pack_id = code`, `source = code`, its `credits`, `purchased_at = now`, `expires_at = now + valid_days`, `status = paid` — spent, released and retried exactly as a bought pack is (§ Top-up packs).
  - **A plan code** adds `days` to the user's `plan_grants` bank and, when no paid period covers `now`, opens the granted period at once (§ Periods, *Granted days*), so the answer can say until when.
  - A plan code of another plan than the one the bank already holds or runs is refused **409** `code_plan_conflict`.
- **The answer:** `{kind: "credits", credits, expires_at}` or `{kind: "plan", plan_id, days, days_banked, period_end}`. `period_end` is null while a paid subscription runs and the days wait.
- **Attempts are limited.** Every refusal counts as a failure on the user's row (`users.redeem_failures`, `users.redeem_failed_at`).
  - `REDEEM_MAX_FAILURES` (10) inside `REDEEM_FAILURE_WINDOW_SECONDS` (3600) answer **429** `rate_limit` with `Retry-After` until the window has passed.
  - A success clears the count.
  - The code space makes guessing hopeless either way (32¹² ≈ 10¹⁸); the cap is hygiene.
  - The code typed is never written to a log, refused or not.
- **Granted credits are packs** in every rule of § Top-up packs: spent after the period's grant, by earliest expiry, given back and taken again with a release and a retry. One difference: nothing refunds them, so their `status` never leaves `paid`.
  - The webhook and the refresh never touch them: `source = code` rows are not Pay's, and only Pay's count towards whether the refresh fetches purchases.
  - The Usage section lists them beside the bought packs, each with its source.
- **Nothing is refunded or transferred**, and the public terms say so. A code once redeemed stays used: the `redemptions` row goes with the account, and `uses` does not come down.

### Operator grants

An operator holding `users.write` in the operator console gives an account credits or days of a paid plan directly, from its Users page ([admin.md](./admin.md) § Users and grants): a failed parse's worth made good by hand, a gift, a correction. Like a code's, a grant is never a sale: nothing goes through Pay and nothing is refunded.

- **Credits** are a pack that was not bought, as a code's are. The `credit_packs` row:
  - `source = grant`, `pack_id = grant`;
  - `id = grant-<request id>`, the UUID the console's dialog makes when it opens, so a request sent twice makes one pack;
  - the credits the operator chose;
  - `purchased_at = now`, `expires_at = now + valid_days` (`ADMIN_GRANT_VALID_DAYS`, 365, unless the operator chose another number; a pack always expires);
  - `status = paid`.

  Every rule of § Top-up packs holds for it as for a code's pack:
  - spent after the period's grant, with the other packs, the earliest expiry first;
  - given back and taken again with a release and a retry;
  - never refunded, so `status` never leaves `paid`;
  - never touched by the webhook or the refresh, since only `source = pay` rows are Pay's.
- **Days** go into the bank a plan code's days go into (§ Periods, *Granted days*), through the same function (`ledger.bank_days`, which redeeming a plan code calls too).
  - A paid subscription comes first, and the days wait while it pays.
  - With nothing paying, a granted period opens at once.
  - Days of another plan than the one the bank holds or runs are refused, with nothing written: **409** `admin_conflict` (`plan_conflict`) here, where a code answers `code_plan_conflict`.
  - No `redemptions` row is written. The console's audit record is the grant's history, and it keeps the dialog's request id, so a request sent twice banks the days once.
- **What the account sees.**
  - Granted credits are listed in the Usage section's extra credits beside the bought and the redeemed packs, as *Granted credits*, added on the day of the grant.
  - Granted days show as redeemed days do, in words that name both ([web.md](./web.md) § Pages, *Usage*).
  - The operator's reason for a grant stays in the audit record and is never shown to the account.
- **One transaction**, under the user's row lock and the ledger's lock order, with the console's audit row in it (§ The ledger).

### Rates at the launch configuration

Per 1K tokens, and what the measured average turn comes to. The parse rate is the flat 1 credit per page (≈ 0.7 credits of list-price cost on `gpt-6-luna`).

| Model | input | cache read | cache write | output | ≈ per turn |
|---|---|---|---|---|---|
| `gpt-6-luna` | 0.05 | 0.005 | 0.05 | 0.25 | 2 |
| `gemini-3.8-flash` | 0.75 | 0.075 | 0.75 | 3.75 | 27 |
| `claude-sonnet-5-5` | 1 | 0.05 | 1.25 | 5 | 34 |
| `gpt-6-sol` | 1 | 0.1 | 1 | 5 | 36 |
| `gpt-5.6-terra` | 1 | 0.1 | 1 | 6 | 39 |
| `claude-opus-5-5` | 2 | 0.1 | 2.5 | 10 | 68 |

- Those are `MODEL_PRICES_JSON` values divided by `CREDIT_USD`. The table is an illustration; the configuration is the truth.
- `gemini-3.8-flash` is priced at its regular list rate, not Google's 2026 launch price. It charges no cache write, so its cache-write rate is the input rate and is never reached ([chat.md](./chat.md) § Upstream).
- A conversation on a model `MODEL_PRICES_JSON` no longer prices fails `model_unpriced` at its next turn, charged nothing, until the reader moves it to another model from the composer.
- A web search is `WEB_SEARCH_CREDITS` (3) per call on top, the same on every model.
- OpenAI bills input past 272K tokens at twice the rate. The proxy's usage report does not say which tokens those were, so this service prices every token at the base rate, and the operator carries the difference on the rare long turn.

### Periods

A user's **current period** is decided at every charge, from the subscription row and the clock:

1. A subscription whose `status` is `active` or `trialing`, whose `period_start ≤ now < period_end`, and whose `plan_id` is in `KANO_PAY_PLANS_JSON` → the period is `[period_start, period_end)` on that plan.
2. Otherwise, **granted days** (§ Redeem codes), from the user's `plan_grants` row on a plan the deployment knows:
   - a row whose open period has not ended (`now < period_end`) → that period on that plan. Its start is not compared with `now`, so a clock a moment behind the one that opened it still lands in it;
   - else a row with `days_banked > 0` → a new granted period is opened at `now`, of `min(days_banked, GRANT_PERIOD_DAYS)` days taken from the bank, its grant `ceil(plan.credits × days / GRANT_PERIOD_DAYS)` — the plan's full credits for a whole one.
3. Otherwise → Free: the period is the UTC calendar month containing `now`.

Each period has one `credit_periods` row per user. It is created on first use with `granted` = the plan's credits at that moment; `spent` moves as entries are reserved, consumed and released. A period that was never used has no row and costs nothing. Rules that follow from this:

- **Credits do not carry over.** A new period is a new row with a fresh grant; whatever was left is left.
- **Upgrading mid-month** starts the paid period at Pay's `period_start` with the plan's full grant. The Free month's row stays as it is. It is current again, remainder and all, if the paid period ends inside that month.
- **A plan change inside a period** raises the row's `granted` to the new plan's credits when that is higher, and never lowers it: credits already shown as available are not taken back. A plan change is a later `KANO_PAY_PLANS_JSON` edit — in `.env` or on the console's Settings page — or Pay reporting another plan for the same period.
- **A lapsed subscription** (any status but `active` or `trialing` — `past_due`, `canceled`, `paused` among them — or a period that ended) puts the user on Free's month at the next charge, with that month's row, which may already exist from before the upgrade.
  - `cancel_at_period_end` changes nothing until the period ends.
  - Every charge re-reads the clock; nothing depends on a webhook arriving to expire access.
- **Reservations live where they were made.** A parse reserved in one period and finished in the next consumes or releases that period's row: the entry carries its `period_start`.
- **Packs are not periods.** A pack's row lives beside the period rows under its own expiry (§ Top-up packs). A period reset leaves it as it is, and a charge reads both.
- **A trial of Pro** is the operator's call: a `subscriptions` row written by hand. Nothing in the code invents one.

#### Granted days

**Granted days** (§ Redeem codes, § Operator grants) are a bank on the user's `plan_grants` row: `plan_id`, `days_banked`, and the open granted period's `period_start` and `period_end` when one runs. The rules above hold for them, with these:

- **A paid subscription always comes first.**
  - A granted period that a paid period starts inside is cut where the paid one begins.
  - The whole days left of it go back to the bank: `floor((period_end − cut) / 1 day)`, `cut` the later of the granted period's start and the paid period's start.
  - The cut is written the moment the subscription is: the webhook or the refresh that stores it settles the period under the same lock (§ Kano Pay).
  - The cut period's row keeps its grant, spent or not.
  - When the subscription lapses, the bank opens its next period at the next charge.
  - So no granted day is spent under a paid one. A code redeemed on a paid plan waits; so do days an operator grants.
  - Every code and every grant adds to the one bank: they stack.
- **A granted period runs by the clock once it is open**: opened and not used, it runs out all the same.
  - A bank with no open period waits for the next use; a bank is never spent by time alone.
  - A longer bank runs as consecutive periods of `GRANT_PERIOD_DAYS`, the last one shorter with its grant pro-rated.
- **A granted period is a period like any other**: its `credit_periods` row is created on first use with that grant, entries live in it, the overdraft is unchanged, and `period.source` says what the period is (`subscription`, `grant`, `free`).
- **A bank whose `plan_id` is no longer in `KANO_PAY_PLANS_JSON`** is inert, and the user is on Free until the plan is configured again.
- **Deciding the period writes only under the user's row lock.**
  - A charge or a redemption, which hold it, persist the move — a granted period opened, one cut. They read the rows again under the lock, so a bank another transaction just moved is not written over.
  - The webhook and the refresh, which hold it to write Pay's subscription, persist the cut that subscription makes in the same transaction, so the days are banked whether or not a charge follows.
  - A read (`GET /api/billing`, `GET /api/me`, an entitlement check) computes the same decision from the rows and writes nothing. So it takes no lock, and holds none into the workspace's.
  - The screen shows what the next charge will persist. A period the bank opens is dated by the first charge or redemption that writes it.
- **Entitlements** — storage, parses at once, the sandbox — come from the granted plan as from a paid one.
  - The portal is not offered without a Pay subscription; Pay's checkout is.
  - A reader on granted days who subscribes has their remaining days wait.

### Refusals

| Situation | Answer |
|---|---|
| A parse whose pages cost more than the current balance | **402** `insufficient_credits`, body `{need, remaining, period_end}`. The upload is not stored and an upload ticket is not spent |
| A retry of a failed parse whose credits are more than the current balance | **402** `insufficient_credits`, same body; the retry is not queued |
| A chat send to a conversation whose context reached the plan's cap | **409** `context_full`; `/compact` is still taken (§ Plans, *Chat context*) |
| A chat send with a balance under `CHAT_MIN_CREDITS` | **402** `insufficient_credits`, same body (`need` is the minimum) |
| A turn whose balance runs out mid-way | the turn finishes within `CHAT_OVERDRAFT_MAX_TOOL_CALLS` more tool calls and ends `succeeded`; `turn_error` `out_of_credits` only when its last call still stops on a tool call (§ A chat turn) |
| A checkout for a plan not on sale, or while Pay says checkout is closed | **409** `checkout_unavailable` |
| A pack checkout for a pack not on sale, or while Pay says checkout is closed | **409** `checkout_unavailable` |
| A pack checkout by a user whose current period is Free | **409** `plan_required` (§ Top-up packs) |
| The portal for a subscription Pay does not hold — no subscription or customer of the account's at Pay, as for a plan written by hand (§ Kano Pay, *Portal*) | **409** `portal_unavailable` |
| A redeem code that does not exist or is disabled | **404** `code_invalid` (§ Redeem codes) |
| A redeem code past its `redeem_by` | **409** `code_expired` |
| A redeem code used `max_uses` times | **409** `code_exhausted` |
| A redeem code this user redeemed before | **409** `code_redeemed` |
| A plan code of another plan than the bank's | **409** `code_plan_conflict` |
| Too many refused redeem attempts in the window | **429** `rate_limit` with `Retry-After` (§ Redeem codes) |
| Pay unreachable while a user asks for a checkout or the portal | **503** `pay_unavailable`; existing subscription rows are never changed by an outage |
| Deleting the account while a subscription still renews | **409** `subscription_active` — cancelled in the portal first (§ Kano Pay, *Deleting the account*) |
| Deleting the account while Pay cannot be reached to say, for a user who has a `subscriptions` or `checkouts` row | **503** `pay_unavailable` |

- **A parse's current balance** is the period's and the active packs' together (§ Top-up packs). Its 402 body's `remaining` is that sum.
- **A parse's 402 body** is the web app's upload confirmation and the API caller's hint.
- **402's envelope** is the standard one ([api.md](./api.md) § Errors).
- **No refusal costs the caller anything.**
- **None of them ever consults the clock loosely**: the balance is read under the user's row lock in the same transaction that writes the entry.

## The ledger

The ledger's tables — `subscriptions`, `checkouts`, `pay_events`, `credit_periods`, `credit_entries`, `credit_packs`, `credit_pack_entries`, `pack_checkouts`, `redeem_codes`, `redemptions`, `plan_grants` — are defined in [database.md](./database.md) § Tables. Deleting an account takes them with it, except `redeem_codes`, which belong to no account and outlive every one that used them, and `pay_events`, which keep their rows with `user_id` NULL ([database.md](./database.md) § Rules).

- **`credit_periods.spent` is the balance's fast path and `credit_entries` its record.**
  - The two agree because every write touches both in one transaction.
  - `spent` counts the reserved and consumed entries of the period; a release subtracts its amount.
  - `remaining = granted − spent`. It may be negative only through a chat overdraft.
- **Reserving a parse** is one conditional statement under the user's row lock (`SELECT … FOR UPDATE` on `users`, which `submit_parse` and the chat send already take for their caps).
  - The period row is read or created, then `UPDATE credit_periods SET spent = spent + :share WHERE user_id = :u AND period_start = :p AND granted − spent ≥ :share` takes the period's share of the amount: all of it, or what the period has left when packs cover the rest (below). No row updated is the 402.
  - The entry is inserted in the same transaction as the job, with `state = reserved`.
  - A retry runs the same statement for the job's released entry, in the transaction that requeues the job, and moves the entry to the current period with `state = reserved` again. An entry in any other state is left as it is.
- **A pack is a `credit_packs` row written from Pay's canonical purchase** (§ Kano Pay).
  - `credits` comes from the pack's configuration when the row is first written.
  - `spent` moves as charges take from it.
  - `expires_at` is fixed at `paid_at + validDays`, `validDays` from the same configuration.
  - `credits − spent` is what it has left. It counts while `status` is `paid` and `expires_at > now`.
  - A `credit_pack_entries` row says how much of an entry's amount each pack covered, so a release or a retry can move exactly that back (§ Top-up packs).
- **Reserving with packs** runs under the user's row lock:
  1. The period row and the active pack rows are read (`SELECT … FOR UPDATE` on the period row, then on the packs, earliest expiry first) and `available` computed. Under `need` is the 402.
  2. The period's share is taken by the conditional UPDATE above.
  3. The rest is taken from the packs in order, each by its own conditional UPDATE (`credits − spent ≥ share`).
  4. The shares are recorded with the entry.

  A retry takes again the same way.
- **Settling a turn** (§ A chat turn) moves a positive difference into the period up to what it has left, then into the packs in order, then into the period past its grant — the overdraft.
  - The pack shares are recorded as a reservation's are.
  - The period row is locked (`SELECT … FOR UPDATE`) before its remaining is read. So two turns of one user settling at once read it one after the other: the second takes only what the first left of the period and spills the rest into the packs.
- **A redeemed code** writes under the user's row lock, after the code's own row.
  - For credits: the `redemptions` row, then a `credit_packs` row with `source = code`, which every rule above treats as a pack.
  - For a plan: the `plan_grants` row and, through the same period decision a charge makes, the granted period it may open; then the `redemptions` row.
  - The period decision writes `plan_grants` (a period opened or cut) under the user's row lock too, so two writers deciding it wait for each other (§ Periods, *Granted days*, which says who writes it).
- **An operator's grant** (§ Operator grants) writes the same way under the user's row lock, with the console's audit row in the same transaction.
  - For credits: the user's packs locked in their order, and a `credit_packs` row with `source = grant` added.
  - For days: the `plan_grants` row, through the same period decision a redemption makes.
- **Lock order.** Every ledger write takes its row locks in one order, on a reservation, a retry, a release and a settlement alike:
  1. the user's row, where the caller holds it;
  2. the job or the entry;
  3. the period row;
  4. the pack rows in expiry order, in one statement — the active ones, or on a release the ones the entry took from, expired or not.

  The webhook and the refresh lock the user's packs the same way before they write Pay's purchases (§ Kano Pay). So a charge, a settlement and a purchase written at once wait for each other rather than deadlock: PostgreSQL would abort one, and a settlement aborted in `_record_usage` would lose the usage row of a call already made.
- **Settling** is idempotent: the entry's `state` is the guard.
  - A job finishing twice (a requeue that raced a finish) moves `reserved → consumed` once.
  - A release of an entry already consumed does nothing.
  - A success of a job whose entry was already released does nothing and is logged.
  - The chat entry is updated by its `turn_id`, and the period's `spent` and the packs by the difference between the new and the old `amount`, so a repeated settlement of the same usage moves nothing.
- **Deleting the account** ([auth.md](./auth.md) § Deleting the account) takes the ledger with it, as it takes `usage_log`.
  - Nothing else deletes a row, except an entry's `credit_pack_entries` rows: a release deletes them as it moves their shares back, and a retry replaces them with the shares it takes again.
  - The ledger is the billing record, kept as long as the account.
  - Deleting a conversation takes its turns and sets the entries' `turn_id` to NULL, as it does for `usage_log`.
  - A parse the retention deletes ([jobs.md](./jobs.md) § Retention) sets its entry's `job_id` to NULL the same way.
  - Either way the amounts stay in the period, `spent` unchanged.
- **Periods are small** — one row per user per month or paid period — and are never swept. Entries are one per job, one per turn, and one per title the summary model writes (§ A chat turn).

What the web app reads: `GET /api/billing` (§ Routes) for the plan, the period and its balance.

## Models and the operator's upstream

- **One Kano Proxy key for the whole deployment:** `KANO_PROXY_API_KEY`, in the server's `.env` ([deployment.md](./deployment.md)). The worker and the API present it on every upstream call.
- **The parse model is fixed:** `PARSE_MODEL` (`gpt-6-luna`), one id, the same for every user.
  - Its bbox convention is resolved as [parsing.md](./parsing.md) § Coordinate conventions says.
  - The format check runs on the parse model unless `CHECK_MODEL` names another.
  - The parse agent's fallback model, if the operator sets one, is `PARSE_FALLBACK_MODEL`.
  - A user has no model settings for `parse` or `check`; their prompt, instructions and switches stay.
- **The chat models are the live catalog's priced ones, with no list of their own:** the models of the operator's Kano Proxy catalog that `MODEL_PRICES_JSON` prices, **in `MODEL_PRICES_JSON`'s order**.
  - The catalog is `GET {KANO_PROXY_BASE_URL}/openai/v1/models`, fetched live, no cache — on a group endpoint, exactly the group's model names.
  - The first is the default for a user who chose none. Free runs only those `FREE_CHAT_MODELS` names, the first of them its default (§ Plans, *Chat models*).
  - Kano Proxy decides what exists and the price table what is sold, so a model is added or withdrawn in one of those two places and nowhere else. A catalog model nobody priced is not offered, and a priced model the catalog does not list (a fallback target, a model the group dropped) is not either.
  - `GET /api/agents/chat/models` answers that list as the caller's plan narrows it, with the caller's default.
  - `agent_settings.model` for `chat` must be on it when it is saved (400 otherwise).
  - A stored choice the list later loses is still shown as the current one and refused (400) at the send that would start a conversation on it.
- **`MODEL_PRICES_JSON` must price every model the deployment runs on its own** — `PARSE_MODEL`, `CHECK_MODEL`, `PARSE_FALLBACK_MODEL`, `SUMMARY_MODEL` — and is what makes a catalog model a chat model.
  - Its shape is `{"<model>": {"input": <USD per 1M>, "cache_read": …, "cache_write": …, "output": …, "context": <tokens, optional>, "efforts": [<levels>, optional]}}`.
  - `context` is the model's context window, which the chat panel's ring measures a conversation against. A model without one is measured against `CHAT_CONTEXT_WINDOW_TOKENS` ([chat.md](./chat.md) § Compaction).
  - `efforts` are the effort levels the model takes, a non-empty list of `low`, `medium`, `high`, `xhigh`, `max` in that order, each once. A model whose upstream is fixed at one level (a Kano Proxy target such as `…-high`) names only it. A model without `efforts` takes every level.
  - A request to a model with `efforts` asks for the agent's effort when the model takes it, else for the model's first level ([chat.md](./chat.md) § Request). The reader's saved effort is not changed.
  - The API and the worker **refuse to start** with an offered model unpriced, and the console's Settings page refuses a change that would leave one so ([admin.md](./admin.md) § Settings): a model nobody priced must never run for free.
  - A chat turn whose model has no price (the list changed under a queued turn) fails with `turn_error` `model_unpriced` before its first call.
  - A subagent whose own `model` has no price answers an error result before its first call instead of running, because its calls would otherwise be charged as nothing.
- **Nothing in `MODEL_PRICES_JSON` is product data the UI shows as a price.** The web app shows credits per 1K tokens, derived by the API from it and `CREDIT_USD`, and credits per page (`PARSE_CREDITS_PER_PAGE`), both answered by the API (`GET /api/billing`), never typed into the frontend.

## Kano Pay

Payment is through **Kano Pay** (`pay.yuufeng.com`), the operator's payment service shared with Kano Proxy. The contract is the one Pay's own docs define (`kano-pay/docs/integrating-apps.md`):

- an App registered in Pay's `APPS_JSON` with a service key, a return URL, a webhook URL and its plans;
- `POST /v1/checkouts`, `GET /v1/subscriptions/:subjectId`, `POST /v1/portal`, `GET /v1/catalog`;
- signed notifications.

Pay's own backend is **Dodo Payments**, which is the merchant of record (tax, invoices, refunds, the customer portal). The App contract does not depend on it, so nothing here names the provider. Ema Paper is the second App on Pay after Kano Proxy, whose adapter (`kano-proxy-cloud/docs/billing.md` § Kano Pay adapter) this one copies.

- **Subject id** is the `users.id` as a decimal string. It never changes for an account, so a subscription found at Pay for a subject is that user's.
- **Checkout.** `POST /api/billing/checkout {plan_id}` (session + CSRF).
  - It refuses a plan not on sale (§ Plans), and answers 409 with Pay's `checkoutEnabled` false.
  - It then takes the user's `checkouts` row under their row lock. An open row for the same plan reuses its `idempotency_key`; another plan, or a completed row, replaces the row with a fresh key.
  - The key is written **before** Pay is called, so a retry after an ambiguous timeout repeats the same request and Pay returns the same checkout rather than a second one.
  - Pay's `checkoutUrl` is validated to Pay's own origin (https, or the http localhost of a local setup; the same host and port) and returned as `{url}`; the browser goes there.
  - Nothing is granted from the return redirect. The user comes back to `/files?settings=billing` (the settings dialog's Usage section), and the page shows whatever `GET /api/billing` says, which is what the webhook or a refresh has written.
- **Pack checkout.** `POST /api/billing/packs/checkout {pack_id}` (session + CSRF).
  - It refuses a user whose current period is Free with 409 `plan_required` (§ Top-up packs), and a pack not on sale or Pay's closed checkout with 409 `checkout_unavailable`.
  - It then takes the user's `pack_checkouts` row under their row lock, as the plan checkout takes `checkouts`. The same pack's open row keeps its `idempotency_key`. Another pack, a completed row, or a row whose `purchase_id` is already a `credit_packs` row gets a fresh key. The key is written **before** Pay is called.
  - `POST /v1/purchases` answers `{checkoutUrl, purchaseId, sessionId}`. The URL is validated to Pay's origin and returned as `{url}`; the `purchaseId` is kept on the row.
  - The return lands on `/files?settings=billing` as a plan checkout's does, and the pack shows once the webhook or a refresh has written it.
- **Webhook.** `POST /api/billing/pay-webhook` carries no session.
  1. It verifies `Kano-Pay-Signature`: `ts=<unix seconds>;h1=<hex HMAC-SHA256>` over `<ts>.<raw body>` with `KANO_PAY_WEBHOOK_SECRET`, compared in constant time. A timestamp more than `KANO_PAY_SIGNATURE_TOLERANCE_SECONDS` off is refused.
  2. It reads the body only for the event `id`, `type` and the subject.
  3. It **fetches the canonical subscription from Pay** (`GET /v1/subscriptions/:subjectId`) rather than trusting the body.
  4. In one transaction, under the user's row lock:
     - insert the `pay_events` row — a duplicate id is a 200 and nothing else;
     - upsert `subscriptions` **only when the fetched `version` is newer** than the stored one;
     - settle the period the rows now decide — a granted period the subscription began inside is cut, its whole days banked (§ Periods, *Granted days*);
     - mark the user's open `checkouts` row completed when the fetched subscription is paid and its `version` (epoch milliseconds) is not earlier than the row's `created_at` — the purchase that checkout started.
  5. 2xx is answered only once the rows are committed.
  - The subscription's plan must be in `KANO_PAY_PLANS_JSON` to grant anything. An unknown plan is stored with its id and grants Free.
  - A body naming another App's id is refused and logged by id only.
  - A subject that is not a user — an account deleted while its subscription still sends its ending events — is acknowledged (200 `{}`) and logged as a warning, with nothing fetched or recorded, because Pay retries a refused delivery for ever.
- **Purchase notifications.** The same route takes Pay's `purchase.updated` (`{id, type, purchase: {appId, subjectId, purchaseId, …}}`).
  - It is verified the same way and read for its id, type, App, subject and purchase id.
  - Then **the canonical purchases are fetched** (`GET /v1/purchases/:subjectId`, the subject's paid and refunded purchases) and written under the user's row lock with the event row.
  - A `credit_packs` row is **created** for a purchase not yet known whose `packId` is in `KANO_PAY_PACKS_JSON`: credits and validity from that configuration, `purchased_at` Pay's `paidAt`.
  - An existing row's `status` follows Pay's only when Pay's `version` is newer than the stored one, never backwards.
  - A pack the deployment does not configure is logged and skipped.
  - Nothing lowers a stored pack's `credits`.
  - The `pack_checkouts` row whose `purchase_id` the answer names is marked completed; an open row that holds no `purchase_id` is marked completed by a purchase paid at or after its `created_at`.
  - 503 when the fetch fails or the purchase the event names is not in the answer yet, so Pay retries.
- **Refresh.** `GET /api/billing` reconciles with Pay at most once per `BILLING_REFRESH_SECONDS` (120) per user, with the same fetch the webhook makes.
  - A missed notification is recovered on the next visit: the `checkouts` row completed and the period settled with it, as the webhook would.
  - A Pay outage leaves the stored row as it is, and the response says `pay_reachable: false`. Nothing is reset or revoked because Pay could not be reached.
  - The refresh also fetches the purchases (`GET /v1/purchases/:subjectId`, as the purchase notification does) when the user has an open pack checkout or a paid pack bought through Pay, so a missed `purchase.updated` is recovered the same way. A user with neither costs no second call.
- **Portal.** `POST /api/billing/portal` returns Pay's fresh `{url}`.
  - It is never cached, and never shown to a user without an active or lapsed subscription of their own: a user with no `subscriptions` row gets 404 `invalid_request`.
  - Pay refusing the portal with a 4xx of its own is **409** `portal_unavailable`, never `checkout_unavailable` — for example Pay's 404 when it holds no subscription or customer for the account, as for a `subscriptions` row written by hand rather than by a purchase. No checkout was asked for, and the reader is told there is nothing at Pay to manage.
- **Refunds.** Nothing here refunds.
  - A refund is asked for at the support address, decided by the operator and made by Dodo to the original payment method.
  - The subscription it ends reaches the app as any change does — the webhook or the refresh — and the period's grant is not clawed back from the ledger.
  - The policy a user is promised is the operator's, stated on the public page: a first subscription is refunded in full on request within 14 days of the purchase, a renewal is not, a failed parse is never charged, and an outage is credited or refunded pro rata.
  - A pack follows § Top-up packs *Refunds*. A refunded pack is the one refund that *is* recorded, its row marked `refunded` there.
- **Deleting the account** ([auth.md](./auth.md) § Deleting the account) is refused while a subscription still renews — `status` not `canceled`, `expired` or `failed`, and `cancel_at_period_end` false — with **409** `subscription_active`.
  - The deletion's steps are auth.md's: the subscription read fresh from Pay before any lock and written back under the user's lock, the 503 `pay_unavailable` with Pay unreachable, and the 409 `checkout_open` of a plan checkout that can still be paid.
  - Pay has no cancel endpoint, and once the account is gone its subscription could be reached from the app no more: the portal opens only for a user with a `subscriptions` row, and the same Google account signing in again is a new subject. So the reader cancels in the portal first; a subscription set to end with its period deletes.
  - An open `pack_checkouts` row refuses nothing: a pack paid after the account is gone renews nothing, and is refunded on request as any untouched pack is.
- **Errors.** Every answer that is not 2xx leaves the rows untouched.
  - Checkout and portal answer 503 `pay_unavailable` when Pay is unconfigured, unreachable, answers 5xx, or answers something that does not validate (a checkout URL off Pay's origin, a portal URL that is not https).
  - Checkout answers 409 `checkout_unavailable` when the plan is not on sale, Pay's checkout is closed, or Pay refuses with a 4xx of its own (a subscription or an open checkout already stands).
  - The portal answers 409 `portal_unavailable` when Pay refuses it with a 4xx (*Portal* above).
  - The webhook answers 401 `auth` for a bad or stale signature, 400 for a body it cannot read, 413 past 64 KB, and 503 when the canonical fetch fails or Pay has no subscription for the subject yet. Pay retries, and nothing is recorded.
- **Catalog.** `GET /api/billing/catalog` is public and answers `{available, plans: [{plan_id, name, amount, currency, cycle, credits, storage_bytes, sandbox, max_jobs}], packs: [{pack_id, name, amount, currency, credits, valid_days}], free: {credits, storage_bytes, sandbox, max_jobs}, rates}`.
  - It answers, so the pricing page needs no second request:
    - the plans on sale;
    - the packs on sale (`KANO_PAY_PACKS_JSON` joined to Pay's `packs`, § Top-up packs);
    - the Free plan as this deployment configures it;
    - the rates of `GET /api/billing` (§ Routes).
  - It is cached in memory for `KANO_PAY_CATALOG_TTL_SECONDS`, with `Cache-Control: public, max-age=<that>`. The cache holds Pay's side only: the plans and packs configured here, the Free plan and the rates are joined to it at every request. So a change on the console's Settings page is in the API's next answer, while a browser may show the page it already read for up to that `max-age` ([admin.md](./admin.md) § Settings).
  - With Pay unconfigured or unreachable it answers `available: false` with no plans and no packs, `free` and `rates` still, with `no-store` — never an error, and never a number the operator did not configure at Pay.
  - The public pricing page and the billing section both read it ([web.md](./web.md)).
- **Secrets:** `KANO_PAY_API_KEY` and `KANO_PAY_WEBHOOK_SECRET` live in `.env` only, are never logged, and their presence is the only thing the API ever says about them. No customer or payment payload is logged or stored beyond the fields above.

## Routes

| Route | Auth | Answer |
|---|---|---|
| `GET /api/billing` | session | the billing answer (below) |
| `GET /api/billing/catalog` | none | § Kano Pay |
| `POST /api/billing/checkout` | session + CSRF | `{url}` |
| `POST /api/billing/packs/checkout` | session + CSRF | `{url}` — a pack's checkout (§ Kano Pay, *Pack checkout*) |
| `POST /api/billing/portal` | session + CSRF | `{url}` |
| `POST /api/billing/redeem` | session + CSRF | `{code}` → `{kind: "credits", credits, expires_at}` or `{kind: "plan", plan_id, days, days_banked, period_end}` — a redeem code's grant (§ Redeem codes, § Refusals) |
| `POST /api/billing/pay-webhook` | `Kano-Pay-Signature` | `{}` |

### The billing answer

`GET /api/billing` answers `{plan: {id, name, credits, storage_bytes, sandbox, max_jobs}, subscription: {status, plan_id, period_start, period_end, cancel_at_period_end} | null, period: {start, end, granted, spent, remaining, source}, packs: {remaining, expires_at, items: [{id, pack_id, credits, spent, remaining, status, active, purchased_at, expires_at, source}]}, plan_grant: {plan_id, days_banked, period_start, period_end} | null, credits_available, rates: {parse_per_page, web_search_per_call, chat: {<model>: {input, cache_read, cache_write, output}}}, checkout_available, pack_checkout_available, pay_reachable}`.

- `rates.chat` is credits per 1K tokens for each model `MODEL_PRICES_JSON` prices, in its order — the chat models among them, whichever the live catalog serves (§ Models).
- `rates.web_search_per_call` is the credits one `web_search` call costs, `null` on a deployment that does not offer the tool ([chat.md](./chat.md) § Tools).
- `packs.remaining` is what the active packs have left together.
- `packs.expires_at` is the earliest expiry among them, null without one.
- `packs.items` is every pack the user holds or held — bought, redeemed or granted — newest first.
- Each of `packs.items` carries `source`: `pay`, `code`, or `grant` for an operator's grant (§ Operator grants).
- `credits_available` is the balance a charge is measured against (§ Top-up packs).
- `pack_checkout_available` is whether this user can buy a pack now: Pay reachable with its checkout open, a pack on sale, and the current period a paid plan's.
- `pay_reachable` is `false` when Pay could not be reached and `null` with Pay unconfigured; in both cases `checkout_available` is `false`.
- The iOS app's token gets the answer without `checkout_available`, `pack_checkout_available` and `pay_reachable` ([api.md](./api.md) § The app's bearer).
- `period.source` is `subscription`, `grant` or `free` (§ Periods).
- `plan_grant` is the bank and its open granted period, null for a user who never redeemed days and was never granted any (§ Redeem codes, § Operator grants).

### Credits in other answers

- `GET /api/me` carries the billing fields the shell needs, so it can show the balance, the agent panel can say a send would be refused, and a pack can be offered where one can be bought — without a second request:
  - `plan`: `free` or the plan id.
  - `credits_remaining`: `credits_available`, the period's and the packs' together.
  - `period_end`: when the period resets, for the composer's notice.
  - `chat_min_credits`: `CHAT_MIN_CREDITS`.
  - `pack_checkout_available`: here Pay configured, a pack in `KANO_PAY_PACKS_JSON` and a paid plan's period, without the catalog read `GET /api/billing` makes. A pack Pay has stopped selling is therefore found out by the dialog's own catalog read.
- `POST /api/library/documents` and `POST /v1/parse` answer 402 as § Refusals says.
- The job (`GET /v1/jobs/{id}`) and `chat_turns` payloads carry `credits`: the entry's amount once settled, `0` for a released reservation, `null` while a reservation is pending its settlement. So an API caller can see what a parse cost, and the thread what a turn did ([web.md](./web.md) § The agent panel).

## Web

The screens are specified in [web.md](./web.md) and the design in the project's design canvas; the contract they render is this doc's.

- **The Usage section** of the settings dialog. `?settings=billing` opens it too: Kano Pay's checkout and portal return there. It holds:
  - the plan, the period's credits and the workspace's storage as bars with the reset date;
  - the rates — **no rates table**: one line says what a parse and a turn cost and links to the public `/rates` page, which carries the tables ([web.md](./web.md) § Pages);
  - *Upgrade* (a checkout) or *Manage subscription* (Pay's portal, where the payment method, the invoices and cancelling live);
  - the sandbox the plan gives.
- **Credits appear in two more places:**
  - the 402 state of an upload or a send — a dialog naming the cost, the balance and the reset date, with the way to the pricing page;
  - under every answer in the thread (its credits).
- **A public `/pricing` page** reads the catalog: the plans on sale with Pay's prices, the pack on sale, the Free plan and the rates from the same answer. The sign-in page links to it.
- **The packs** (§ Top-up packs) have a group of their own in the Usage section on a paid plan, packs or none. It holds:
  - the balance the active packs hold;
  - a table of the newest packs — every pack in a dialog when there are more;
  - **Top up**, which opens a dialog presenting the pack on sale and from there Pay's checkout.
- **The pack on sale is offered** outside the Usage section too:
  - the 402 dialog's action and the composer's notice offer it to a reader who can buy one;
  - the pricing page presents it under the plans.
- **A redeem code** (§ Redeem codes) is typed in a small dialog opened from the plan group's foot, Free or paid, and from the credits dialog of a refused parse or send.
  - The packs' group — *Extra credits* — lists redeemed codes beside the bought packs, and an operator's granted credits beside both (§ Operator grants), each row saying which it is.
  - The packs' group shows for any reader holding one.
  - The plan group says under the plan which redeemed days run and which wait ([web.md](./web.md) § Pages).
- Copy goes through the i18n catalog as always; prices and credits come from the API, never from the page.

## Configuration

| Var | Meaning |
|---|---|
| `KANO_PROXY_API_KEY` | the operator's Kano Proxy key, presented on every upstream call. Empty = no upstream: parses and turns are refused with 503 |
| `PARSE_MODEL`, `CHECK_MODEL`, `PARSE_FALLBACK_MODEL` | the parse pipeline's models (`CHECK_MODEL` empty = the parse model; `PARSE_FALLBACK_MODEL` empty = no fallback) |
| `SUMMARY_MODEL` | the small model a title `/rename` asks for is written on ([chat.md](./chat.md) § Conversations, turns, events, *The summary model*); empty = the conversation's own model. `.env`'s alone, never overridden from the console |
| `MODEL_PRICES_JSON` | list prices, USD per 1M tokens, for every model above and every chat model, in the order the chat agent offers them (§ Models) |
| `CREDIT_USD` | what one credit is worth in list-price USD (0.002) |
| `PARSE_CREDITS_PER_PAGE` | credits per parsed page (1); from 0 to 2,147,483,647, or the API and the worker refuse to start — the ledger's credits are 32-bit integers |
| `CHAT_MIN_CREDITS` | the balance a chat send needs (1), the worker's idle compaction included; from 0 to 2,147,483,647 |
| `CHAT_IDLE_COMPACT_MIN_TOKENS`, `CHAT_IDLE_COMPACT_LEAD_SECONDS`, `CHAT_IDLE_COMPACT_SWEEP_SECONDS` | idle compaction ([chat.md](./chat.md) § Compaction): the context a conversation must have reached for the worker to compact it before its cache expires (100000), how long before the expiry it is enqueued (360), how often the worker looks (60) |
| `CHAT_AUTO_COMPACT_RATIO` | the share of a conversation's window at which a turn's end queues a compaction (0.9; above 0, at most 1) ([chat.md](./chat.md) § Compaction, *Compaction at the window*) |
| `CHAT_COMPACT_MAX_TOOL_CALLS` | the tool calls a compaction turn may make before it must answer (8) — enough to bring `memory.md` up to date, not enough to go on working |
| `CHAT_CONTEXT_WINDOW_TOKENS` | the context window the chat panel's ring measures a conversation against when `MODEL_PRICES_JSON` names no `context` for its model (200000) |
| `WEB_SEARCH_CREDITS` | credits per answered `web_search` call (3), on top of the turn's tokens (§ A chat turn) |
| `CHAT_WEB_ACCESS`, `BRAVE_SEARCH_API_KEY`, `OPENALEX_API_KEY` | whether the chat agent gets its web tools at all (true), and the keys `web_search` and `search_papers` run on — each tool absent while its key is empty ([chat.md](./chat.md) § Tools) |
| `WEB_SEARCH_MAX_PER_TURN`, `WEB_SEARCH_MAX_PER_DAY`, `PAPER_SEARCH_MAX_PER_TURN`, `PAPER_SEARCH_MAX_PER_DAY`, `READ_URL_MAX_PER_TURN`, `DOWNLOAD_MAX_PER_DAY` | the web tools' caps (10, 2000, 10, 1000, 30, 20): per turn, per UTC day for the whole deployment (the two searches — the operator's bill and OpenAlex budget), and per user per UTC day (downloads) |
| `READ_URL_MAX_BYTES`, `DOWNLOAD_MAX_BYTES`, `WEB_TOOL_TIMEOUT_SECONDS`, `DOWNLOAD_TIMEOUT_SECONDS` | how much of a page is read (5 MiB), the largest download (100 MB, under `FILE_MAX_BYTES` too), and how long a search or read (30) and a download (120) may take |
| `FREE_CREDITS_PER_PERIOD`, `FREE_STORAGE_BYTES`, `FREE_MAX_JOBS` | the Free plan (150, 512000000, 1); each at least 0, and `FREE_CREDITS_PER_PERIOD` at most 2,147,483,647, or the API and the worker refuse to start |
| `FREE_CHAT_MODELS`, `FREE_CONTEXT_TOKENS` | the chat models the Free plan runs, comma-separated, the first its default (empty = every offered, as on a paid plan), and its chat context cap in tokens (96000; 0 = none). `.env`'s alone. A name the chat agent does not offer is no error: Free runs the others (§ Plans, *Chat models*) |
| `KANO_PAY_URL`, `KANO_PAY_APP_ID`, `KANO_PAY_API_KEY`, `KANO_PAY_WEBHOOK_SECRET` | the Pay registration; all four set = Pay configured, otherwise every user is on Free and the billing section says checkout is not available |
| `KANO_PAY_PLANS_JSON` | `[{"planId": "pro", "credits": 5000, "storageBytes": 10000000000, "sandbox": true, "maxJobs": 3}]` — what a paid plan grants, its `credits` at most 2,147,483,647; the price is Pay's |
| `KANO_PAY_PACKS_JSON` | `[{"packId": "credits", "credits": 2000, "validDays": 365}]` — what a top-up pack grants and how long it is valid, Pro only. Its `credits` at most 2,147,483,647, its `validDays` at most 36,500 — a century, so an expiry it reaches stays a date. The price is Pay's (§ Top-up packs). Empty = no pack is sold |
| `BILLING_REFRESH_SECONDS` | how often `GET /api/billing` may reconcile with Pay per user (120) |
| `KANO_PAY_TIMEOUT_SECONDS`, `KANO_PAY_SIGNATURE_TOLERANCE_SECONDS`, `KANO_PAY_CATALOG_TTL_SECONDS`, `KANO_PAY_EVENT_MAX_BYTES` | each call to Pay (15), a notification's replay window (300), the catalog's cache and `max-age` (300), the most a notification may carry (65536) |
| `KANO_PAY_CHECKOUT_LIFETIME_SECONDS` | how long a checkout Pay opened can still be paid (86400, Pay's checkout session lifetime): an account with an uncompleted checkout that young is not deleted ([auth.md](./auth.md) § Deleting the account) |
| `GRANT_PERIOD_DAYS` | how many granted days one granted period runs, the unit a plan code's credits are reckoned in (30, § Periods *Granted days*) |
| `ADMIN_GRANT_VALID_DAYS`, `ADMIN_GRANT_MAX_CREDITS`, `ADMIN_GRANT_MAX_DAYS` | an operator grant's default validity (365 days) and the most one grant may give (1000000 credits, 3650 days) (§ Operator grants, [admin.md](./admin.md) § Configuration) |
| `REDEEM_CODE_PREFIX`, `REDEEM_CODE_CHARS` | how a redeem code is printed and read: the prefix before the groups (`EMA`) and the random characters after it (12). How many refused attempts a user may make before 429: `REDEEM_MAX_FAILURES` (10) inside `REDEEM_FAILURE_WINDOW_SECONDS` (3600) (§ Redeem codes) |
| `REDEEM_CODES_MAX_COUNT` | the most codes one create makes, in the console and with the CLI (1000; from 1 to 10,000) (§ Redeem codes) |

- `REDEEM_CODES_MAX_COUNT` stops at 10,000 because a batch's uniqueness check binds each code as one query parameter, which the PostgreSQL driver caps at 32,767, and the create's answer holds every code.
- `WORKSPACE_QUOTA_BYTES` and `MAX_JOBS_PER_USER` are the ceilings: a plan, Free included, configured past either refuses to start, so no plan promises what the deployment cannot carry.

**Twelve of these variables may be overridden in the database** from the operator console's Settings page, without a restart: `PARSE_MODEL`, `CHECK_MODEL`, `PARSE_FALLBACK_MODEL`, `MODEL_PRICES_JSON`, `CREDIT_USD`, `PARSE_CREDITS_PER_PAGE`, `CHAT_MIN_CREDITS`, `FREE_CREDITS_PER_PERIOD`, `FREE_STORAGE_BYTES`, `FREE_MAX_JOBS`, `KANO_PAY_PLANS_JSON` and `KANO_PAY_PACKS_JSON` ([admin.md](./admin.md) § Settings).

- A stored value means what it means here and passes the same checks, against the ceilings and every other setting of `.env`.
- A key without a stored row is `.env`'s.
- Every other row of this table, the ceilings and the secrets among them, is `.env`'s alone.

## Acceptance

Unit tests, stubbed HTTP, no Pay or model call ever ([testing.md](./testing.md)):

- Credit arithmetic:
  - a parse's credits from a pages spec;
  - a turn's from token counts and prices, rounded up once over the turn, floored at 1;
  - an unpriced model refused;
  - configuration validation (every offered model priced, plans well-formed, ceilings respected).
- Periods:
  - Free's month and a paid period from a subscription row and a clock;
  - a lapsed row falls back;
  - a plan change raises and never lowers `granted`.
- Web searches:
  - an answered search adds `WEB_SEARCH_CREDITS` to the turn's entry at once, settled through the period and the packs like tokens;
  - a search Brave failed adds nothing;
  - a search is refused once the balance is gone;
  - the per-turn and per-day caps refuse with an error result;
  - `rates.web_search_per_call` follows the configuration and is null without the key.
- The ledger:
  - two parses racing for the last credits — one reserves, one gets 402;
  - settlement idempotent (consume twice, release after consume);
  - a release restores the balance;
  - a chat overdraft ends the turn and is not carried over;
  - a call stopped mid-stream is charged for the input it reported and the output that streamed;
  - a retried parse reserves again, is refused 402 on a balance that cannot cover it, and is charged once, by the run that succeeds.
- The webhook:
  - a wrong or stale signature refused;
  - a duplicate event id answered 200 without a second write;
  - a stale `version` ignored;
  - an unknown plan grants Free;
  - the canonical fetch is what is written, not the body;
  - a subject with no account acknowledged with 200 and nothing written.
- Deleting the account:
  - refused 409 while a subscription renews, allowed once it is set to end with its period;
  - 503 with Pay unreachable and a subscription on record;
  - a purged parse: its entry kept with `job_id` NULL, the period's `spent` unchanged.
- Checkout:
  - the idempotency key stable across a retry;
  - a plan not on sale refused;
  - checkout closed refused.
- Packs:
  - a charge takes the period first and the packs by expiry, and is refused on the sum;
  - a release restores each share where it came from, and a retry takes again;
  - a turn's settlement spills from the period into the packs before the overdraft;
  - an expired or refunded pack counts nothing;
  - a pack checkout refused on Free (`plan_required`), for a pack not on sale, and with Pay's checkout closed, and its key stable across a retry;
  - `purchase.updated` written from the canonical purchases, not its body:
    - a pack created once with its configured credits and expiry;
    - a refund applied once and never backwards;
    - an unconfigured pack skipped;
    - a purchase the answer lacks left for Pay's retry;
  - the refresh recovering a missed purchase;
  - `GET /api/billing`, `/catalog` and `/api/me` showing the packs and the availability;
  - configuration validation of `KANO_PAY_PACKS_JSON`.
- Redeem codes:
  - a credits code becomes a pack with `source = code` that is spent after the period and never refunded;
  - a plan code on Free opens a granted period at once with the plan's entitlements and its pro-rated grant;
  - a plan code on a paid plan banks the days, which open after the subscription lapses;
  - a paid period starting inside a granted one cuts it and banks the whole days left;
  - a longer bank runs as consecutive periods;
  - every refusal (unknown, disabled, expired, exhausted, redeemed before, another plan) with its code, and the attempt cap;
  - the CLI creates, lists and disables codes and refuses a plan not configured;
  - `create_codes` refuses for the CLI and the console alike what it refuses ([admin.md](./admin.md) § Acceptance);
  - the Usage payloads show the source and the bank.
- Operator grants ([admin.md](./admin.md) § Acceptance):
  - a credit grant is a pack with `source = grant` spent after the period and with the other packs by expiry, made once for a repeated request id;
  - a day grant opens a granted period on Free and waits under a paid subscription, made once for a repeated request id;
  - another plan's days are refused;
  - redeeming a plan code follows the same rules through the shared function.
