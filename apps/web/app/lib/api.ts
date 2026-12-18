/**
 * The single typed client for the backend (docs/project-structure.md § Boundaries).
 *
 * Every URL is relative: production routes `/api/*` to FastAPI through Caddy,
 * development through the nitro dev proxy, so the session cookie is always same-origin.
 * Mutations carry `X-Requested-With` — the CSRF pairing the control plane enforces
 * (docs/api.md).
 */

import type { LibraryStep } from './steps'

// --- error envelope --------------------------------------------------------

export type ApiErrorType =
  | 'revision_conflict'
  | 'invalid_request'
  | 'nothing_to_rename'
  | 'nothing_to_compact'
  | 'context_full'
  | 'storage_full'
  | 'auth'
  | 'rate_limit'
  | 'insufficient_credits'
  | 'not_convertible'
  | 'checkout_unavailable'
  | 'portal_unavailable'
  | 'pay_unavailable'
  | 'plan_required'
  | 'subscription_active'
  | 'checkout_open'
  | 'code_invalid'
  | 'code_expired'
  | 'code_exhausted'
  | 'code_redeemed'
  | 'code_plan_conflict'
  // The operator console's own (docs/admin.md § Refusals): a missing permission, a session
  // past the console's window, and a rule of the console, which `details.reason` names.
  | 'permission_denied'
  | 'reauth_required'
  | 'admin_conflict'
  | 'upstream'
  | 'internal'

/** `status` is 0 when the request never reached the server (offline, DNS, aborted). */
export class ApiRequestError extends Error {
  readonly status: number
  readonly type: ApiErrorType
  /** The envelope's other fields — a 402's `need`, `remaining`, `period_end`, a console
   *  409's `reason` (and `impact`) (docs/api.md § Errors, docs/billing.md § Refusals,
   *  docs/admin.md § Answer shapes); empty when the envelope has none. */
  readonly details: Record<string, unknown>

  constructor(status: number, type: ApiErrorType, message: string, details: Record<string, unknown> = {}) {
    super(message)
    this.name = 'ApiRequestError'
    this.status = status
    this.type = type
    this.details = details
  }

  get isUnauthorized(): boolean {
    return this.status === 401
  }

  get isOffline(): boolean {
    return this.status === 0
  }
}

// --- response shapes (mirror apps/api/src/sightread/routes) -----------------

interface User {
  id: number
  email: string
  name: string | null
  /** Google avatar URL, refreshed on each sign-in; null for dev sign-in. */
  picture: string | null
}

/** The `chat` agent's reasoning effort — `output_config.effort` upstream (docs/chat.md). */
export type AgentEffort = 'low' | 'medium' | 'high' | 'xhigh' | 'max'

export const AGENT_EFFORTS: readonly AgentEffort[] = ['low', 'medium', 'high', 'xhigh', 'max']

/** The effort an agent runs at when the reader picked none (docs/agents.md § Per-agent settings). */
export const DEFAULT_EFFORT: AgentEffort = 'medium'

/** The registry's chat agent, the one the panel talks to (docs/agents.md). */
export const CHAT_AGENT = 'chat'

/** The registry's parse agent, which turns a file into a document (docs/agents.md). */
export const PARSE_AGENT = 'parse'

/** The registry's check agent, whose settings are the parse agent's Format check (docs/agents.md). */
export const CHECK_AGENT = 'check'

/** One agent's settings (docs/agents.md); every null is that field's default; `effort` is
 *  never null. */
export interface AgentSettings {
  /** The model the agent runs (docs/api.md § GET /api/agents): the deployment's for `parse`
   *  and `check` — a fact — and for `chat` the reader's pick among the offered models, or
   *  the first offered; null when the deployment names none. Only `chat` takes a write. */
  model: string | null
  /** The user's own template; null means the agent's `default_prompt` (docs/agents.md). */
  prompt: string | null
  /** Reasoning effort; meaningful for the `chat` and `check` agents; the server sends
   *  `medium` when unset. */
  effort: AgentEffort
  /** `chat` and `check` only: the reader's instructions, appended after the prompt; null for
   *  none (docs/chat.md § Instructions). */
  instructions: string | null
  /** `chat` only: language tags; null follows the reader's locale of each message. */
  answer_language: string | null
  translate_language: string | null
  /** `chat` only: the memory switches (docs/chat.md § Memory). */
  memory_auto: boolean
  memory_paused: boolean
  /** `chat` only: whether the worker compacts a long conversation before its prompt cache
   *  expires (docs/chat.md § Compaction, *Idle compaction*); on by default. */
  idle_compact: boolean
  /** `parse` only: the deployment's fallback model, a fact (null: none), and whether a
   *  blocked page goes there on its own (docs/parsing.md § Fallback model). */
  fallback_model: string | null
  auto_fallback: boolean
  /** `check` only: whether a Files upload is checked before it opens (docs/parsing.md
   *  § Format check). */
  auto_check: boolean
  /** `parse` only: whether an uploaded PDF or image is converted on arrival; off, it is
   *  kept as a file and converted from its menu (docs/workspace.md § Files). */
  auto_convert: boolean
}

/**
 * The coordinate convention the pipeline asks the saved model for — a fact about the model's
 * family, never a setting (docs/parsing.md § Coordinate conventions).
 */
interface BboxConvention {
  family: 'gemini' | 'claude' | 'gpt' | 'default'
  format: string
}

/** An entry of the code-defined agent registry, with the caller's settings for it. */
export interface AgentEntry {
  name: string
  input: string
  output: string
  /** What the prompt dialog opens on when the user saved no prompt of their own. */
  default_prompt: string
  /** The tokens the template substitutes — the prompt dialog's chips. */
  prompt_tokens: string[]
  /** The tools this deployment really gives the agent (empty for agents without any). */
  tools: string[]
  settings: AgentSettings
  bbox: BboxConvention
}

/** What a settings write answers: the row as stored, and the convention it now implies. */
export type SavedAgentSettings = AgentSettings & { bbox: BboxConvention }

/** One model an agent may run (docs/api.md § GET /api/agents/{agent}/models). */
export interface AgentModel {
  id: string
  name: string | null
  /** The chat agent's only: the effort levels the model takes; null or absent for every
   *  level (docs/billing.md § Models). */
  efforts?: AgentEffort[] | null
}

/** The level a turn on `model` asks for: the agent's `effort` when the model takes it, else
 *  the model's first (docs/billing.md § Models). */
export function effortFor(model: AgentModel | undefined, effort: AgentEffort): AgentEffort {
  const efforts = model?.efforts
  return !efforts || efforts.includes(effort) ? effort : (efforts[0] ?? effort)
}

/** The server's own limits, so the file picker, the prompt dialog and the composer enforce
 *  one set of numbers. */
export interface UploadLimits {
  upload_max_bytes: number
  /** The cap of a file kept as it is (docs/api.md § Limits). */
  file_max_bytes: number
  accepted_media_types: string[]
  /** What intake accepts by extension when the browser reports a generic media type. */
  accepted_extensions: string[]
  /** Which uploads are markdown, and their own cap: they are not parsed, they become
   *  `doc.md` (docs/workspace.md § Markdown documents). */
  markdown_media_types: string[]
  markdown_extensions: string[]
  markdown_max_bytes: number
  /** What an image inserted into a document may be (docs/web.md § Editing, *Images*). */
  image_media_types: string[]
  image_max_bytes: number
  /** The cap on an agent's prompt, a skill's body and a subagent's prompt. */
  prompt_max_chars: number
  /** The chat composer's attachments (docs/chat.md § What a user message carries). */
  attachment_max_bytes: number
  attachments_per_message: number
  attachment_extensions: string[]
  /** The chat agent's instructions and one memory (docs/chat.md § Instructions, § Memory). */
  instructions_max_chars: number
  memory_max_chars: number
  /** Whole sections one message may carry, the cap on one section's text and on the
   *  selection, and on a section's heading (docs/chat.md § What a user message carries). */
  sections_per_message: number
  selection_max_chars: number
  section_heading_max_chars: number
  /** A conversation's title, as a rename stores it (docs/chat.md § Conversations, turns,
   *  events). */
  conversation_title_max_chars: number
  /** How long before a conversation's cache expires the worker may compact it
   *  (docs/chat.md § Compaction, *Idle compaction*). */
  idle_compact_lead_seconds: number
  /** How many days the Trash keeps an item before the worker deletes it for good; 0 never
   *  does (docs/workspace.md § The Trash). */
  trash_retention_days: number
}

// --- memory (docs/chat.md § Memory) ----------------------------------------------------

export type MemoryKind = 'term' | 'preference' | 'about' | 'document'

export const MEMORY_KINDS: readonly MemoryKind[] = ['term', 'preference', 'about', 'document']

/** One of the reader's memories, as `GET /api/memories` lists it. */
export interface Memory {
  id: number
  kind: MemoryKind
  text: string
  /** The one document it applies to; null for every document. */
  document_id: number | null
  /** That document's name while it exists. */
  document_name: string | null
  /** Always loaded by a new conversation. */
  pinned: boolean
  /** The conversation that saved it, and its title, while it exists. */
  conversation_id: number | null
  conversation_title: string | null
  /** The `tool_use_id` of the call that saved it: what a thread's memory line finds it by. */
  source_ref: string | null
  created_at: string
  updated_at: string
}

/** A memory as the `memory` tool left it, carried by the `memory` event. */
export interface MemorySnapshot {
  id: number
  kind: MemoryKind
  text: string
  document_id: number | null
  pinned: boolean
}

export interface MemoryFields {
  kind: MemoryKind
  text: string
  document_id: number | null
  pinned: boolean
}

// --- what the chat agent receives (docs/api.md, GET /api/agents/chat/context) -------------

type AgentContextPartKind = 'prompt' | 'instructions' | 'catalogue' | 'agents_file' | 'memory_file' | 'memory'

export interface AgentContextPart {
  kind: AgentContextPartKind
  text: string
  /** Its length in characters (code points). */
  chars: number
  /** `prompt`: the reader's own prompt rather than the default. */
  own?: boolean
  /** `catalogue`: how many skills the agent may load on its own. */
  skills?: number
  /** `memory`: how many memories a new conversation would load, and whether memory is paused. */
  count?: number
  paused?: boolean
}

export interface AgentContext {
  /** The system blocks in the order a turn sends them; a block not sent is not listed. */
  parts: AgentContextPart[]
  /** The context block a message sent now would carry. */
  turn: { text: string; chars: number }
}

// --- skills and subagents (docs/chat.md § Skills, § Subagents) -----------------------

/** What a skill holds, apart from its name. */
export interface SkillFields {
  /** When to use it: what the model reads to decide. */
  description: string
  /** What its command takes, shown in the `/` menu. */
  argument_hint: string
  body: string
  /** The reader can run it as `/name`. */
  user_invocable: boolean
  /** The agent may load it on its own. */
  model_invocable: boolean
}

export interface Skill extends SkillFields {
  name: string
  /** Defined in code: editable and restorable, never deleted or renamed. */
  builtin: boolean
  /** A built-in carrying the reader's edit. */
  modified: boolean
  /** A built-in's shipped fields; null for a skill of the reader's own. */
  default: SkillFields | null
  /** It works on a document: a library conversation neither offers nor runs it
   *  (docs/chat.md § Skills). */
  document_only: boolean
}

/** The tools a subagent may hold: the editor answers `view` only to one that cannot change
 *  files, and `bash` needs `writes` (docs/chat.md § Subagents). */
export const SUBAGENT_TOOLS = ['view_page', 'view_figure', 'str_replace_based_edit_tool', 'bash'] as const
/** The tools that need `writes`. */
export const WRITING_TOOLS: readonly string[] = ['bash']

export interface SubagentFields {
  /** When to start it: what the agent reads. */
  description: string
  /** A model id of the chat agent's catalog; null runs it on the conversation's model. */
  model: string | null
  /** May change files: the editor writes, and `bash` may be among its tools. */
  writes: boolean
  tools: string[]
  prompt: string
}

export interface Subagent extends SubagentFields {
  name: string
  builtin: boolean
  modified: boolean
  default: SubagentFields | null
  /** It works on a document: a library conversation does not offer it. */
  document_only: boolean
}

// --- attachments (docs/chat.md § What a user message carries) -------------------------

/** One prepared upload waiting for its message. */
interface Attachment {
  id: string
  name: string
  /** An image goes to the model as an image; a PDF or a text file as its text. */
  kind: 'image' | 'text'
  media_type: string
  size_bytes: number
  chars: number | null
}

export interface MeResponse {
  user: User
  limits: UploadLimits
  /** `free`, or the paid plan's id, and the period's balance — the shell's figures, so
   *  it needs no second request (docs/billing.md § Routes). */
  plan: string
  credits_remaining: number
  /** The balance a chat send needs (`CHAT_MIN_CREDITS`). */
  chat_min_credits: number
  /** When the period resets, which the composer's notice says (docs/billing.md § Periods). */
  period_end: string
  /** Whether a top-up pack can be offered: Pay configured, a pack configured and a paid
   *  plan's period (docs/billing.md § Top-up packs); the catalog says whether one is on sale. */
  pack_checkout_available: boolean
  /** The parse agent's switch (docs/agents.md): whether a PDF or an image uploaded on Files
   *  is converted on arrival — which decides the cap the page applies to it (docs/web.md
   *  § Files). Off where it is unset. */
  auto_convert: boolean
  /** The view a converted PDF or image opens on the first time it is read (docs/web.md
   *  § Result viewer, *Original and Markdown*). */
  default_view: DocumentView
  /** Whether to offer the operator console: it is on and the account holds one of its
   *  permissions (docs/admin.md § Signing in). */
  console: boolean
}

// --- billing (docs/billing.md § Routes) --------------------------------------------

interface BillingPlan {
  id: string
  name: string
  credits: number
  storage_bytes: number
  sandbox: boolean
  max_jobs: number
}

interface BillingSubscription {
  status: string
  plan_id: string
  period_start: string
  period_end: string
  cancel_at_period_end: boolean
}

/** Credits per 1K tokens of one offered chat model. */
export interface ChatRate {
  input: number
  cache_read: number
  cache_write: number
  output: number
}

export interface BillingRates {
  parse_per_page: number
  /** Credits one `web_search` call by the agent costs; null where the deployment offers none. */
  web_search_per_call: number | null
  chat: Record<string, ChatRate>
}

/** One top-up pack the reader bought, a redeem code's credits, or an operator's grant
 *  (docs/billing.md § Top-up packs, § Redeem codes, § Operator grants): `remaining` is 0 and
 *  `active` false once it is refunded or expired. */
export interface BillingPack {
  id: string
  pack_id: string
  credits: number
  spent: number
  remaining: number
  status: 'paid' | 'refunded'
  active: boolean
  purchased_at: string
  expires_at: string
  /** Bought from Pay, granted by a redeem code, or granted by an operator in the console. */
  source: 'pay' | 'code' | 'grant'
}

export interface BillingPacks {
  /** What the active packs have left together. */
  remaining: number
  /** The earliest expiry among the active packs with credits left; null without one. */
  expires_at: string | null
  /** Every pack ever bought or redeemed, newest first. */
  items: BillingPack[]
}

/** What a period is (docs/billing.md § Periods): a Pay subscription's, redeemed days of a
 *  paid plan, or Free's month. */
export type PeriodSource = 'subscription' | 'grant' | 'free'

/** The bank of redeemed days and, while one runs, its open period (docs/billing.md
 *  § Periods, *Granted days*). */
interface BillingPlanGrant {
  plan_id: string
  days_banked: number
  period_start: string | null
  period_end: string | null
}

interface BillingResponse {
  plan: BillingPlan
  subscription: BillingSubscription | null
  period: {
    start: string
    end: string
    granted: number
    spent: number
    remaining: number
    source: PeriodSource
  }
  packs: BillingPacks
  /** Null for a reader who never redeemed days. */
  plan_grant: BillingPlanGrant | null
  /** The balance a charge is measured against: the period's, 0 when overdrawn, plus the
   *  active packs' (docs/billing.md § Top-up packs). */
  credits_available: number
  rates: BillingRates
  checkout_available: boolean
  /** Whether this reader can buy a pack now: Pay reachable with its checkout open, a pack on
   *  sale, and a paid plan's period. */
  pack_checkout_available: boolean
  pay_reachable: boolean | null
}

/** A plan on sale: Pay's price and this deployment's grants (docs/billing.md § Kano Pay). */
export interface CatalogPlan {
  plan_id: string
  name: string
  /** The amount in the currency's minor unit, as Pay gives it. */
  amount: string
  currency: string
  cycle: { interval: string; frequency: number }
  credits: number
  storage_bytes: number
  sandbox: boolean
  max_jobs: number
}

/** A top-up pack on sale: Pay's price and this deployment's credits and validity
 *  (docs/billing.md § Top-up packs). */
export interface CatalogPack {
  pack_id: string
  name: string
  /** The amount in the currency's minor unit, as Pay gives it. */
  amount: string
  currency: string
  credits: number
  valid_days: number
}

export interface CatalogResponse {
  available: boolean
  plans: CatalogPlan[]
  /** Empty when Pay is unconfigured or unreachable, or sells no pack configured here. */
  packs: CatalogPack[]
  free: { credits: number; storage_bytes: number; sandbox: boolean; max_jobs: number }
  rates: BillingRates
}

/** What the public policy pages print (docs/api.md, `GET /api/site`): the deployment's
 *  support address and operator name, each null when `.env` leaves it empty, and whether
 *  the sign-in page offers Apple. */
export interface SiteInfo {
  support_email: string | null
  operator_name: string | null
  apple_sign_in: boolean
}

/** What a 402 says (docs/billing.md § Refusals): the credits the action needs, the balance,
 *  and when the period resets. */
export interface CreditsRefusal {
  need: number
  remaining: number
  period_end: string
}

/** The refusal a failed request carries, or null for any other failure. */
export function creditsRefusalOf(error: unknown): CreditsRefusal | null {
  if (!(error instanceof ApiRequestError) || error.type !== 'insufficient_credits') {
    return null
  }
  const { need, remaining, period_end } = error.details
  if (typeof need !== 'number' || typeof remaining !== 'number' || typeof period_end !== 'string') {
    return null
  }
  return { need, remaining, period_end }
}

export interface ApiKeySummary {
  id: number
  name: string
  prefix: string
  created_at: string
  last_used_at: string | null
}

/** `key` is the plaintext, returned exactly once by `POST /api/keys` (docs/auth.md). */
export interface CreatedApiKey {
  id: number
  name: string
  prefix: string
  created_at: string
  key: string
}

// --- workspace: content, notes, revisions (docs/workspace.md) ------------------

/** The document's editable copy. `revision` is a content hash, not a commit id. */
interface DocumentContent {
  markdown: string
  revision: string
  notes: string
  notes_revision: string
}

// --- chat (docs/chat.md) -------------------------------------------------------

export interface Conversation {
  id: number
  title: string | null
  created_at: string
  updated_at: string
  /** The model its later turns run on; null until the first turn chose one (docs/chat.md
   *  § Conversations). */
  model: string | null
  /** What the panel's context ring reads (docs/chat.md § Compaction, *The cache clock and
   *  the context*): whether there is an answer to compact since the last summary, the tokens
   *  the last call replayed (null after a compaction, until the next call), the model's
   *  window, when the prompt cache expires (null when the last call wrote none) and what a
   *  cold re-read would cost. */
  compactable: boolean
  context_tokens: number | null
  context_window: number
  cache_warm_until: string | null
  recache_credits: number | null
}

/** What the thread knows of an attached file: its name, never its text or bytes. */
interface AttachmentMeta {
  name: string
  kind?: 'image' | 'text'
  chars?: number | null
}

/** One thing a subagent did, as its run's record keeps it (docs/chat.md § Subagents). */
type SubagentStep =
  /** `id` joins the step to its `edit` event; a record from before it lacks one. */
  | { type: 'tool'; id?: string; name: string; input: Record<string, unknown>; is_error: boolean }
  | { type: 'note'; text: string }

/** What a `subagent` call's result carries beside the report, for the thread to draw. */
export interface SubagentRecord {
  name: string
  model: string | null
  steps: SubagentStep[]
  tool_calls: number
  elapsed_ms: number
}

/** Anthropic-shaped content blocks, stored verbatim (docs/chat.md § History). */
export type ContentBlock =
  /**
   * `context` marks a text block the backend appended — the selected passage, the quoted
   * one, a command's skill, an attached file — not the reader's own words (docs/chat.md
   * § What a user message carries). A skill block is served without its body and an
   * attached file without its text, so `text` can be absent on them.
   */
  | {
      type: 'text'
      text: string
      context?: string
      /** The skill a `context: skill` block ran. */
      skill?: string
      /** The heading of a `context: section` block, served without the section's text. */
      section?: string
      /** The file a `context: attachment` block holds. */
      attachment?: AttachmentMeta
      /** The Files page a `context: library` block carried: the open folder and the selected
       *  items as Files paths, `''` the top (docs/chat.md § Library conversations). */
      library?: { folder: string; items: string[] }
    }
  | { type: 'thinking'; thinking: string }
  | { type: 'tool_use'; id: string; name: string; input: Record<string, unknown> }
  | {
      type: 'tool_result'
      tool_use_id: string
      content: string | ContentBlock[]
      is_error?: boolean
      /** A `subagent` call's record of what the subagent did. */
      subagent?: SubagentRecord
      /** A library tool's undo record of what it changed. */
      library?: LibraryStep
    }
  /**
   * An image: a page or figure a tool returned (kept, not drawn), or one the reader
   * attached (`attachment`), whose bytes the thread asks for by the block's index. A
   * message drawn before the record holds it carries its local preview as `preview`.
   */
  | { type: 'image'; source?: unknown; attachment?: AttachmentMeta; preview?: string }
  /** Any other block the API stores: kept, not drawn. */
  | { type: 'document'; source?: unknown }

export interface ChatMessage {
  id: number
  role: 'user' | 'assistant'
  content: ContentBlock[]
  /** The turn that stored it (a UUID); null only for rows older than the turn link. */
  turn_id: string | null
  created_at: string
}

type TurnStatus = 'queued' | 'running' | 'succeeded' | 'failed' | 'cancelled' | string

/** A user message's turn, or a compaction the reader asked for or the worker ran on its
 *  own (docs/chat.md § Compaction). */
export type TurnKind = 'message' | 'compact' | 'idle_compact' | string

export interface ChatTurn {
  id: string
  kind: TurnKind
  status: TurnStatus
  error: string | null
  /** What the turn cost, once settled; null while unsettled (docs/billing.md § Routes). */
  credits: number | null
  /** Null while the turn is unfinished, whatever its status: a cancel marks the status
   *  first and the writer winds down after (docs/chat.md § Conversations). */
  finished_at: string | null
  /** The turns that are versions of one message, this one among them, oldest first; null
   *  for a message with one version (docs/chat.md § History is append-only, *An edited
   *  message starts a version*). */
  versions: string[] | null
}

interface ConversationResponse {
  conversation: Conversation
  messages: ChatMessage[]
  turns: ChatTurn[]
}

/**
 * The `chat_events` stream, one row per SSE frame: `event` is the frame's event name, the
 * rest its JSON data (docs/chat.md § Conversations, turns, events).
 */
export type ChatEvent = ChatEventData & {
  /** The turn the frame belongs to: every frame carries it, so a turn that never
   *  started (its load failed) still owns its `turn_error`. */
  turn_id: string
}

/**
 * `parent` names the `subagent` call a subagent's own events belong to; the turn's own
 * events carry none (docs/chat.md § Conversations, turns, events).
 */
type ChatEventData =
  | {
      event: 'turn_start'
      /** The turn's kind (docs/chat.md § Compaction); absent on turns from before it. */
      kind?: TurnKind
      /** Whether the turn had the reader's instructions, and the memories it loaded
       *  (docs/chat.md § Memory). Absent on turns from before both existed. */
      instructions?: boolean
      memory_ids?: number[]
    }
  | { event: 'text_delta'; text: string }
  | { event: 'thinking'; text: string; parent?: string }
  | { event: 'tool_use'; id: string; name: string; input: Record<string, unknown>; parent?: string }
  | {
      event: 'tool_result'
      id: string
      name: string
      is_error: boolean
      output: string
      parent?: string
      /** On a `subagent` call's result: what the subagent did. */
      subagent?: SubagentRecord
      /** On a library tool's result that changed something: its undo record. */
      library?: LibraryStep
    }
  | {
      event: 'edit'
      /** The workspace path of the file the write changed; empty for a shell revision. */
      path: string
      commit: string
      diff: string
      tool_use_id: string
      parent?: string
    }
  | {
      event: 'memory'
      tool_use_id: string
      action: 'saved' | 'updated' | 'forgotten'
      /** The row as the call left it; as it was before a `forgotten`. */
      memory: MemorySnapshot
      /** The row before an `updated`, else null. */
      previous: MemorySnapshot | null
    }
  | { event: 'retry'; parent?: string }
  | { event: 'turn_done' }
  | { event: 'turn_error'; status: string; error: string }

export const CHAT_EVENT_NAMES: readonly ChatEvent['event'][] = [
  'turn_start',
  'text_delta',
  'thinking',
  'tool_use',
  'tool_result',
  'edit',
  'memory',
  'retry',
  'turn_done',
  'turn_error',
]

// --- sandbox (docs/sandbox.md) --------------------------------------------------

export type SandboxState = 'stopped' | 'running' | 'unavailable'

interface SandboxStatus {
  state: SandboxState
  /** Whether the plan gives the chat agent a sandbox at all; `state` says whether the
   *  deployment has one to give (docs/billing.md § Plans). */
  granted: boolean
  last_used_at: string | null
  /** `bytes` is what counts against `quota_bytes`: the files, the Trash and the history,
   *  each original once and never the service's copies (docs/workspace.md § Quota). */
  workspace: {
    bytes: number
    quota_bytes: number
    files_bytes: number
    trash_bytes: number
    history_bytes: number
  }
}

export type JobStatus = 'queued' | 'running' | 'succeeded' | 'failed'

interface ResultPage {
  page: number
  /** Absent on a partial result's pages — only the final outcome knows the dimensions. */
  width_pt?: number
  height_pt?: number
  method: 'vision' | null
  /** The model that wrote the page — the fallback's or a retry's when it was not the job's.
   *  Absent on results written before pages named it. */
  model?: string | null
  error: string | null
}

interface ResultFigure {
  id: string
  page: number
  bbox: [number, number, number, number]
  caption: string | null
  /** What the figure check made of the box (docs/api.md). Absent on results parsed before
   *  it (`pipeline_version` below 10). */
  check?: 'verified' | 'adjusted' | 'unverified'
}

interface ResultPageError {
  page: number
  reason: string
}

/** The result's `meta`, as far as the viewer reads it (docs/api.md). */
interface ResultMeta {
  model: string
  bbox_format: string
  /** The figure check's statuses, counted. Absent on results parsed before it. */
  figure_check?: { verified: number; adjusted: number; unverified: number }
  /** True on a running job's snapshot — never cache one (docs/api.md § Partial results). */
  partial?: boolean
  page_count?: number | null
  pages_done?: number
}

export interface JobResult {
  markdown: string
  pages: ResultPage[]
  figures: ResultFigure[]
  errors: ResultPageError[]
  meta: ResultMeta
}

/** A directory in the file library; `parent_id` null is the root (docs/web.md § Files). */
export interface LibraryFolder {
  id: number
  parent_id: number | null
  name: string
  created_at: string
}

/** The two views of a PDF or an image (docs/web.md § Result viewer, *Original and Markdown*). */
export type DocumentView = 'original' | 'markdown'

/**
 * One file: the entry, plus the live state of the parse behind it. The two travel together
 * so a row renders — name, status, progress — from a single `GET /api/library`. A markdown
 * document (`kind` `markdown`) has no parse: every parse field is null; nor has a file kept
 * as it is (`kind` `file`), which carries its `media_type` instead (docs/api.md).
 */
export interface LibraryDocument {
  id: number
  folder_id: number | null
  name: string
  job_id: string | null
  status: JobStatus | null
  kind: string
  model: string | null
  page_count: number | null
  pages_done: number | null
  /** The upload; null for a markdown document. */
  size_bytes: number | null
  /** A file kept as it is: its media type, as intake decided it (docs/workspace.md
   *  § Files); null for a document. */
  media_type: string | null
  /** What the document takes of the storage: its directory, its original and its images,
   *  never the service's copies (docs/workspace.md § Quota). Null where the library read did
   *  not measure it. */
  storage_bytes: number | null
  error: string | null
  created_at: string
  /** A failed parse's pages with no result — what a retry would send; null for any other
   *  (docs/api.md). */
  failed_pages: number | null
  /** A running parse past its last page, being checked before it opens (docs/parsing.md
   *  § Format check). */
  checking: boolean
  /** The re-convert queued, running or failed — null when there is none. */
  reconvert: DocumentReconvert | null
  /** The view the document was last read in (`PUT …/view`); null until it was switched
   *  once, when the reader's `default_view` decides (docs/web.md § Result viewer, *Original
   *  and Markdown*). */
  view: DocumentView | null
  /** A parsed document: whether its original is kept, for the Original view (`…/original`);
   *  null for a file or a markdown document. */
  original: boolean | null
}

/**
 * A document's re-convert: a new parse of its original, which the document takes once it
 * succeeds and until then only points at — the version it has opens as before (docs/jobs.md
 * § Re-converting a document). The same fields as the row's own parse.
 */
interface DocumentReconvert {
  status: JobStatus
  model: string | null
  page_count: number | null
  pages_done: number | null
  error: string | null
  failed_pages: number | null
  checking: boolean
}

/** One page of a parse's selection, as the retry dialog lists it (docs/api.md). */
export interface DocumentPage {
  page: number
  /** `pending`: never reached — still queued or running, or the job ended before it. */
  status: 'succeeded' | 'failed' | 'pending'
  /** Why it failed (docs/parsing.md § Vision-only conversion); null unless it did. */
  reason: string | null
  /** The model that wrote it, or failed it; null when it was never reached. */
  model: string | null
}

/** A folder in the Trash: trashed itself, never one inside a trashed folder (docs/api.md). */
export interface TrashedFolder extends LibraryFolder {
  trashed_at: string
  /** The folder names from the top level down to where Put Back returns it; `[]` is the top. */
  origin: string[]
  /** How many documents are inside it. */
  items: number
}

export interface TrashedDocument extends LibraryDocument {
  trashed_at: string
  origin: string[]
}

/** `folders` and `documents` are the live library; `trash` is what was moved to the Trash. */
interface LibraryResponse {
  folders: LibraryFolder[]
  documents: LibraryDocument[]
  trash: { folders: TrashedFolder[]; documents: TrashedDocument[] }
}

// --- transport -------------------------------------------------------------

const CSRF_HEADER = 'X-Requested-With'

function toApiError(status: number, statusText: string, payload: unknown): ApiRequestError {
  const envelope =
    payload && typeof payload === 'object' && 'error' in payload
      ? (payload as { error?: { type?: ApiErrorType; message?: string } & Record<string, unknown> }).error
      : undefined
  const { type, message, ...details } = envelope ?? {}
  return new ApiRequestError(
    status,
    type ?? 'internal',
    message ?? statusText ?? 'Request failed',
    envelope && typeof envelope === 'object' ? details : {},
  )
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const headers: Record<string, string> = {}
  if (method !== 'GET') {
    headers[CSRF_HEADER] = 'fetch'
  }
  // `FormData` sets its own `Content-Type` with the multipart boundary in it; naming the
  // type here would send a boundary-less header and the body would arrive unparseable.
  const multipart = body instanceof FormData
  if (body !== undefined && !multipart) {
    headers['Content-Type'] = 'application/json'
  }

  let response: Response
  try {
    response = await fetch(path, {
      method,
      headers,
      credentials: 'include',
      body: body === undefined ? undefined : multipart ? (body as FormData) : JSON.stringify(body),
    })
  } catch (cause) {
    throw new ApiRequestError(0, 'internal', cause instanceof Error ? cause.message : 'Network error')
  }

  const text = response.status === 204 ? '' : await response.text()
  let payload: unknown = null
  if (text) {
    try {
      payload = JSON.parse(text)
    } catch {
      // A non-JSON body means something in front of the API answered (proxy, error page).
      throw new ApiRequestError(response.status, 'internal', response.statusText || 'Invalid response')
    }
  }

  if (!response.ok) {
    throw toApiError(response.status, response.statusText, payload)
  }
  // 204 answers (logout, revoke, delete) carry nothing to hand back.
  return (text ? payload : undefined) as T
}

// --- control plane ---------------------------------------------------------

export function getMe(): Promise<MeResponse> {
  return request<MeResponse>('GET', '/api/me')
}

export function logout(): Promise<void> {
  return request<undefined>('POST', '/api/auth/logout')
}

/** The account and everything in it, at once; the answer clears the session cookie
 *  (docs/auth.md § Deleting the account). */
export function deleteAccount(): Promise<void> {
  return request<undefined>('DELETE', '/api/account')
}

/** Where *Sign in with Google* leads: the OIDC flow, which returns the visitor to
 *  `WEB_URL/<locale>` (docs/auth.md § 1). A navigation, never a `fetch`. */
export function loginUrl(locale: string): string {
  return `/api/auth/login?locale=${encodeURIComponent(locale)}`
}

/** Where *Continue with Apple* leads, as `loginUrl` does for Google (docs/auth.md § Sign in
 *  with Apple). */
export function appleLoginUrl(locale: string): string {
  return `/api/auth/apple/login?locale=${encodeURIComponent(locale)}`
}

export function devLogin(): Promise<{ user: { id: number; email: string } }> {
  return request('POST', '/api/auth/dev-login')
}

/**
 * Whether `POST /api/auth/dev-login` exists on this backend (local + AUTH_DEV_MODE only).
 *
 * The probe deliberately omits the `X-Requested-With` header: the route's CSRF guard then
 * rejects it with 403 before any session is created, so probing cannot sign anyone in.
 * Only a 404 — the route was never registered — hides the button.
 */
export async function isDevLoginAvailable(): Promise<boolean> {
  try {
    const response = await fetch('/api/auth/dev-login', { method: 'POST', credentials: 'include' })
    return response.status !== 404
  } catch {
    return false
  }
}

export function listKeys(): Promise<{ keys: ApiKeySummary[] }> {
  return request('GET', '/api/keys')
}

export function createKey(name: string): Promise<CreatedApiKey> {
  return request('POST', '/api/keys', { name })
}

export function revokeKey(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/keys/${id}`)
}

// --- agents (docs/agents.md) ---------------------------------------------------

export function listAgents(): Promise<{ agents: AgentEntry[] }> {
  return request('GET', '/api/agents')
}

/** Partial update: only the fields present change; `model` is the chat agent's alone. */
export function putAgentSettings(
  agent: string,
  settings: Partial<AgentSettings>,
): Promise<SavedAgentSettings> {
  return request('PUT', `/api/agents/${encodeURIComponent(agent)}/settings`, settings)
}

/** The models the agent may run — what a model picker lists — and for the chat agent the
 *  caller's default, which their plan decides (docs/billing.md § Models, § Plans). */
export function listAgentModels(agent: string): Promise<{ data: AgentModel[]; default?: string | null }> {
  return request('GET', `/api/agents/${encodeURIComponent(agent)}/models`)
}

/** What the chat agent receives, rendered by the runner's own code, for a message sent in
 *  `locale` with no document named. */
export function getAgentContext(locale: string): Promise<AgentContext> {
  return request('GET', `/api/agents/chat/context?${new URLSearchParams({ locale })}`)
}

// --- memory (docs/chat.md § Memory) ----------------------------------------------------

export function listMemories(): Promise<{ memories: Memory[] }> {
  return request('GET', '/api/memories')
}

/** Saves one again: how a thread's Undo puts back what the agent forgot, and Save again
 *  restores what Undo removed (with the call's `tool_use_id` as `source_ref`). */
export function createMemory(
  body: Pick<MemoryFields, 'kind' | 'text'> &
    Partial<Pick<MemoryFields, 'document_id' | 'pinned'>> & {
      conversation_id?: number | null
      source_ref?: string | null
    },
): Promise<Memory> {
  return request('POST', '/api/memories', body)
}

/** Writes the fields present; `document_id: null` widens it to every document. */
export function updateMemory(id: number, body: Partial<MemoryFields>): Promise<Memory> {
  return request('PUT', `/api/memories/${id}`, body)
}

export function deleteMemory(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/memories/${id}`)
}

/** Clear all memories; the switches stay as they are. */
export function clearMemories(): Promise<void> {
  return request<undefined>('DELETE', '/api/memories')
}

// --- skills and subagents (docs/chat.md § Skills, § Subagents) -----------------------

export function listSkills(): Promise<{ skills: Skill[] }> {
  return request('GET', '/api/skills')
}

/** One of the reader's own; a built-in's name is never free for it (409). */
export function createSkill(body: SkillFields & { name: string }): Promise<Skill> {
  return request('POST', '/api/skills', body)
}

/** Writes the fields present. On a built-in it stores the reader's edit — one equal to the
 *  default is removed instead; `name` renames one of the reader's own. */
export function updateSkill(name: string, body: Partial<SkillFields & { name: string }>): Promise<Skill> {
  return request('PUT', `/api/skills/${encodeURIComponent(name)}`, body)
}

/** Deletes one of the reader's own; on a built-in, removes the edit — restore default. */
export function deleteSkill(name: string): Promise<void> {
  return request<undefined>('DELETE', `/api/skills/${encodeURIComponent(name)}`)
}

export function listSubagents(): Promise<{ subagents: Subagent[] }> {
  return request('GET', '/api/subagents')
}

export function createSubagent(body: SubagentFields & { name: string }): Promise<Subagent> {
  return request('POST', '/api/subagents', body)
}

export function updateSubagent(
  name: string,
  body: Partial<SubagentFields & { name: string }>,
): Promise<Subagent> {
  return request('PUT', `/api/subagents/${encodeURIComponent(name)}`, body)
}

export function deleteSubagent(name: string): Promise<void> {
  return request<undefined>('DELETE', `/api/subagents/${encodeURIComponent(name)}`)
}

// --- billing (docs/billing.md § Routes) --------------------------------------------

export function getBilling(): Promise<BillingResponse> {
  return request('GET', '/api/billing')
}

/** Public: no session needed (docs/billing.md § Kano Pay). */
export function getBillingCatalog(): Promise<CatalogResponse> {
  return request('GET', '/api/billing/catalog')
}

export function getSite(): Promise<SiteInfo> {
  return request('GET', '/api/site')
}

/** Pay's checkout page for the plan — the browser goes there (docs/billing.md § Kano Pay). */
export function createCheckout(planId: string): Promise<{ url: string }> {
  return request('POST', '/api/billing/checkout', { plan_id: planId })
}

/** Pay's checkout page for a top-up pack — the browser goes there; 409 `plan_required` on
 *  Free (docs/billing.md § Top-up packs). */
export function createPackCheckout(packId: string): Promise<{ url: string }> {
  return request('POST', '/api/billing/packs/checkout', { pack_id: packId })
}

/** Pay's customer portal: payment method, invoices, cancelling. */
export function createPortal(): Promise<{ url: string }> {
  return request('POST', '/api/billing/portal', {})
}

/** What a redeem code granted (docs/billing.md § Redeem codes): credits as a pack, valid
 *  until `expires_at`; or days of a plan — `period_end` the open granted period's end, null
 *  while a paid subscription runs and the days wait in the bank (`days_banked`). */
export type RedeemResult =
  | { kind: 'credits'; credits: number; expires_at: string }
  | { kind: 'plan'; plan_id: string; days: number; days_banked: number; period_end: string | null }

/** Redeem a code as typed; the server drops case, spaces and hyphens. 404 `code_invalid`,
 *  409 `code_expired` / `code_exhausted` / `code_redeemed` / `code_plan_conflict`, 429
 *  `rate_limit` (docs/billing.md § Refusals). */
export function redeemCode(code: string): Promise<RedeemResult> {
  return request('POST', '/api/billing/redeem', { code })
}

// --- sandbox (docs/sandbox.md) --------------------------------------------------

export function getSandbox(): Promise<SandboxStatus> {
  return request('GET', '/api/sandbox')
}

/** Stops the VM; everything on disk stays. */
export function stopSandbox(): Promise<void> {
  return request<undefined>('POST', '/api/sandbox/stop')
}

/** Stops the VM and clears the package cache and shell state; documents are untouched. */
export function resetSandbox(): Promise<void> {
  return request<undefined>('POST', '/api/sandbox/reset')
}

// --- file library (docs/web.md § Files) ------------------------------------

export function getLibrary(): Promise<LibraryResponse> {
  return request('GET', '/api/library')
}

export function createFolder(body: {
  name: string
  parent_id: number | null
}): Promise<LibraryFolder> {
  return request('POST', '/api/library/folders', body)
}

/** Partial: rename, move, or both. A rename onto a taken name answers 409. */
export function updateFolder(
  id: number,
  body: Partial<{ name: string; parent_id: number | null }>,
): Promise<LibraryFolder> {
  return request('PUT', `/api/library/folders/${id}`, body)
}

/** Delete Immediately: a live folder or one in the Trash, for good, with what is inside it. */
export function deleteFolder(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/library/folders/${id}`)
}

/** Move to Trash, with everything inside it (docs/web.md § Files, *The Trash*). */
export function trashFolder(id: number): Promise<LibraryFolder> {
  return request('POST', `/api/library/folders/${id}/trash`)
}

/** Put Back: where it came from, or the nearest live folder above it; a taken name is suffixed. */
export function restoreFolder(id: number): Promise<LibraryFolder> {
  return request('POST', `/api/library/folders/${id}/restore`)
}

/** A copy of the folder and everything live under it, into `parentId` (null: the top level). */
export function copyFolder(id: number, parentId: number | null): Promise<LibraryFolder> {
  return request('POST', `/api/library/folders/${id}/copy`, { parent_id: parentId })
}

/**
 * The upload. The body is `FormData`, so `Content-Type` is left to the browser — it has to
 * carry the multipart boundary, and setting the header by hand drops it.
 *
 * Same origin, like every other call here: production routes `/api/*` to FastAPI at the
 * edge, so the bytes never enter the Nuxt server (docs/web.md § Rules).
 */
export function uploadDocument(file: File, folderId: number | null): Promise<LibraryDocument> {
  const body = new FormData()
  body.append('file', file)
  if (folderId !== null) {
    body.append('folder_id', String(folderId))
  }
  return request('POST', '/api/library/documents', body)
}

/** An image for a document's text, kept as the document's: the path its markdown line names
 *  (`figures/img-<hash>.png`). The line is the caller's to write (docs/api.md). */
export function uploadDocumentImage(documentId: number, file: File): Promise<{ path: string }> {
  const body = new FormData()
  body.append('document_id', String(documentId))
  body.append('file', file)
  return request('POST', '/api/library/images', body)
}

/** A new, empty markdown document; a taken name is suffixed (docs/web.md § Files). */
export function createDocument(body: { name: string; folder_id: number | null }): Promise<LibraryDocument> {
  return request('POST', '/api/library/documents/new', body)
}

export function updateDocument(
  id: number,
  body: Partial<{ name: string; folder_id: number | null }>,
): Promise<LibraryDocument> {
  return request('PUT', `/api/library/documents/${id}`, body)
}

/** Delete Immediately: a live file or one in the Trash, for good. Its parse is then kept as
 *  any parse no file names is (docs/jobs.md § Retention). */
export function deleteDocument(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/library/documents/${id}`)
}

export function trashDocument(id: number): Promise<LibraryDocument> {
  return request('POST', `/api/library/documents/${id}/trash`)
}

export function restoreDocument(id: number): Promise<LibraryDocument> {
  return request('POST', `/api/library/documents/${id}/restore`)
}

/** A copy with its own text, notes, original and images; the parse is shared, not repeated. */
export function copyDocument(id: number, folderId: number | null): Promise<LibraryDocument> {
  return request('POST', `/api/library/documents/${id}/copy`, { folder_id: folderId })
}

/** Empty Trash: every item in it, for good. */
export function emptyTrash(): Promise<void> {
  return request<undefined>('DELETE', '/api/library/trash')
}

export function getDocumentResult(id: number): Promise<JobResult> {
  return request('GET', `/api/library/documents/${id}/result`)
}

export function getDocumentPages(id: number): Promise<{ pages: DocumentPage[] }> {
  return request('GET', `/api/library/documents/${id}/pages`)
}

/** A failed parse back on the queue for the pages it is missing, on `model` — null runs
 *  them on the job's own while the deployment offers it, else on `PARSE_MODEL`
 *  (docs/jobs.md § Retrying failed pages). */
export function retryDocument(id: number, model: string | null): Promise<{ job_id: string; status: JobStatus }> {
  return request('POST', `/api/library/documents/${id}/retry`, { model })
}

/** A new parse of the document's original on `model` — null runs it on the parse agent's
 *  own. The document keeps its version until that parse succeeds (docs/jobs.md
 *  § Re-converting a document). */
export function reconvertDocument(id: number, model: string | null): Promise<{ job_id: string; status: JobStatus }> {
  return request('POST', `/api/library/documents/${id}/reconvert`, { model })
}

/** A failed re-convert let go: the document stops pointing at it, and the parse is kept as
 *  any parse no file names is (docs/jobs.md § Retention). */
export function dismissReconvert(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/library/documents/${id}/reconvert`)
}

/** A file kept as it is becomes a document: a parse of it on the parse agent's model, in
 *  its place and under its name (docs/jobs.md § Converting a file). `view` is the view the
 *  document opens on when the parse succeeds, remembered as if the reader had switched to
 *  it; null leaves the reader's default to decide. Answers the document as the library now
 *  lists it, queued. */
export function convertDocument(id: number, view: DocumentView | null): Promise<LibraryDocument> {
  return request('POST', `/api/library/documents/${id}/convert`, { view })
}

/** Where a file's bytes are read from — inline for what a browser shows safely, as a save
 *  with `download` (docs/api.md § `GET /api/library/documents/{id}/file`). */
export function documentFileUrl(id: number, download = false): string {
  return `/api/library/documents/${id}/file${download ? '?download=1' : ''}`
}

/** The head of a file as text, for its plain-text preview: a Range read of its first
 *  `bytes`, `partial` when the answer is a 206. An empty file has no first byte and answers
 *  416, which is its empty text (docs/media-viewer.md § Edge cases). Any other failed answer
 *  throws the API's error, as `request` does, so the pane words it and a 401 ends the session;
 *  a read that never got an answer throws as offline. */
export async function readDocumentFileHead(id: number, bytes: number): Promise<{ text: string; partial: boolean }> {
  let response: Response
  try {
    response = await fetch(documentFileUrl(id), {
      headers: { Range: `bytes=0-${bytes - 1}` },
      credentials: 'same-origin',
    })
  } catch (cause) {
    throw new ApiRequestError(0, 'internal', cause instanceof Error ? cause.message : 'Network error')
  }
  if (response.status === 416) {
    return { text: '', partial: false }
  }
  if (!response.ok) {
    const payload: unknown = await response.json().catch(() => null)
    throw toApiError(response.status, response.statusText, payload)
  }
  return { text: await response.text(), partial: response.status === 206 }
}

/** The status of a file's address, from a read of its first byte: why an `<img>`, a `<video>`
 *  or an `<audio>` failed, since none of them says (docs/media-viewer.md § The image view,
 *  *Failure*). A GET, as the file routes have no HEAD, and not `request`'s, so a 401 is the
 *  viewer's to hand to the session handling. A read that never got an answer rejects. */
export async function probeFileStatus(url: string, signal?: AbortSignal): Promise<number> {
  const response = await fetch(url, {
    headers: { Range: 'bytes=0-0' },
    credentials: 'same-origin',
    cache: 'no-store',
    signal,
  })
  void response.body?.cancel()
  return response.status
}

/** `length` bytes of a file from `start`, for the player's read of a video's track list
 *  (docs/media-viewer.md § The player, *A video with no picture*), and the file's whole length
 *  from `Content-Range`, null when the answer does not give it. Only a 206 is read: a 200 would
 *  be the whole file in memory. Any other answer throws. */
export async function readFileBytes(
  url: string,
  start: number,
  length: number,
  signal?: AbortSignal,
): Promise<{ bytes: Uint8Array; total: number | null }> {
  const response = await fetch(url, {
    headers: { Range: `bytes=${start}-${start + length - 1}` },
    credentials: 'same-origin',
    cache: 'no-store',
    signal,
  })
  if (response.status !== 206) {
    void response.body?.cancel()
    throw new Error(`HTTP ${response.status}`)
  }
  const bytes = new Uint8Array(await response.arrayBuffer()).subarray(0, length)
  const total = /\/(\d+)$/.exec(response.headers.get('Content-Range') ?? '')
  return { bytes, total: total ? Number(total[1]) : null }
}

/** Saves an address as a download, from a button: a link in a dialog would take its focus on
 *  open, and Enter there would start the download (docs/media-viewer.md § The shell). */
export function downloadFile(url: string): void {
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = ''
  anchor.click()
}

/** A document's text saved as a download: `.md` alone, or a `.zip` of it and the pictures
 *  it names, every link relative (docs/api.md § `GET /api/library/documents/{id}/export`). */
export function documentExportUrl(id: number): string {
  return `/api/library/documents/${id}/export`
}

/** A parsed document's original, inline, for the Original view — as a save with
 *  `download`, a failed parse's *Download original* (docs/api.md
 *  § `GET /api/library/documents/{id}/original`). */
export function documentOriginalUrl(id: number, download = false): string {
  return `/api/library/documents/${id}/original${download ? '?download=1' : ''}`
}

/** One page of a document's original as an image, for an `<img>` (docs/api.md
 *  § `GET /api/library/documents/{id}/pages/{page}/image`). */
export function documentPageImageUrl(id: number, page: number): string {
  return `/api/library/documents/${id}/pages/${page}/image`
}

/** The prefix of a parsed document's figure crops, `/{page}/{bbox}` under it (docs/api.md
 *  § `GET /api/library/documents/{id}/figures/{page}/{ymin},{xmin},{ymax},{xmax}`). */
export function documentFiguresBase(id: number): string {
  return `/api/library/documents/${id}/figures`
}

/** The prefix of a document's inserted images, `/{name}` under it (docs/api.md
 *  § `GET /api/library/documents/{id}/images/{name}`). */
export function documentImagesBase(id: number): string {
  return `/api/library/documents/${id}/images`
}

/** The view the reader switched a document to, remembered for its next opening
 *  (docs/api.md § `PUT /api/library/documents/{id}/view`). */
export function putDocumentView(id: number, view: DocumentView): Promise<void> {
  return request<undefined>('PUT', `/api/library/documents/${id}/view`, { view })
}

/** The reader's preferences (docs/api.md § `PUT /api/me/preferences`): the view a converted
 *  PDF or image opens on the first time. */
export function putPreferences(body: { default_view: DocumentView }): Promise<{ default_view: DocumentView }> {
  return request('PUT', '/api/me/preferences', body)
}

// --- workspace: content, notes, revisions (docs/web.md § Editing) -------------------

/** The editable copy, materialized on first read (docs/workspace.md). */
export function getDocumentContent(id: number): Promise<DocumentContent> {
  return request('GET', `/api/library/documents/${id}/content`)
}

/** A save carries the revision it was made from; a stale one answers 409. */
export function putDocumentContent(
  id: number,
  body: { markdown: string; base_revision: string },
): Promise<{ revision: string }> {
  return request('PUT', `/api/library/documents/${id}/content`, body)
}

export function putDocumentNotes(
  id: number,
  body: { text: string; base_revision: string },
): Promise<{ revision: string }> {
  return request('PUT', `/api/library/documents/${id}/notes`, body)
}

/** Writes the files as they were before `commit`, as a new revision — undo is itself a
 *  revision, nothing is rewritten (docs/workspace.md § Revisions). */
export function revertRevision(id: number, commit: string): Promise<{ revision: string; commit: string }> {
  return request('POST', `/api/library/documents/${id}/revisions/${encodeURIComponent(commit)}/revert`)
}

// --- chat (docs/chat.md) ----------------------------------------------------------

export function listConversations(documentId: number): Promise<{ conversations: Conversation[] }> {
  return request('GET', `/api/library/documents/${documentId}/conversations`)
}

export function createConversation(documentId: number): Promise<Conversation> {
  return request('POST', `/api/library/documents/${documentId}/conversations`, {})
}

/** The Files page's conversations, about the whole library (docs/chat.md § Library
 *  conversations): those holding a message, the one continued last first. */
export function listLibraryConversations(): Promise<{ conversations: Conversation[] }> {
  return request('GET', '/api/library/conversations')
}

export function createLibraryConversation(): Promise<Conversation> {
  return request('POST', '/api/library/conversations', {})
}

export function getConversation(id: number): Promise<ConversationResponse> {
  return request('GET', `/api/conversations/${id}`)
}

/** What one message carries besides its text (docs/chat.md § What a user message carries). */
interface MessageBody {
  /** The reader's words; a command's arguments when `command` is set. */
  text: string
  selection?: string
  /** Whole sections the reader added by heading; `text` null for one past the selection
   *  cap, which the agent then reads from the document. */
  sections?: { heading: string; text: string | null }[]
  /** The passage of an earlier answer the reader replies to. */
  quote?: string
  /** A skill run as `/name`. */
  command?: string
  /** Ids from `POST /api/attachments`. */
  attachments?: string[]
  /** A library conversation's only: the folder open on the Files page and the rows selected
   *  there (docs/chat.md § Library conversations). */
  library?: LibraryBody
  locale: string
}

/** What a library conversation's message carries from the Files page: the open folder (null
 *  the top) and the selected rows. */
export interface LibraryBody {
  folder_id: number | null
  items: LibraryBodyItem[]
}

/** A selected row: a folder, or a `documents` row — a document or a file. */
export interface LibraryBodyItem {
  kind: 'folder' | 'document'
  id: number
}

/** Stores the user message and queues a turn: 202 with the turn's id. 429 when too many
 *  turns are already running, 400 when the chat agent has no model, 409 for an attachment
 *  that is gone. */
export function sendMessage(id: number, body: MessageBody): Promise<{ turn_id: string; message_id: number }> {
  return request('POST', `/api/conversations/${id}/messages`, body)
}

/** Sends a stored user message again with new text — the arguments, for a command — as a
 *  version of its own: 202 with the new turn's and message's ids; 409 while a turn is
 *  unfinished or past the history cap, 400 for a message left empty or a command whose
 *  skill is gone, 404 for a row that is no message of the reader's (docs/api.md). */
export function editMessage(
  id: number,
  messageId: number,
  body: { text: string; locale: string },
): Promise<{ turn_id: string; message_id: number }> {
  return request('POST', `/api/conversations/${id}/messages/${messageId}/edit`, body)
}

/** The bytes of the image attached to a stored user message, by its block's index. */
export function attachmentUrl(conversationId: number, messageId: number, index: number): string {
  return `/api/conversations/${conversationId}/messages/${messageId}/attachments/${index}`
}

/** An upload in flight: its result, and a way to stop it. */
export interface AttachmentUpload {
  promise: Promise<Attachment>
  abort: () => void
}

/**
 * One attachment, uploaded on its own so the composer can draw its progress — which
 * `fetch` cannot report for a request body, so this is the one call made with
 * `XMLHttpRequest`. Same origin, the session cookie and the CSRF header like every other
 * mutation; the bytes never enter the Nuxt server (docs/web.md § Rules).
 */
export function uploadAttachment(
  file: File,
  onProgress?: (loaded: number, total: number) => void,
): AttachmentUpload {
  const xhr = new XMLHttpRequest()
  const promise = new Promise<Attachment>((resolve, reject) => {
    xhr.open('POST', '/api/attachments')
    xhr.withCredentials = true
    xhr.setRequestHeader(CSRF_HEADER, 'fetch')
    xhr.responseType = 'text'
    xhr.upload.onprogress = (event) => {
      if (event.lengthComputable) {
        onProgress?.(event.loaded, event.total)
      }
    }
    xhr.onload = () => {
      let payload: unknown
      try {
        payload = xhr.responseText ? JSON.parse(xhr.responseText) : null
      } catch {
        reject(new ApiRequestError(xhr.status, 'internal', xhr.statusText || 'Invalid response'))
        return
      }
      if (xhr.status >= 200 && xhr.status < 300) {
        resolve(payload as Attachment)
      } else {
        reject(toApiError(xhr.status, xhr.statusText, payload))
      }
    }
    xhr.onerror = () => reject(new ApiRequestError(0, 'internal', 'Network error'))
    xhr.onabort = () => reject(new ApiRequestError(0, 'internal', 'Aborted'))
    const body = new FormData()
    body.append('file', file)
    xhr.send(body)
  })
  return { promise, abort: () => xhr.abort() }
}

/** Drops an attachment not yet sent. */
export function deleteAttachment(id: string): Promise<void> {
  return request<undefined>('DELETE', `/api/attachments/${encodeURIComponent(id)}`)
}

/** The stream's URL — `EventSource` opens it, not `fetch` (docs/chat.md). */
export function conversationEventsUrl(id: number, after: number): string {
  return `/api/conversations/${id}/events?after=${after}`
}

export function cancelTurn(id: number): Promise<void> {
  return request<undefined>('POST', `/api/conversations/${id}/cancel`)
}

/** `/rename` with no name: the summary model writes the thread's title, in the reader's
 *  answer language or else `locale`, billed by its tokens — 400 `nothing_to_rename` before
 *  the first exchange, 402 under the minimum balance, 502 when the model answers no title.
 *  The thread keeps its place in the list (docs/chat.md § Conversations, turns, events). */
export function generateTitle(id: number, locale: string): Promise<Conversation> {
  return request('POST', `/api/conversations/${id}/title`, { locale })
}

/** A rename (the reader's title, which the answer carries as the server cleaned it; the
 *  thread keeps its place in the list), a move to another model for the conversation's later
 *  turns, a switch to another version of a message (`version`, a turn's id — the
 *  conversation then shows that branch), or any of them together: 400 for a model the chat
 *  agent does not offer or a version that is no message turn, 409 for a move or a switch
 *  while a turn of it is unfinished (docs/api.md, docs/chat.md § Conversations, turns,
 *  events). The answer is the conversation as the list gives it. */
export function updateConversation(
  id: number,
  body: { title?: string; model?: string; version?: string },
): Promise<Conversation> {
  return request('PUT', `/api/conversations/${id}`, body)
}

/** The chat agent's memory file as it is now, and how much of it a turn reads (docs/chat.md
 *  § Memory, *The memory file*). */
export function getMemoryFile(): Promise<{ text: string; max_chars: number }> {
  return request('GET', '/api/agents/chat/memory-file')
}

/** Saves the memory file as a revision of the reader's own: 400 past `max_chars`, 409 while
 *  a turn of the reader is unfinished. The answer is the text as stored. */
export function putMemoryFile(text: string): Promise<{ text: string }> {
  return request('PUT', '/api/agents/chat/memory-file', { text })
}

export function deleteConversation(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/conversations/${id}`)
}

// --- operator console (docs/admin.md § Routes) ---------------------------------------

/** A console list's GET: `page` first, then each filter that is set (not empty), in the order
 *  given. */
function listQuery<T>(
  path: string,
  { page, ...filters }: { page: number } & Record<string, string | number | undefined>,
): Promise<T> {
  const params = new URLSearchParams({ page: String(page) })
  for (const [key, value] of Object.entries(filters)) {
    if (value !== undefined && value !== '') {
      params.set(key, String(value))
    }
  }
  return request('GET', `${path}?${params}`)
}

/** Who did something, as the console names them: the account's id and name. */
export interface AdminPerson {
  id: number
  name: string | null
}

/** `GET /api/admin/me`: the caller's permissions, in `ALL_PERMISSIONS` order — every one for
 *  an owner, none for an account in no group — and whether the session is past the console's
 *  window of `reauth_hours` (`ADMIN_REAUTH_HOURS`). Never a 403. */
export interface AdminMe {
  user: { id: number }
  permissions: string[]
  reauth_required: boolean
  reauth_hours: number
}

/** One area of the permission matrix and its levels: `["read", "write"]`, or `["read"]`
 *  for `audit`, whose records are never changed. */
export interface AdminAreaLevels {
  key: string
  levels: string[]
}

export interface AdminGroup {
  id: number
  name: string
  builtin: boolean
  /** What the group gives: every permission for the built-in group, whatever it stores. */
  permissions: string[]
  member_count: number
  /** When it was created or its name or permissions last changed, and who did it — null for
   *  the built-in group, which no one edits, and once that account is deleted. */
  updated_at: string
  updated_by: AdminPerson | null
}

export interface AdminGroupsResponse {
  /** The built-in group first, then by name. */
  groups: AdminGroup[]
  /** Every permission there is, in order. */
  permissions: string[]
  /** The areas, in order, which the matrix is drawn from. */
  areas: AdminAreaLevels[]
}

export interface AdminMember {
  user_id: number
  email: string
  name: string | null
  added_at: string
  /** The member themselves for a sign-in's owner join; null once the account that added
   *  them is deleted. */
  added_by: AdminPerson | null
}

export interface AdminGroupDetail {
  group: AdminGroup
  /** In the order they joined. */
  members: AdminMember[]
}

/** One page of a console list: `page` counts from 1, `total` counts every row. */
interface AdminList<T> {
  items: T[]
  total: number
  page: number
  page_size: number
}

/** One record of the audit log. `before` and `after` are JSON as stored: ids, amounts,
 *  flags, permission strings, a group's name — never an address or a person's name. */
export interface AuditEntry {
  id: number
  created_at: string
  /** Null once that account is deleted. */
  actor: { id: number; email: string; name: string | null } | null
  /** Null for a sign-in's owner join, which no permission allowed. */
  permission: string | null
  action: string
  target_type: string
  target_id: string
  /** A user target's address or a group target's name, read now; null once it is gone. */
  target_label: string | null
  before: unknown
  after: unknown
  ip: string | null
}

/** One account in the console's list (docs/admin.md § Users and grants). */
export interface AdminUser {
  id: number
  email: string
  name: string | null
  /** `free` or a configured plan's id, and what pays for the current period. */
  plan: { id: string; source: PeriodSource }
  /** The period's and the active packs' together: what a charge is measured against. */
  credits_available: number
  /** Null when the workspace cannot be measured. */
  storage_bytes: number | null
  /** The jobs on record. */
  jobs: number
  created_at: string
}

/** What the grant dialog needs to know of the deployment: `credit_usd` the model cost one
 *  credit stands for, the default validity, and the caps. */
export interface AdminGrantFacts {
  credit_usd: number
  valid_days: number
  max_credits: number
  max_days: number
}

interface AdminUsersResponse extends AdminList<AdminUser> {
  /** `free` first, then the configured plans, each with how many accounts are on it now —
   *  whatever the search and the filter say. */
  plans: { id: string; accounts: number }[]
  grant: AdminGrantFacts
}

/** One account's page: what it has, never what it wrote. */
export interface AdminUserDetail {
  user: { id: number; email: string; name: string | null }
  plan: { id: string; source: PeriodSource; end: string }
  subscription: { status: string; cancel_at_period_end: boolean } | null
  /** `sources` always the four, by source — not the order a charge takes them, which is the
   *  period first, then every pack by expiry; `expires_at` null for one that holds nothing. */
  credits: {
    available: number
    sources: { source: 'period' | 'pay' | 'code' | 'grant'; remaining: number; expires_at: string | null }[]
  }
  day_bank: { plan_id: string; days_banked: number; period_start: string | null; period_end: string | null } | null
  storage: { bytes: number; quota_bytes: number } | null
  jobs: {
    total: number
    /** The five newest: the file's name, the pages and the status — no content. */
    recent: {
      id: string
      filename: string
      status: JobStatus
      page_count: number | null
      created_at: string
      finished_at: string | null
    }[]
  }
  /** Null without `groups.read`. */
  groups: { id: number; name: string; builtin: boolean }[] | null
}

/** A grant: credits as a pack, or days of a paid plan, each with the dialog's `request_id`. */
type AdminGrant =
  | { kind: 'credits'; credits: number; valid_days: number; request_id: string; reason?: string }
  | { kind: 'days'; plan: string; days: number; request_id: string; reason?: string }

export function getAdminMe(): Promise<AdminMe> {
  return request('GET', '/api/admin/me')
}

/** Newest sign-up first. `plan` keeps the accounts on one plan; `q` an address or a name. */
export function listAdminUsers(query: { page: number; plan?: string; q?: string }): Promise<AdminUsersResponse> {
  return listQuery('/api/admin/users', query)
}

export function getAdminUser(id: number): Promise<AdminUserDetail> {
  return request('GET', `/api/admin/users/${id}`)
}

/** 201 for the grant; 200, nothing added, for a `request_id` this account's grant already
 *  has; 409 `admin_conflict` (`plan_conflict`) for days of another plan than its bank holds. */
export function grantAdminUser(id: number, grant: AdminGrant): Promise<unknown> {
  return request('POST', `/api/admin/users/${id}/grants`, grant)
}

export function listAdminGroups(): Promise<AdminGroupsResponse> {
  return request('GET', '/api/admin/groups')
}

export function getAdminGroup(id: number): Promise<AdminGroupDetail> {
  return request('GET', `/api/admin/groups/${id}`)
}

/** 201 with the new group; 409 `admin_conflict` (`name_taken`) for a name in use. */
export function createAdminGroup(body: { name: string; permissions: string[] }): Promise<AdminGroup> {
  return request('POST', '/api/admin/groups', body)
}

/**
 * A new name, or a new permission list: `permissions` the whole new list, which the server
 * normalizes, and `based_on` the list it was edited from — the group's `permissions` as last
 * read — so a list changed meanwhile answers 409 `admin_conflict` (`stale`) instead of being
 * overwritten.
 */
export function updateAdminGroup(
  id: number,
  body: { name: string } | { permissions: string[]; based_on: string[] },
): Promise<AdminGroup> {
  return request('PATCH', `/api/admin/groups/${id}`, body)
}

export function deleteAdminGroup(id: number): Promise<void> {
  return request<undefined>('DELETE', `/api/admin/groups/${id}`)
}

/** By address — matched in any letter case — or by account id. 201 for a new member, 200 for
 *  one already in the group; 404 when no account has that address. */
export function addAdminGroupMember(id: number, who: { email: string } | { user_id: number }): Promise<AdminMember> {
  return request('POST', `/api/admin/groups/${id}/members`, who)
}

export function removeAdminGroupMember(id: number, userId: number): Promise<void> {
  return request<undefined>('DELETE', `/api/admin/groups/${id}/members/${userId}`)
}

/** Newest first. `area` keeps the actions of one area; `q` an actor's address or name, a
 *  user target's address, or a target id. */
export function listAdminAudit(query: { page: number; area?: string; q?: string }): Promise<AdminList<AuditEntry>> {
  return listQuery('/api/admin/audit', query)
}

// --- operator console: redeem codes (docs/admin.md § Redeem codes) -----------------------

/** What a code is now: disabled, else expired (past `redeem_by`), else used up, else plan
 *  missing (a plan code whose plan is no longer configured), else active. */
type AdminCodeStatus = 'active' | 'disabled' | 'expired' | 'used_up' | 'plan_missing'

/** One redeem code as the console lists it: masked — the prefix and the first group, or
 *  none of a short code — and never whole. The fields of the other kind are null. */
export interface AdminCode {
  id: number
  masked: string
  kind: 'credits' | 'plan'
  credits: number | null
  valid_days: number | null
  plan_id: string | null
  days: number | null
  uses: number
  max_uses: number
  /** The last second, UTC, it can be redeemed; null for no end. */
  redeem_by: string | null
  label: string
  status: AdminCodeStatus
  created_at: string
  disabled_at: string | null
  /** Who disabled it in the console; null for one disabled with the CLI, or once that
   *  account is deleted. */
  disabled_by: AdminPerson | null
}

/** `GET /api/admin/codes`: a page of codes, the title's figures, and what the create dialog
 *  is drawn from — the configured plans, `REDEEM_CODES_MAX_COUNT`, the most days a code
 *  gives, the CLI's default validity and `CREDIT_USD` as a decimal string. */
export interface AdminCodesList extends AdminList<AdminCode> {
  summary: { active: number; labels: number; redeemed_this_month: number }
  create: { plans: string[]; max_count: number; max_days: number; valid_days: number; credit_usd: string }
}

/** `python -m sightread.codes create`'s fields: `kind` for `--credits` or `--plan`,
 *  `max_uses` for `--uses`, `redeem_by` a date, `YYYY-MM-DD`. */
interface AdminCodesCreate {
  kind: 'credits' | 'plan'
  credits?: number
  valid_days?: number
  plan_id?: string
  days?: number
  count: number
  max_uses: number
  redeem_by?: string
  label: string
}

/** The one answer that holds the codes in plaintext, as printed; the batch's fields as
 *  stored. */
export interface AdminCodesCreated {
  codes: { id: number; code: string }[]
  kind: 'credits' | 'plan'
  credits: number | null
  valid_days: number | null
  plan_id: string | null
  days: number | null
  max_uses: number
  redeem_by: string | null
  label: string
}

/** Newest first. `status` `all` lists every code, else only those redeemable now; `q` a
 *  label containing it, in any letter case. */
export function listAdminCodes(query: { page: number; status?: 'all'; q?: string }): Promise<AdminCodesList> {
  return listQuery('/api/admin/codes', query)
}

/** 201 with the codes in plaintext; 422 for a batch outside the rules the CLI shares. */
export function createAdminCodes(body: AdminCodesCreate): Promise<AdminCodesCreated> {
  return request('POST', '/api/admin/codes', body)
}

/** The code, disabled; one already disabled as it is. */
export function disableAdminCode(id: number): Promise<AdminCode> {
  return request('POST', `/api/admin/codes/${id}/disable`)
}

// --- operator console: overview, jobs and usage (docs/admin.md § Overview, jobs and usage) ---

/** `usage_log` summed (docs/admin.md § Overview, jobs and usage): billed `cost`, `estimated_cost` and
 *  the calls nobody priced kept apart, never added together. */
interface AdminUsageFigures {
  calls: number
  prompt_tokens: number
  completion_tokens: number
  cost: number
  estimated_cost: number
  unpriced_calls: number
}

/** Whether a worker runs, as the worker lock says: `since` and `generation` only while
 *  `running` (`generation` null also before any worker took one). */
interface AdminWorker {
  state: 'running' | 'stopped'
  since: string | null
  generation: number | null
}

/** A job as the console shows it: never its file name, prompt or pages' text. */
export interface AdminJob {
  id: string
  created_at: string
  finished_at: string | null
  user_id: number
  /** The account's address, only for a caller who also holds `users.read`. */
  email: string | null
  status: JobStatus
  /** The pages it selected; null while the document's page count is unknown. */
  pages: number | null
  pages_done: number
  /** The retry's model when a retry named one, else the job's. */
  model: string
  /** A failed job's reason, in the runner's fixed phrases. */
  error: string | null
  worker_generation: number | null
  /** A running job no live worker drives: what a requeue takes. */
  stuck: boolean
}

interface AdminJobsResponse extends AdminList<AdminJob> {
  /** Every job on record by status, whatever the filter. */
  counts: Record<JobStatus, number>
  worker: AdminWorker
}

/** A connection the overview checked: `message` only when `failed`, the figures only when
 *  `ok`. */
interface AdminKanoProxyStatus {
  state: 'ok' | 'unconfigured' | 'failed'
  message: string | null
  models: number | null
  priced: number | null
  parse_model: string | null
}

interface AdminKanoPayStatus {
  state: 'ok' | 'unconfigured' | 'failed'
  message: string | null
  checkout_enabled: boolean | null
  plans: number | null
  packs: number | null
}

export interface AdminOverviewResponse {
  /** Today's UTC date, the day `usage` covers so far. */
  day: string
  accounts: number
  jobs: {
    queued: number
    running: number
    stuck: number
    /** The oldest queued job's `created_at`, which a retry or a requeue keeps. */
    oldest_queued_at: string | null
    /** Failed in the last `failed_hours`. */
    failed: number
    failed_hours: number
    last_failed_at: string | null
  }
  worker: AdminWorker
  usage: {
    models: (AdminUsageFigures & { model: string })[]
    totals: AdminUsageFigures
  }
  connections: { kano_proxy: AdminKanoProxyStatus; kano_pay: AdminKanoPayStatus }
  /** The ten newest audit records, only for a caller who also holds `audit.read`. */
  audit?: AuditEntry[]
}

export interface AdminUsageResponse {
  from: string
  to: string
  /** One per UTC day and model with a call, the newest day first, then by model. */
  rows: (AdminUsageFigures & { date: string; model: string })[]
  totals: AdminUsageFigures
}

export function getAdminOverview(): Promise<AdminOverviewResponse> {
  return request('GET', '/api/admin/overview')
}

/** Newest first; `status` keeps one status. */
export function listAdminJobs(query: { page: number; status?: JobStatus }): Promise<AdminJobsResponse> {
  return listQuery('/api/admin/jobs', query)
}

/** A stuck job back in the queue; 409 `admin_conflict` (`not_running`, `not_stuck`) for
 *  any other, 404 for one gone. */
export function requeueAdminJob(id: string): Promise<AdminJob> {
  return request('POST', `/api/admin/jobs/${encodeURIComponent(id)}/requeue`)
}

/** Per UTC day and model, `from` to `to` both included (`YYYY-MM-DD`). */
export function getAdminUsage(range: { from: string; to: string }): Promise<AdminUsageResponse> {
  const params = new URLSearchParams({ from: range.from, to: range.to })
  return request('GET', `/api/admin/usage?${params}`)
}

/** One setting the database may override (docs/admin.md § Routes, `<setting>`): its text in
 *  effect, where that comes from, `.env`'s text beside it, and who stored it when. */
export interface AdminSetting {
  key: string
  value: string
  source: 'database' | 'env'
  env_value: string
  updated_at: string | null
  updated_by: AdminPerson | null
}

/** `GET /api/admin/settings`: the thirteen, whether each secret is set — never its value —
 *  the checks' message while the stored values no longer fit `.env`, how long a change takes
 *  to reach the worker, `.env`'s ceilings, and whether the sandbox has a network for its
 *  list of sites to apply to. */
export interface AdminSettingsResponse {
  settings: AdminSetting[]
  secrets: { key: string; set: boolean }[]
  ignored: string | null
  cache_seconds: number
  ceilings: { WORKSPACE_QUOTA_BYTES: number; MAX_JOBS_PER_USER: number }
  sandbox_network: boolean
}

/** A 409 `impact`'s `impact`: what a change removes, and of what uses it, the counts above 0
 *  by kind. */
export interface AdminSettingImpact {
  removed: { models: string[]; plans: string[]; packs: string[] }
  counts: Partial<Record<string, number>>
}

export function getAdminSettings(): Promise<AdminSettingsResponse> {
  return request('GET', '/api/admin/settings')
}

/** Stores `value` over `.env`'s: 422 in the start checks' words, 409 `admin_conflict`
 *  (`impact`) until `confirm` when it takes away what accounts have. */
export function putAdminSetting(key: string, value: string, confirm = false): Promise<AdminSettingsResponse> {
  return request('PUT', `/api/admin/settings/${encodeURIComponent(key)}`, { value, confirm })
}

/** Restores the key to `.env`, checked and confirmed as a change is. */
export function resetAdminSetting(key: string, confirm = false): Promise<AdminSettingsResponse> {
  return request('DELETE', `/api/admin/settings/${encodeURIComponent(key)}`, { confirm })
}
