<script lang="ts">
// Both script blocks compile into one module, so the imports belong to the block that comes
// first — the whole component reads them, `<script setup>` included.
import type { ComponentPublicInstance } from 'vue'
import type { BlockHandleState } from '~/components/ViewerBlockHandle.vue'
import type { DocumentIndex } from '~/components/ChatPanel.vue'
import type { DragCardControls } from '~/components/DragCard.vue'
import type { ToolbarRect, ToolbarSkill } from '~/components/ViewerToolbar.vue'
import {
  ApiRequestError,
  documentExportUrl,
  downloadFile,
  getDocumentContent,
  listSkills,
  putDocumentContent,
  putDocumentNotes,
  uploadDocumentImage,
  type DocumentView,
  type JobResult,
  type Skill,
} from '~/lib/api'
import { Autosave, type SaveState } from '~/lib/autosave'
import {
  askKind,
  blockKey,
  blockName,
  blocksInRanges,
  changedBlocks,
  followBlocks,
  followFolds,
  foldsOf,
  foldsOver,
  moveTarget,
  outlinePlace,
  parseBlockKey,
  readFoldMemory,
  rememberFolds,
  rowsOf,
  translatable,
  UndoHistory,
  type FoldMemory,
  type UndoFile,
} from '~/lib/blocks'
import { COLUMN_WIDTHS, shownCards, viewerLayout, type Column, type ViewerLayout } from '~/lib/columns'
import { isImageFile, type AskRequest } from '~/lib/composer'
import { cellGroupsToMarkdown, nodesToMarkdown, selectionText, type OrphanListContext } from '~/lib/copy'
import {
  ANSWER_DRAG_TYPE,
  BLOCK_DRAG_TYPE,
  carries,
  carriesFiles,
  claimDrag,
  dragClaim,
  droppedFiles,
  setDropEffect,
} from '~/lib/dnd'
import {
  appendBlocks,
  appendExcerpt,
  droppedBlocksMarkdown,
  excerptMarkdown,
  excerptMarkers,
  excerptPassage,
  findPassage,
  insertNoteBlocks,
  linkResolves,
  locatePassage,
  matchExcerpts,
  passageText,
  rewriteBlockLinks,
  sectionOf,
  type ExcerptMatch,
} from '~/lib/excerpts'
import { formatBytes } from '~/lib/format'
import {
  appendBlockSource,
  blockAnchor,
  blockPlain,
  documentOutline,
  findHeading,
  findPlace,
  imageLine,
  insertBlocks,
  isHeading,
  moveBlocks,
  parseBlocks,
  parseResultMarkdown,
  passageKeys,
  placeNear,
  placedBlocks,
  readBlockAnchor,
  replaceBlockSources,
  resolveAnchor,
  sectionSource,
  serializeDocument,
  type BlockAt,
  type OutlineEntry,
  type PlaceNear,
  type PlacedBlock,
  type ResultBlock,
} from '~/lib/markdown'
import {
  isImageZoomChecked,
  type ImagePoint,
  type ImageReturn,
  type ImageViewerState,
  type ImageZoomTarget,
} from '~/lib/media/image-zoom'
import type { MenuFact, MenuItem, Point } from '~/lib/menu'
import type { PagePlace } from '~/lib/pdf/layout'
import {
  PHONE_MULTIPLES,
  ZOOM_PRESETS,
  isZoomChecked,
  percentOf,
  type PdfViewerState,
  type ZoomState,
  type ZoomTarget,
} from '~/lib/pdf/zoom'
import type { Caret, LeaveReason, RichOptions, SectionLinkState, SectionLinkTarget, TextPoint } from '~/lib/rich-extensions'
import { TURN_KINDS, blockIndexAt, blockKindName, captionLine, convertBlock, type BlockKindName } from '~/lib/richdoc'
import { ZOOM_SHORTCUTS } from '~/lib/shortcuts'
import { SLASH_CONVERSIONS, skillIcon, type SlashSkill } from '~/lib/slash'

/** The document pane never gets narrower than this to make room for a dragged column. */
const PANE_MIN_WIDTH = 360
/** A card's inset from the window's edge, and the gap its grip sits in: `--space-4`. */
const CARD_GAP = 16

/** The block kinds the rich editor opens in place; the rest have their own path. */
const RICH_KINDS = new Set<ResultBlock['kind']>(['p', 'h2', 'h3', 'list', 'table', 'math', 'code', 'quote'])
/** The kinds Backspace can join: text blocks, one into the one before. */
const JOINABLE = new Set<ResultBlock['kind']>(['p', 'h2', 'h3'])

/** How long after the last change a save is sent (docs/web.md § Editing). */
const SAVE_DEBOUNCE_MS = 1200

/** Where the collapsed headings are remembered in the browser, per document (docs/web.md
 *  § Result viewer, *Outline, collapse and the way back*). */
const FOLDS_KEY = 'sightread.viewer.folds'

/** How long a keyboard selection rests before the selection toolbar shows. */
const TOOLBAR_SETTLE_MS = 300

/** How near the pane's top or bottom a drag scrolls it, and how far each step goes. */
const AUTOSCROLL_EDGE_PX = 48
const AUTOSCROLL_STEP_PX = 16

/** How long after the last change to the notes or the document the excerpts are matched
 *  again — markers follow typing, a keystroke behind. */
const EXCERPTS_DEBOUNCE_MS = 300

/** The gutter the outline needs left of the column: its ticks and about 40px past a heading's
 *  own controls — the chevron and the handle once the copy is editable, the chevron alone
 *  while it loads. */
const OUTLINE_GUTTER_EDITABLE_PX = 128
const OUTLINE_GUTTER_READ_ONLY_PX = 100
/** The outline's room (`ViewerOutline`): its ticks run from this far under the pane's top
 *  down to this far above the pane's foot, or to 8px above the pieces at the foot wherever they
 *  stand (`footReach`) — and are centred in it. */
const OUTLINE_INSET_PX = 24

/** How far under the pane's top a located heading lands: the line above it shows. */
const LOCATE_MARGIN_PX = 48
/** How long a located heading or passage keeps its wash. */
const FLASH_MS = 700
/** How long the wash then takes to fade — `--duration-slow`, which the style fades it over. */
const FADE_MS = 240

/** A press on a handle that closed that handle's own menu: its click must not open it again. */
const REOPEN_GUARD_MS = 300

/** How many times a finger's first tap says a second one edits, counted in the browser
 *  (docs/web.md § Result viewer, *On a phone and a tablet*, *Two taps to edit*). */
const TAP_HINT_KEY = 'sightread.viewer.tapHints'
const TAP_HINTS = 3

/** A pane of the phone's reader. */
type Pane = 'document' | 'notes' | 'agent'

/** A run of visible rows, by index into the rows. */
type RowRange = { from: number; to: number }

/** What an open rich editor exposes to the viewer. */
interface EditorControls {
  focus: () => void
  wash: (first: number, count: number) => void
  focusBlock: (index: number) => void
  refreshLinks: () => void
  selectedMarkdown: () => { markdown: string; before: string } | null
}

/** A rendered block's text slots, in reading order: the textblocks the editor will hold, and a
 *  display formula or raw block as one slot of its own. `element` is null for a table cell a
 *  short row lacks, which the editor fills in. */
type Slot = { element: Element | null; atom: boolean }
</script>

<script setup lang="ts">
/**
 * A finished parse, as a document — and, once converted, the document's editable copy with its
 * notes and the agent's thread beside it, and the file it was made from as the *Original*
 * view.
 *
 * The dialog is what opening a document on Files opens: what a reader actually wants to
 * check is whether the markdown came back right, against the original where it matters. A
 * PDF or an image not yet converted opens here too, on its original alone, and is converted
 * when the reader asks for Markdown (docs/web.md § Result viewer, *Original and Markdown*);
 * so does a failed parse, with the failure said over its original and the retry there
 * (docs/web.md § Files, *A failed parse opens on its original*).
 *
 * It takes a title rather than the library's row, which is not this component's business —
 * it renders a result. Files also hands it the document's id, which is what turns the viewer
 * into an editor: the markdown tab then shows the workspace copy (`GET …/content`,
 * docs/web.md § Editing) rather than the parse result, every block opens as its source on a
 * click, saves are automatic, and the notes and agent columns become available. Until that
 * copy has loaded, or when it cannot be read, the viewer is read-only, with the reading aids
 * alone.
 *
 * The markdown tab is one continuous scroll, and **the document carries no page labels and
 * the viewer no page navigation**: what a reader checks is the transcription, and which page
 * a passage came from is the pipeline's fact rather than the page's content. The grouping is
 * real all the same — a figure's crop is addressed by the page it came from — but a reader
 * finds a passage with Find, the outline and the way back (docs/web.md § Result viewer).
 *
 * The header is the filename and its controls. What the parse was — model, pages, bbox
 * format — and the two views sit in the More menu: read once, not every time the document
 * is open.
 *
 * The find bar, the outline, the selection toolbar and the pieces at the pane's foot **float
 * over** the document: opening one leaves every line of text where it was. The notes and the
 * agent columns take their width from the document instead, so the column stays centered in
 * whatever room they leave.
 *
 * Every rule here that can be pure is in `app/lib` — the blocks' names, folds, rows, moves,
 * undo (`blocks.ts`), excerpts (`excerpts.ts`), conversions (`richdoc.ts`), the autosave
 * (`autosave.ts`) — and this component measures, draws and routes events (docs/web.md
 * § Result viewer).
 */
const props = defineProps<{
  /** The document's name — the dialog's heading and its accessible name. */
  title: string
  result: JobResult | null
  /** The result is still in flight, or failed — the body says so instead of the document. */
  pending: boolean
  /** Why fetching the result failed, from the client. */
  errorMessage: string | null
  /** Where the document's figure crops live (`…/figures`); null hides images entirely. */
  figureBase: string | null
  /** Where the document's inserted images live (`…/images`): what lets a picture be drawn
   *  and inserted (docs/web.md § Editing, *Images*). */
  imageBase: string
  /** The library document, null for a file not yet converted and a failed parse: what
   *  makes the viewer editable. */
  documentId: number | null
  /** A block link's anchor (`/files?document=…&block=…`): followed once the copy loads. */
  initialBlock: string | null
  /** A markdown document: no parse result to wait for, its copy is the document
   *  (docs/web.md § Result viewer). */
  markdownDocument: boolean
  /** Said under the header while the document is being re-converted: what happens to the
   *  version open now (docs/web.md § Files). */
  reconvertNote: string | null
  /** The view the viewer opens on (docs/web.md § Result viewer, *Original and Markdown*):
   *  what the row remembers, or the reader's default — Files decides (`initialView`). */
  initialView: DocumentView
  /** The original, for the Original view: where its bytes are read from, where it downloads
   *  from and how large it is (null when not known), what it is — a PDF drawn by the app's
   *  own viewer, an image in the image view — and whether More offers it in a new tab, which
   *  an SVG served as an attachment would only download (docs/media-viewer.md § The More
   *  menu). Null where none is kept: *Original* in the menu is then disabled, with the
   *  reason under it. */
  original: {
    url: string
    download: string
    downloadSize: string | null
    kind: 'pdf' | 'image'
    newTab: boolean
  } | null
  /** The row's facts for the More menu while the file is not converted: kind, size, date
   *  added, location. */
  facts: MenuFact[]
  /** Whether a file not yet converted can be — the parse agent accepts PDFs and JPEG, PNG,
   *  WebP and HEIC images (`accepted_media_types`); false leaves *Markdown* disabled with
   *  the reason under it. */
  convertible: boolean
  /** A failed parse (docs/web.md § Files, *A failed parse opens on its original*): how many
   *  pages a retry sends — 0 when none is missing, as after a failed format check — and
   *  where its original downloads from. The original shows alone, the failure is said over
   *  it with the retry, and *Markdown* is disabled with the reason under it. Null for
   *  anything else. */
  failure: { pages: number; download: string } | null
}>()

const emit = defineEmits<{
  close: []
  /** The reader switched a converted document's view: what it opens on next time. */
  view: [view: DocumentView]
  /** *Markdown* chosen on a file not yet converted: the conversion is asked for. */
  convert: []
  /** The agent kept a file in Files: the page behind the viewer reads its library again. */
  filed: []
  /** *Retry* on a failed parse: the retry dialog, over the viewer. */
  retry: []
  /** More's file operations on the open row, the Files page's own (docs/media-viewer.md
   *  § The More menu): emitted when chosen, with `ready`, true once what is open has been
   *  written back and saved, and false when a save failed, which stops the operation. */
  rename: [ready: Promise<boolean>]
  duplicate: [ready: Promise<boolean>]
  show: [ready: Promise<boolean>]
  trash: [ready: Promise<boolean>]
}>()

const { t, locale } = useI18n()
const { nameText, kindLabel } = useBlockNames()
const { resolve } = useApiError()
const localePath = useLocalePath()
const { apple, label: keyLabel, matches } = useShortcuts()
const auth = useAuth()
const { notesOpen, agentOpen, chosenWidth, chooseWidth, paperMargin } = useViewerLayout()

/** False for a PDF or an image not yet converted and for a failed parse — the rows Files
 *  hands no document id: the viewer has the original alone, the More menu holds `facts`
 *  instead of the parse's, and *Markdown* there asks for the conversion (`convert`) rather
 *  than switching. */
const converted = computed(() => props.documentId !== null)

/** The view: the document, or the original (docs/web.md § Result viewer, *Original and
 *  Markdown*) — the latter only where there is one to show. A file not converted has its
 *  original alone; a converted document opens on Markdown for a block link, which names a
 *  place in it. */
const tab = ref<DocumentView>(
  props.original && (!converted.value || (props.initialView === 'original' && !props.initialBlock))
    ? 'original'
    : 'markdown',
)

/** A running job's snapshot: pages keep arriving under this one (docs/api.md § Partial). */
const partial = computed(() => props.result?.meta.partial === true)

// --- the editable copy -------------------------------------------------------------

/** The working markdown — the workspace copy once it has loaded, edited in place. */
const markdown = ref('')
const revision = ref('')
const notes = ref('')
const notesRevision = ref('')
const contentLoaded = ref(false)
const contentPending = ref(false)
const contentError = ref<string | null>(null)
/** The one-line notice a 409 leaves: the document moved under the reader. */
const notice = ref<string | null>(null)

/** The viewer edits when it has a document and that document's copy has been read. */
const editable = computed(() => props.documentId !== null && contentLoaded.value)

/** The copy exists only once the parse is final: a running job has nothing to edit yet. A
 *  markdown document has no parse: its copy is all there is. */
const contentWanted = computed(
  () =>
    props.documentId !== null &&
    (props.markdownDocument || (props.result !== null && !partial.value)),
)

let contentSeq = 0

/** The block actions' own undo, over the document and the notes alike, gone when the viewer
 *  closes (docs/web.md § Editing, *Undo and the status note*). */
const undo = new UndoHistory()

/** Which unsaved work a reload may overwrite: nothing, one file, or both. */
type Replace = false | 'markdown' | 'notes' | true

/**
 * Reads the copy. A reload (a 409, an agent edit) replaces the working text wholesale —
 * what is on disk is the truth, and the reader is told. A load while an edit is still
 * unsaved keeps the edit: its save will 409 and that reload will take over.
 *
 * Text the reload brings is a change no block action made: every undo step on that file is
 * stale, and whatever was open over the blocks — the block menu, the toolbar, a drag — named
 * blocks that may have moved (docs/web.md § Editing).
 */
async function loadContent(replaceDirty: Replace = false) {
  const id = props.documentId
  if (id === null) {
    return
  }
  const seq = ++contentSeq
  contentPending.value = true
  contentError.value = null
  try {
    const content = await getDocumentContent(id)
    if (seq !== contentSeq) {
      return
    }
    // An open block editor whose text differs from its block is unsaved work too: it
    // keeps the revision it was opened against, so its save meets the 409 that reloads.
    const dirtyEditor = editing.value !== null && draft.value !== openBlockSource()
    const takeMarkdown = replaceDirty === true || replaceDirty === 'markdown'
    const takeNotes = replaceDirty === true || replaceDirty === 'notes'
    // `failed` is unsaved work too: the text is still the reader's and its next save
    // retries it, so only an explicit replacement may overwrite it.
    if (takeMarkdown || (saveState.value === 'saved' && !dirtyEditor)) {
      contentSaves.reloadAfterSave = false
      // A block editor open across a forced replacement is closed, its draft dropped:
      // the block it was editing may no longer sit at those indices, and a commit
      // against the fresh text would land on whatever does now.
      if (editing.value !== null) {
        editing.value = null
        span.value = 1
        joined.value = false
        draft.value = ''
      }
      if (content.markdown !== markdown.value) {
        undo.clear('document')
        closeOverBlocks()
      }
      markdown.value = content.markdown
      revision.value = content.revision
      saveState.value = 'saved'
    } else if (saveState.value === 'saving') {
      // The save in flight was made against an older revision than what was just read:
      // its answer settles the viewer on a revision the disk has moved past, and nothing
      // after it reloads. So this reload is repeated once the save has settled.
      contentSaves.reloadAfterSave = true
    }
    if (takeNotes || notesState.value === 'saved') {
      notesSaves.reloadAfterSave = false
      if (content.notes !== notes.value) {
        undo.clear('notes')
      }
      notes.value = content.notes
      notesRevision.value = content.notes_revision
      notesState.value = 'saved'
    } else if (notesState.value === 'saving') {
      notesSaves.reloadAfterSave = true
    }
    contentLoaded.value = true
  } catch (error) {
    if (seq === contentSeq) {
      contentError.value = await resolve(error)
    }
  } finally {
    if (seq === contentSeq) {
      contentPending.value = false
    }
  }
}

const pages = computed(() => {
  if (editable.value) {
    return parseResultMarkdown(markdown.value)
  }
  return props.result ? parseResultMarkdown(props.result.markdown) : []
})

const outline = computed(() => documentOutline(pages.value))

/** The document in reading order, page markers crossed, and where each block sits in it. */
const placed = computed(() => placedBlocks(pages.value))
const placedIndex = computed(() => new Map(placed.value.map((entry, index) => [blockKey(entry), index])))
/** The placed blocks' passage keys, read only when a block reference in the notes is drawn. */
const placedKeys = computed(() => passageKeys(placed.value))
/** Each heading's outline entry, by its block's key. */
const headingAt = computed(() => new Map(outline.value.map((entry) => [blockKey(entry), entry])))

/** The blocks of each page with their keys, as the template draws them. */
const pageBlocks = computed(() =>
  pages.value.map((page, pageIndex) => page.blocks.map((block, index) => ({ block, key: blockKey({ page: pageIndex, index }) }))),
)

// --- saving ------------------------------------------------------------------------

const saveState = ref<SaveState>('saved')
const saveError = ref<string | null>(null)
const notesState = ref<SaveState>('saved')
const notesError = ref<string | null>(null)

/** Only a `revision_conflict` 409 reloads: one for a workspace that is recovering, or a
 *  revision that could not be recorded, leaves the draft unsaved, the reader's to retry. */
function isRevisionConflict(error: unknown): boolean {
  return error instanceof ApiRequestError && error.type === 'revision_conflict'
}

/** The document's saves (`app/lib/autosave.ts`). */
const contentSaves = new Autosave({
  state: saveState,
  error: saveError,
  revision,
  documentId: () => props.documentId,
  // The open block's draft goes too: a reader can type in one block for minutes without
  // leaving it, and a reload in that time must not lose it.
  snapshot: documentWithDraft,
  put: (id, text, base) => putDocumentContent(id, { markdown: text, base_revision: base }),
  isConflict: isRevisionConflict,
  // Another tab, or the agent: what is on disk wins, and the reader is told — only the file
  // that conflicted reloads; an unsaved notes draft is still the reader's.
  onConflict: async () => {
    notice.value = t('viewer.changedUnderneath')
    await loadContent('markdown')
  },
  describe: resolve,
  onFailure: () => retryAfterClose('markdown', () => contentSaves.save()),
  reload: () => void loadContent(),
  delay: SAVE_DEBOUNCE_MS,
})

/** The notes' saves, the same machine over the other file. */
const notesSaves = new Autosave({
  state: notesState,
  error: notesError,
  revision: notesRevision,
  documentId: () => props.documentId,
  snapshot: () => notes.value,
  put: (id, text, base) => putDocumentNotes(id, { text, base_revision: base }),
  isConflict: isRevisionConflict,
  onConflict: async () => {
    notice.value = t('viewer.notesChanged')
    await loadContent('notes')
  },
  describe: resolve,
  onFailure: () => retryAfterClose('notes', () => notesSaves.save()),
  reload: () => void loadContent(),
  delay: SAVE_DEBOUNCE_MS,
})

let closed = false
const retriedAfterClose = { markdown: false, notes: false }

/** A save that fails once the viewer is gone has no reader to retry it: it gets one more
 *  try on its own, after the failed request has settled — one per file, so the document
 *  and the notes each get theirs. */
function retryAfterClose(file: 'markdown' | 'notes', save: () => Promise<void>) {
  if (!closed || retriedAfterClose[file]) {
    return
  }
  retriedAfterClose[file] = true
  setTimeout(() => void save(), 0)
}

/** A block action's document: recorded for the viewer's undo, then saved at once rather than
 *  after the typing debounce — one deliberate change, which the less it waits, the less room
 *  an agent writing meanwhile has to turn into a 409 (docs/web.md § Editing). */
function applyDocument(next: string) {
  // From the file as the action writes it: a copy spaced otherwise would make the first
  // step span the whole file, and its undo select every block (docs/web.md § Editing).
  // `pages` is that file parsed whenever a block action can run: the copy is editable.
  undo.record('document', serializeDocument(pages.value), next)
  markdown.value = next
  saveState.value = 'editing'
  void contentSaves.save()
}

/** What an ask that sends waits for: the open editor written back, and both files saved
 *  with no 409 meanwhile (docs/web.md § The agent panel, *An ask that sends waits for the
 *  save*). */
async function flushSaves(): Promise<boolean> {
  commitEdit()
  const [content, notesSaved] = await Promise.all([contentSaves.settle(), notesSaves.settle()])
  return content && notesSaved
}

// --- notes ---------------------------------------------------------------------------

/** The notes editor's change: the file's new markdown, saved on the debounce. Typing is not
 *  a block action, so every undo step on the notes is stale. */
function onNotesChange(markdown: string) {
  notes.value = markdown
  undo.clear('notes')
  notesSaves.schedule()
}

/** A block action's notes — an excerpt quoted — recorded for undo and saved at once. */
function applyNotes(next: string) {
  undo.record('notes', notes.value, next)
  notes.value = next
  notesState.value = 'editing'
  void notesSaves.save()
}

const notesEditor = ref<EditorControls | null>(null)

/** A click below the last line of the notes still means "write here" — a click inside the
 *  editor, its TeX field included, is the editor's own. */
function onNotesClick(event: MouseEvent) {
  if (!(event.target instanceof Element) || !event.target.closest('.rich')) {
    notesEditor.value?.focus()
  }
}

/** The header's one word over the two files' states. A failed save comes first: its text is
 *  unsaved work, and it is the one state drawn; then the busier of the rest, which are
 *  announced, not shown (docs/web.md § Editing). */
const statusWord = computed<SaveState>(() => {
  const states = [saveState.value, notesState.value]
  for (const state of ['failed', 'saving', 'editing'] as const) {
    if (states.includes(state)) {
      return state
    }
  }
  return 'saved'
})

/** Closing with an edit still in the debounce — or still in an open block — sends it now
 *  rather than losing it. */
onBeforeUnmount(() => {
  closed = true
  commitEdit()
  // Images already uploaded and waiting on that editor go in with it.
  landWaitingImages()
  contentSaves.flush()
  notesSaves.flush()
})

// --- block editing -------------------------------------------------------------------

/** The open block, by position; null while every block is rendered. */
const editing = ref<{ page: number; index: number } | null>(null)
/** The open block's markdown as it now stands — its `src` until the reader changes it. */
const draft = ref('')
/** What the open editor was loaded with, and where its caret goes. Set once per opening:
 *  the editor reads them on mount, and `editorKey` remounts it for the next block. */
const editorSource = ref('')
const editorCaret = ref<Caret | null>(null)
const editorKey = ref(0)
/** How many blocks the open editor holds, from the open one on: more than one after a
 *  selection across blocks or a Backspace join. They are written back together when it
 *  closes, and until then the document keeps them all, so a reload that drops the draft
 *  never drops a block that was saved. */
const span = ref(1)
/** The open editor's draft is already a change — Backspace joined two blocks. */
const joined = ref(false)
/** A contents page opens as its lines (docs/web.md § Editing): the textarea for that one
 *  kind. A plain variable set through a function ref — there is only ever one. */
let lineEditor: HTMLTextAreaElement | null = null
/** The open rich editor, whichever of the three it is: the selection toolbar reads its
 *  selection's markdown. */
let blockEditor: EditorControls | null = null

function setLineEditor(el: Element | ComponentPublicInstance | null) {
  lineEditor = el instanceof HTMLTextAreaElement ? el : null
}

function setBlockEditor(el: Element | ComponentPublicInstance | null) {
  if (el && 'selectedMarkdown' in el) {
    blockEditor = el as unknown as EditorControls
  } else if (!el && editing.value === null) {
    // Unmounted with no editor open. One replacing it mounts after this, and an editor
    // unmounting after its replacement mounted must not clear the new one.
    blockEditor = null
  }
}

function isEditing(pageIndex: number, blockIndex: number): boolean {
  return editing.value?.page === pageIndex && editing.value.index === blockIndex
}

/** A block after the open one that the open editor holds too: still in the document until
 *  the editor is written back, but drawn only once — in the editor. */
function isHeldByEditor(pageIndex: number, blockIndex: number): boolean {
  const open = editing.value
  return open?.page === pageIndex && blockIndex > open.index && blockIndex < open.index + span.value
}

/** The open block, or undefined for the editor past the last block of a page. */
const openBlock = computed(() => {
  const open = editing.value
  return open ? pages.value[open.page]?.blocks[open.index] : undefined
})

/** The first line of a figure or image block: its placeholder, which the caption editor keeps. */
function figurePlaceholder(block: ResultBlock): string {
  return block.src.split('\n')[0] ?? ''
}

/** Opens a block — or, for a selection across blocks, the run of `count` blocks from it. */
async function startEdit(pageIndex: number, blockIndex: number, caret: Caret = 'end', count = 1) {
  if (!editable.value || isEditing(pageIndex, blockIndex)) {
    return
  }
  // Leaving the open block re-parses the document, which can move the one asked for —
  // the caller passes indices that already account for that.
  commitEdit()
  const block = pages.value[pageIndex]?.blocks[blockIndex]
  if (!block || block.kind === 'comment') {
    return
  }
  blockSelection.value = null
  editing.value = { page: pageIndex, index: blockIndex }
  span.value = count
  joined.value = false
  draft.value = openBlockSource() ?? block.src
  editorSource.value = block.kind === 'fig' || block.kind === 'img' ? (block.caption ?? '') : draft.value
  editorCaret.value = caret
  editorKey.value += 1
  // The textarea — a contents page, a rule — is focused here, the caret at the end the
  // arrows came in from; the rich editors do both themselves as they mount.
  if (!RICH_KINDS.has(block.kind) && block.kind !== 'fig' && block.kind !== 'img') {
    await nextTick()
    const at = caret === 'start' ? 0 : draft.value.length
    lineEditor?.setSelectionRange(at, at)
    lineEditor?.focus()
  }
}

/** A document with no drawable block: text comes back through an editor opened past the
 *  last page's last block — index `blocks.length`, which no block holds. */
function startNewBlock() {
  if (!editable.value) {
    return
  }
  commitEdit()
  const pageIndex = Math.max(0, pages.value.length - 1)
  editing.value = { page: pageIndex, index: pages.value[pageIndex]?.blocks.length ?? 0 }
  span.value = 1
  joined.value = false
  draft.value = ''
  editorSource.value = ''
  editorCaret.value = 'end'
  editorKey.value += 1
}

/**
 * The block a press landed on, and where in it, read on mousedown — before the press blurs
 * the open editor. That blur writes the open block back, which can delete it or split it,
 * shifting every block after it on the page; by the click, the indices and the layout the
 * reader aimed at are gone. Every other block keeps its source, so the source finds it.
 */
let pressed: { page: number; index: number; src: string; dx: number; dy: number } | null = null

/** Every press starts clean; a press on a block then records itself. */
function forgetPress() {
  pressed = null
}

function onBlockPress(event: MouseEvent, pageIndex: number, blockIndex: number) {
  const block = pages.value[pageIndex]?.blocks[blockIndex]
  // The primary button only: a right-click is the browser's menu, a middle-click a scroll.
  if (event.button !== 0 || !block || !(event.currentTarget instanceof HTMLElement) || isEditing(pageIndex, blockIndex)) {
    pressed = null
    return
  }
  const rect = event.currentTarget.getBoundingClientRect()
  // Where the block will be once the open one is written back: a block after it on its
  // page moves by however many blocks the draft becomes.
  const open = editing.value
  const shift = open && open.page === pageIndex && blockIndex > open.index ? draftBlockCount() - span.value : 0
  pressed = { page: pageIndex, index: blockIndex + shift, src: block.src, dx: event.clientX - rect.left, dy: event.clientY - rect.top }
}

/**
 * A finger's press, read as it begins (`onWindowPointerDown`), before the press clears the block
 * selection: whether it is a finger's at all, the block a finger's earlier tap selected — a
 * second tap there opens it — and whether a native text selection stood, which the tap only
 * ends (docs/web.md § Result viewer, *On a phone and a tablet*, *Two taps to edit*).
 */
let pressTouch = false
let tapArmed: string | null = null
let tapEnds = false
/** The block a finger's tap selected, as against one a menu or the keyboard selected. */
let tapSelected: string | null = null

function notePress(event: PointerEvent) {
  pressTouch = event.pointerType === 'touch'
  const held = blockSelection.value
  tapArmed = pressTouch && held && !held.keyboard && held.anchor === held.head && held.anchor === tapSelected ? held.anchor : null
  const native = window.getSelection()
  // Only a selection the reader can see: one left behind in a hidden pane ends nothing.
  const anchor = native?.anchorNode
  const hidden = (anchor instanceof Element ? anchor : anchor?.parentElement)?.closest('[inert]')
  tapEnds = pressTouch && native !== null && !native.isCollapsed && !hidden
}

/** A finger's first tap: the block selected — its wash and its handle, no editor, no keyboard —
 *  and, the first few times, the note that a second tap edits. */
function selectByTap(key: string) {
  selectKeys([key], false)
  tapSelected = key
  scroller.value?.querySelector<HTMLElement>(`[data-block="${key}"]`)?.focus({ preventScroll: true })
  let shown = TAP_HINTS
  try {
    shown = Number(localStorage.getItem(TAP_HINT_KEY) ?? 0) || 0
    if (shown < TAP_HINTS) {
      localStorage.setItem(TAP_HINT_KEY, String(shown + 1))
    }
  } catch {
    // Storage blocked: the note is not shown rather than shown on every tap.
  }
  if (shown < TAP_HINTS) {
    showNote(t('viewer.note.tapAgain'), false)
  }
}

/** A click opens the pressed block with the caret where the press landed in it; a drag that
 *  selected text opens what it selected. Opened on the release, listened for on the whole
 *  pane: when the write-back re-renders the pressed block between press and release, the
 *  browser sends no click at all. A finger reads: its first tap selects the block, its second
 *  opens it, and a selection it made stays read-only. */
function onBlockClick() {
  const press = pressed
  pressed = null
  const selection = window.getSelection()
  if (pressTouch) {
    if (tapEnds || (selection && !selection.isCollapsed)) {
      return
    }
  } else if (selection && !selection.isCollapsed && selection.rangeCount > 0) {
    openSelection(selection)
    return
  }
  if (!press) {
    return
  }
  const blocks = pages.value[press.page]?.blocks ?? []
  let index = -1
  for (let at = 0; at < blocks.length; at += 1) {
    if (blocks[at]?.src === press.src && (index === -1 || Math.abs(at - press.index) < Math.abs(index - press.index))) {
      index = at
    }
  }
  if (index === -1) {
    return
  }
  const key = blockKey({ page: press.page, index })
  if (pressTouch && tapArmed !== key) {
    selectByTap(key)
    return
  }
  const element = scroller.value?.querySelector(`[data-block="${key}"]`)
  const rect = element?.getBoundingClientRect()
  void startEdit(press.page, index, rect ? { x: rect.left + press.dx, y: rect.top + press.dy } : 'end')
}

/**
 * A selection on the rendered blocks opens them as one editor with the same text selected,
 * so Delete, typing or Ctrl+B act on it (docs/web.md § Editing, *Selecting is editing*). Only
 * a run of rich-text blocks on one page that no fold hides: a page marker, a contents page and
 * a figure have no place inside one rich editor, and an editor would show and change text the
 * reader folded away, so a selection over any of them stays a selection.
 *
 * The selection is carried by text position — which slot of the run, how far into it — and
 * the editor resolves the same numbers in its own document, built from the same parse.
 */
function openSelection(selection: Selection) {
  const first = selection.getRangeAt(0)
  const last = selection.getRangeAt(selection.rangeCount - 1)
  const from = selectionEdge(first.startContainer, first.startOffset)
  const to = selectionEdge(last.endContainer, last.endOffset)
  if (!from || !to || from.page !== to.page || to.index < from.index) {
    return
  }
  const blocks = pages.value[from.page]?.blocks.slice(from.index, to.index + 1) ?? []
  const hidden = folds.value.hidden
  const opens = blocks.every((block, at) => RICH_KINDS.has(block.kind) && !hidden.has(blockKey({ page: from.page, index: from.index + at })))
  if (!blocks.length || !opens) {
    return
  }
  // The end's slot counts from the run's first block: the editor holds them all as one.
  let before = 0
  for (let index = from.index; index < to.index; index += 1) {
    const element = scroller.value?.querySelector(`[data-block="${blockKey({ page: from.page, index })}"]`)
    before += element ? blockSlots(element).length : 0
  }
  const end: TextPoint = { slot: to.point.slot + before, offset: to.point.offset }
  void startEdit(from.page, from.index, { from: from.point, to: end }, blocks.length)
}

/** The rendered block a selection boundary lies in, and the boundary as a text position in
 *  it. Null inside the open editor, whose selection is its own. */
function selectionEdge(node: Node, offset: number): { page: number; index: number; point: TextPoint } | null {
  const element = node instanceof Element ? node : node.parentElement
  const block = element?.closest<HTMLElement>('[data-block]')
  if (!block || !scroller.value?.contains(block) || block.classList.contains('open')) {
    return null
  }
  const at = parseBlockKey(block.dataset.block ?? '')
  return at ? { ...at, point: textPoint(blockSlots(block), node, offset) } : null
}

/** A block's slots: its rendering's, the viewer's controls among them passed over. */
function blockSlots(block: Element): Slot[] {
  return [...block.children].filter((child) => !child.matches('[data-chrome]')).flatMap(slotsOf)
}

/**
 * The textblocks an element draws, as the editor holds them: a list's items, a table's
 * cells row by row (each row as wide as the widest, as the editor makes them), a quote's
 * blocks, a code block's text. A typeset display formula, a formula KaTeX could not set, a
 * figure and a contents page are one slot each.
 */
function slotsOf(element: Element): Slot[] {
  if (element.matches('.md-table-wrap, table')) {
    const rows = [...element.querySelectorAll('tr')]
    const width = Math.max(1, ...rows.map((row) => row.cells.length))
    return rows.flatMap((row) => Array.from({ length: width }, (_, column) => ({ element: row.cells[column] ?? null, atom: false })))
  }
  if (element.matches('ul, ol')) {
    return [...element.children].filter((child) => child.tagName === 'LI').map((item) => ({ element: item, atom: false }))
  }
  if (element.matches('blockquote')) {
    const inner = [...element.children].flatMap(slotsOf)
    return inner.length ? inner : [{ element: null, atom: false }]
  }
  if (element.matches('pre')) {
    const code = element.querySelector(':scope > code')
    return [code ? { element: code, atom: false } : { element, atom: true }]
  }
  if (element.matches('.md-math-block, figure, .md-toc')) {
    return [{ element, atom: true }]
  }
  return [{ element, atom: false }]
}

/** A boundary as a text position among a block's slots: the slot it is in and how many
 *  characters precede it there — a boundary between slots is the start of the next one. */
function textPoint(slots: readonly Slot[], node: Node, offset: number): TextPoint {
  const boundary = document.createRange()
  boundary.setStart(node, offset)
  for (let slot = 0; slot < slots.length; slot += 1) {
    const element = slots[slot]!.element
    if (!element) {
      continue
    }
    if (element === node || element.contains(node)) {
      if (slots[slot]!.atom) {
        return { slot, offset: nearerEnd(element, node, offset) ? 1 : 0 }
      }
      return { slot, offset: unitsBefore(element, node, offset) }
    }
    if (boundary.comparePoint(element, 0) > 0) {
      return { slot, offset: 0 }
    }
  }
  // Past every slot: the end of the last one.
  for (let slot = slots.length - 1; slot >= 0; slot -= 1) {
    const { element, atom } = slots[slot]!
    if (element) {
      return { slot, offset: atom ? 1 : unitsBefore(element, element, element.childNodes.length) }
    }
  }
  return { slot: 0, offset: 0 }
}

/** Whether a boundary inside an element is nearer its end than its start. */
function nearerEnd(element: Element, node: Node, offset: number): boolean {
  const before = document.createRange()
  before.setStart(element, 0)
  before.setEnd(node, offset)
  return before.toString().length * 2 > (element.textContent ?? '').length
}

/** The characters before a boundary in a textblock, counted as the editor counts them: an
 *  inline formula and a line break one each, the viewer's controls none. A boundary inside a
 *  formula snaps to its nearer side. */
function unitsBefore(slot: Element, node: Node, offset: number): number {
  const range = document.createRange()
  range.setStart(slot, 0)
  const formula = (node instanceof Element ? node : node.parentElement)?.closest('.md-inline-math')
  if (formula && slot.contains(formula)) {
    if (nearerEnd(formula, node, offset)) {
      range.setEndAfter(formula)
    } else {
      range.setEndBefore(formula)
    }
  } else {
    range.setEnd(node, offset)
  }
  const count = (current: Node): number => {
    if (current.nodeType === Node.TEXT_NODE) {
      return current.textContent?.length ?? 0
    }
    if (current instanceof Element) {
      if (current.matches('[data-chrome]')) {
        return 0
      }
      if (current.matches('.md-inline-math, br')) {
        return 1
      }
    }
    let total = 0
    current.childNodes.forEach((child) => {
      total += count(child)
    })
    return total
  }
  return count(range.cloneContents())
}

/** The open editor's markdown, saved on the debounce while the block stays open. A caption
 *  is one line under the figure's or the image's placeholder. */
function onEditorChange(markdown: string) {
  const block = openBlock.value
  if (block?.kind === 'fig' || block?.kind === 'img') {
    const caption = captionLine(markdown)
    draft.value = caption ? `${figurePlaceholder(block)}\n${caption}` : figurePlaceholder(block)
  } else {
    draft.value = markdown
  }
  contentSaves.schedule()
}

/** The source of the blocks under the open editor, or null when none is open. Never the
 *  draft while two blocks are joined: that draft is always unsaved work. */
function openBlockSource(): string | null {
  const open = editing.value
  if (!open || joined.value) {
    return null
  }
  const blocks = pages.value[open.page]?.blocks.slice(open.index, open.index + span.value) ?? []
  return blocks.length ? blocks.map((block) => block.src).join('\n\n') : null
}

/** The document with the open editor's draft written in — what leaving the block would
 *  make it, and what a save sends while the block is still open. */
function documentWithDraft(): string {
  const open = editing.value
  if (!open) {
    return markdown.value
  }
  const block = pages.value[open.page]?.blocks[open.index]
  if (!block) {
    // The editor past the last block (`startNewBlock`): text typed there is a new block,
    // nothing typed is nothing.
    return draft.value.trim() !== '' ? appendBlockSource(markdown.value, draft.value) : markdown.value
  }
  if (draft.value === openBlockSource()) {
    return markdown.value
  }
  // The draft holds every block the editor spans: it replaces the first, the rest go.
  const edits = [{ page: open.page, index: open.index, src: draft.value }]
  for (let index = open.index + 1; index < open.index + span.value; index += 1) {
    edits.push({ page: open.page, index, src: '' })
  }
  return replaceBlockSources(markdown.value, edits)
}

/** Renders the block again, and if its source changed, writes it into the document. Typing
 *  is not a block action: every undo step on the document is stale once it lands. */
function commitEdit() {
  if (!editing.value) {
    return
  }
  const next = documentWithDraft()
  editing.value = null
  span.value = 1
  joined.value = false
  if (next !== markdown.value) {
    undo.clear('document')
    markdown.value = next
    contentSaves.schedule()
  }
}

/** The nearest block before or after one, across page markers, that a reader can open —
 *  a comment is drawn as nothing and a folded block not at all, and both are stepped over. */
function neighbour(pageIndex: number, blockIndex: number, step: -1 | 1): { page: number; index: number } | null {
  let page = pageIndex
  let index = blockIndex + step
  const hidden = folds.value.hidden
  while (page >= 0 && page < pages.value.length) {
    const blocks = pages.value[page]?.blocks ?? []
    if (index < 0) {
      page -= 1
      index = (pages.value[page]?.blocks.length ?? 0) - 1
    } else if (index >= blocks.length) {
      page += 1
      index = 0
    } else if (blocks[index]?.kind === 'comment' || hidden.has(blockKey({ page, index }))) {
      index += step
    } else {
      return { page, index }
    }
  }
  return null
}

/** How many blocks the open draft becomes once it is written back. */
function draftBlockCount(): number {
  if (draft.value === openBlockSource()) {
    return span.value
  }
  return parseBlocks(draft.value).length
}

/** Where a block will be once the open editor is written back: one after it on its page
 *  moves by however many blocks the draft becomes. */
function afterCommit(at: BlockAt): BlockAt {
  const open = editing.value
  if (open && open.page === at.page && at.index >= open.index + span.value) {
    return { page: at.page, index: at.index + draftBlockCount() - span.value }
  }
  return at
}

/** Set while the arrows move the editor to the next block, until the page has redrawn: a
 *  textarea taken down blurs as it goes, and that blur is the viewer moving on, not the
 *  reader leaving. */
let movingOn = false

/** ArrowUp on the first line or ArrowDown on the last: into the block beside it, caret
 *  and all (docs/web.md § Editing). */
function navigateFrom(direction: 'up' | 'down'): boolean {
  const open = editing.value
  if (!open || !openBlock.value) {
    return false
  }
  const target = neighbour(open.page, open.index + (direction === 'up' ? 0 : span.value - 1), direction === 'up' ? -1 : 1)
  if (!target) {
    return false
  }
  // Written back, the open block may have become more blocks or none: a target after it
  // on its page moves by the difference.
  if (direction === 'down' && target.page === open.page) {
    target.index += draftBlockCount() - span.value
  }
  movingOn = true
  commitEdit()
  void startEdit(target.page, target.index, direction === 'up' ? 'end' : 'start')
  void nextTick(() => (movingOn = false))
  return true
}

/** Backspace at the very start of a block: join it to the text block before it on the
 *  same page, or — emptied — remove it and continue at the end of the visible one before.
 *  A fold that hides the block before opens first, so the join happens in sight. */
function mergeBack(current: string): boolean {
  const open = editing.value
  const block = openBlock.value
  if (!open || !block || open.index === 0) {
    return false
  }
  const previous = pages.value[open.page]?.blocks[open.index - 1]
  const empty = current.trim() === ''
  // An editor holding several blocks joins nothing more; joining a third is a second
  // Backspace's job once this one is written back.
  if (span.value > 1 || !previous || (!empty && !(JOINABLE.has(block.kind) && JOINABLE.has(previous.kind)))) {
    return false
  }
  if (empty) {
    // An emptied block is deleted, as leaving it would; the caret goes to the visible
    // block before it, never into a fold. The deletion moves nothing before it.
    const target = neighbour(open.page, open.index, -1)
    draft.value = ''
    commitEdit()
    if (target) {
      void startEdit(target.page, target.index, 'end')
    }
    return true
  }
  const previousAt = placedIndex.value.get(blockKey({ page: open.page, index: open.index - 1 }))
  if (previousAt !== undefined) {
    openFoldsOver([previousAt])
  }
  // The open block's text travels into the one before: both stay in the document until
  // the joined editor is written back (`joined`).
  editing.value = { page: open.page, index: open.index - 1 }
  span.value = 2
  joined.value = true
  // Both blocks, so a reader who leaves at once still keeps every word; the editor joins
  // them at the seam as it opens.
  draft.value = `${previous.src}\n\n${current}`
  editorSource.value = draft.value
  editorCaret.value = 'join'
  editorKey.value += 1
  return true
}

/**
 * The reader left the open editor. A blur that follows a press on one of the viewer's own
 * controls among the blocks is not a leave: that control writes the editor back when it acts.
 * Escape closes the editor and selects the blocks its text became, so the keyboard keeps its
 * place in the document (docs/web.md § Editing, *Keyboard block selection*).
 */
function leaveEditor(reason: LeaveReason) {
  if (reason === 'blur' && chromePressed) {
    chromePressed = false
    return
  }
  if (reason === 'blur' && movingOn) {
    return
  }
  const open = editing.value
  if (reason !== 'escape' || !open) {
    commitEdit()
    return
  }
  const count = draftBlockCount()
  commitEdit()
  let keys = rowKeysIn(open.page, open.index, count)
  if (!keys.length) {
    // Emptied, the run is gone: the block now in its place, or the one before it.
    const near = rowIndexNear(open.page, open.index)
    keys = near === null ? [] : [rows.value[near]!.key]
  }
  if (keys.length) {
    selectKeys(keys, true)
    void nextTick(() => focusBlock(keys[0]!))
  } else {
    void nextTick(() => scroller.value?.querySelector<HTMLElement>('.block-add')?.focus())
  }
}

function onLineEditorKey(event: KeyboardEvent) {
  if (event.key === 'Escape' || (event.key === 'Enter' && (event.ctrlKey || event.metaKey))) {
    event.stopPropagation()
    event.preventDefault()
    leaveEditor(event.key === 'Escape' ? 'escape' : 'enter')
    return
  }
  // Arrowing past the first or last line moves to the next block, as in the rich editor.
  const box = event.target instanceof HTMLTextAreaElement ? event.target : null
  if (!box || box.selectionStart !== box.selectionEnd) {
    return
  }
  const firstLine = box.value.lastIndexOf('\n', box.selectionStart - 1) === -1
  const lastLine = box.value.indexOf('\n', box.selectionEnd) === -1
  if ((event.key === 'ArrowUp' && firstLine) || (event.key === 'ArrowDown' && lastLine)) {
    if (navigateFrom(event.key === 'ArrowUp' ? 'up' : 'down')) {
      event.preventDefault()
    }
  }
}

/** Enough rows for the lines plus one to type into — the textarea does not scroll. */
const lineEditorRows = computed(() => Math.max(2, draft.value.split('\n').length + 1))

// --- collapsed sections ------------------------------------------------------------------

/** Whose folds the browser remembers: the document's. */
const foldId = computed(() => (props.documentId !== null ? `doc:${props.documentId}` : null))

function readFolds(): FoldMemory {
  try {
    return readFoldMemory(localStorage.getItem(FOLDS_KEY))
  } catch {
    return {}
  }
}

/** The folds the reader set — the chevron, the fold note, the block menu — as remembered;
 *  what a find or a jump opens is the view's alone (docs/web.md § Result viewer, *What leads
 *  into a fold opens it*). */
let rememberedFolds = new Set<string>(foldId.value ? (readFolds()[foldId.value]?.slugs ?? []) : [])
/** The collapsed headings drawn now, by slug. */
const collapsed = ref(new Set(rememberedFolds))

/** The reader's folds, written to the browser when they changed. */
function keepFolds(slugs: ReadonlySet<string>) {
  const id = foldId.value
  const same = slugs.size === rememberedFolds.size && [...slugs].every((slug) => rememberedFolds.has(slug))
  if (!id || same) {
    return
  }
  rememberedFolds = new Set(slugs)
  try {
    localStorage.setItem(FOLDS_KEY, JSON.stringify(rememberFolds(readFolds(), id, slugs, Date.now())))
  } catch {
    // Storage full or blocked: the folds still hold for as long as the viewer is open.
  }
}

/** A fold the reader set or opened: the view and the memory both. */
function setFold(slug: string, fold: boolean) {
  const view = new Set(collapsed.value)
  const memory = new Set(rememberedFolds)
  for (const set of [view, memory]) {
    if (fold) {
      set.add(slug)
    } else {
      set.delete(slug)
    }
  }
  collapsed.value = view
  keepFolds(memory)
}

/** Opens every fold holding any of the blocks at `indices` of `placed` — the view only. */
function openFoldsOver(indices: readonly number[]) {
  const open = foldsOver(placed.value, outline.value, collapsed.value, indices)
  if (open.length) {
    collapsed.value = new Set([...collapsed.value].filter((slug) => !open.includes(slug)))
  }
}

const folds = computed(() => foldsOf(placed.value, outline.value, collapsed.value))

/** The visible items of the document: what the keyboard steps over and a move carries. */
const rows = computed(() => rowsOf(placed.value, folds.value))
const rowIndexOf = computed(() => new Map(rows.value.map((row, index) => [row.key, index])))

/** The rows covering the blocks at `start`–`end` of `placed`. */
function rowsCovering(start: number, end: number): string[] {
  return rows.value.filter((row) => row.last >= start && row.first <= end).map((row) => row.key)
}

/** The rows a run of `count` blocks from a position covers. */
function rowKeysIn(page: number, index: number, count: number): string[] {
  const start = placedIndex.value.get(blockKey({ page, index }))
  return start === undefined || count < 1 ? [] : rowsCovering(start, start + count - 1)
}

/** The row at a position once its blocks are gone: the one now standing there, else the one
 *  before it. */
function rowIndexNear(page: number, index: number): number | null {
  const at = placed.value.findIndex((entry) => entry.page > page || (entry.page === page && entry.index >= index))
  const start = at === -1 ? placed.value.length : at
  const after = rows.value.findIndex((row) => row.last >= start)
  if (after !== -1) {
    return after
  }
  return rows.value.length ? rows.value.length - 1 : null
}

function onFindExpand(key: string) {
  const index = placedIndex.value.get(key)
  if (index !== undefined) {
    openFoldsOver([index])
  }
}

/** The chevron: the heading's fold, set by the reader. */
function toggleFold(key: string) {
  const at = afterCommit(parseKey(key))
  commitEdit()
  const heading = headingAt.value.get(blockKey(at))
  if (heading) {
    setFold(heading.slug, !collapsed.value.has(heading.slug))
  }
}

/** The fold note expands what it names; focus goes to the heading — its block once the copy
 *  is editable, its chevron while it is read-only — since the note goes away as it expands. */
function expandFromNote(key: string) {
  const at = afterCommit(parseKey(key))
  commitEdit()
  const heading = headingAt.value.get(blockKey(at))
  if (!heading) {
    return
  }
  setFold(heading.slug, false)
  void nextTick(() => {
    const block = scroller.value?.querySelector<HTMLElement>(`[data-block="${blockKey(at)}"]`)
    const target = editable.value ? block : block?.querySelector<HTMLElement>(':scope > .block-chevron')
    target?.focus({ preventScroll: true })
  })
}

/** The place of a key the viewer made itself, which always names one. */
function parseKey(key: string): BlockAt {
  return parseBlockKey(key) ?? { page: 0, index: 0 }
}

// --- keyboard block selection ----------------------------------------------------------------

/** A run of whole blocks, by the keys of its two ends: `head` moves, `anchor` stays. Made by
 *  the keyboard — with the hint bar — or by a block menu, for as long as it is open. */
interface BlockSelection {
  anchor: string
  head: string
  keyboard: boolean
}

const blockSelection = ref<BlockSelection | null>(null)

const selectedRange = computed<RowRange | null>(() => {
  const selection = blockSelection.value
  const anchor = selection ? rowIndexOf.value.get(selection.anchor) : undefined
  const head = selection ? rowIndexOf.value.get(selection.head) : undefined
  return anchor === undefined || head === undefined ? null : { from: Math.min(anchor, head), to: Math.max(anchor, head) }
})

const selectedKeys = computed(() => {
  const range = selectedRange.value
  return new Set(range ? rows.value.slice(range.from, range.to + 1).map((row) => row.key) : [])
})

/** The legend shows while a selection the keyboard made exists. */
const showHint = computed(() => blockSelection.value?.keyboard === true && selectedRange.value !== null)

function selectKeys(keys: readonly string[], keyboard: boolean) {
  blockSelection.value = keys.length ? { anchor: keys[keys.length - 1]!, head: keys[0]!, keyboard } : null
}

/** The rows of a run of keys, in order. */
function rangeOf(keys: readonly string[]): RowRange | null {
  const indices = keys.map((key) => rowIndexOf.value.get(key)).filter((index): index is number => index !== undefined)
  return indices.length ? { from: Math.min(...indices), to: Math.max(...indices) } : null
}

/** A selection survives a change to the document only where every one of its blocks is found
 *  again by its source (`followBlocks`). */
function followSelection(before: readonly PlacedBlock[], after: readonly PlacedBlock[]) {
  const selection = blockSelection.value
  if (!selection) {
    return
  }
  const map = followBlocks(before, after)
  const beforeAt = new Map(before.map((entry, index) => [blockKey(entry), index]))
  const follow = (key: string): string | null => {
    const index = beforeAt.get(key)
    const moved = index === undefined ? null : (map[index] ?? null)
    return moved === null ? null : blockKey(after[moved]!)
  }
  const anchorAt = beforeAt.get(selection.anchor)
  const headAt = beforeAt.get(selection.head)
  if (anchorAt === undefined || headAt === undefined) {
    blockSelection.value = null
    return
  }
  for (let index = Math.min(anchorAt, headAt); index <= Math.max(anchorAt, headAt); index += 1) {
    if (before[index]!.block.kind !== 'comment' && (map[index] ?? null) === null) {
      blockSelection.value = null
      return
    }
  }
  const anchor = follow(selection.anchor)
  const head = follow(selection.head)
  // The block a finger selected stays the one a second tap opens, wherever an edit moved it.
  if (tapSelected !== null && tapSelected === selection.anchor) {
    tapSelected = anchor
  }
  blockSelection.value = anchor && head ? { ...selection, anchor, head } : null
}

/** Focus on a block, scrolled into view only as far as it must be. */
function focusBlock(key: string) {
  const element = scroller.value?.querySelector<HTMLElement>(`[data-block="${key}"]`)
  if (element) {
    element.focus({ preventScroll: true })
    element.scrollIntoView({ block: 'nearest' })
  }
}

/** The keys with focus on a block and no editor open (docs/web.md § Editing, *Keyboard block
 *  selection*). Each layer's Escape stops there: editor, selection, dialog. */
function onBlockKey(event: KeyboardEvent) {
  if (event.target !== event.currentTarget || !editable.value || editing.value) {
    return
  }
  const key = (event.currentTarget as HTMLElement).dataset.block ?? ''
  const row = rowIndexOf.value.get(key)
  if (row === undefined) {
    return
  }
  const selected = selectedKeys.value.has(key)
  // A block focused with Tab becomes a selection of one at its first key, which then acts.
  const ensure = () => {
    if (!selected) {
      selectKeys([key], true)
    } else if (blockSelection.value && !blockSelection.value.keyboard) {
      blockSelection.value = { ...blockSelection.value, keyboard: true }
    }
  }
  const arrow = event.key === 'ArrowUp' ? -1 : event.key === 'ArrowDown' ? 1 : 0
  if (arrow && matches(event, arrow < 0 ? 'mod+shift+up' : 'mod+shift+down')) {
    event.preventDefault()
    ensure()
    moveSelection(arrow < 0 ? 'up' : 'down')
  } else if (arrow && event.shiftKey && !event.metaKey && !event.ctrlKey && !event.altKey) {
    event.preventDefault()
    const selection = blockSelection.value
    if (!selected || !selection) {
      selectKeys([key], true)
      return
    }
    const next = rows.value[row + arrow]
    if (next) {
      blockSelection.value = { anchor: selection.anchor, head: next.key, keyboard: true }
      focusBlock(next.key)
    }
  } else if (arrow && !event.shiftKey && !event.metaKey && !event.ctrlKey && !event.altKey) {
    event.preventDefault()
    if (!selected) {
      selectKeys([key], true)
      return
    }
    const next = rows.value[row + arrow]
    if (next) {
      selectKeys([next.key], true)
      focusBlock(next.key)
    }
  } else if (matches(event, 'mod+/') || (event.key === 'F10' && event.shiftKey) || event.key === 'ContextMenu') {
    event.preventDefault()
    ensure()
    void openBlockMenu([...selectedKeys.value], key, true, true)
  } else if (event.key === 'Enter' && !event.shiftKey && !event.metaKey && !event.ctrlKey && !event.altKey) {
    event.preventDefault()
    const at = parseKey(key)
    void startEdit(at.page, at.index, 'end')
  } else if ((event.key === 'Delete' || event.key === 'Backspace') && !event.metaKey && !event.ctrlKey && !event.altKey) {
    event.preventDefault()
    ensure()
    const range = selectedRange.value
    if (!range) {
      return
    }
    const keys = deleteRows(range)
    selectKeys(keys, true)
    void nextTick(() => (keys.length ? focusBlock(keys[0]!) : scroller.value?.querySelector<HTMLElement>('.block-add')?.focus()))
  } else if (matches(event, 'mod+shift+c') || (matches(event, 'mod+c') && (window.getSelection()?.isCollapsed ?? true))) {
    // ⌘C too, for a browser that keeps ⌘⇧C for its developer tools — but only with no text
    // selected, which ⌘C copies as it always has.
    event.preventDefault()
    ensure()
    const range = selectedRange.value
    if (range) {
      void writeClipboard(rowsMarkdown(range), t('viewer.note.copied'))
    }
  } else if (event.key === 'Escape' && blockSelection.value) {
    event.preventDefault()
    event.stopPropagation()
    blockSelection.value = null
  }
}

/** ⌘⇧↑ / ⌘⇧↓: the selection moves one visible item, and stays selected and in view. */
function moveSelection(direction: 'up' | 'down') {
  const range = selectedRange.value
  if (!range) {
    return
  }
  const keys = moveRows(range, direction)
  if (keys.length) {
    selectKeys(keys, true)
    void nextTick(() => focusBlock(keys[0]!))
  }
}

// --- the handle, hover and focus --------------------------------------------------------------

/** The block under the pointer and the block holding focus: where a handle is drawn. */
const hoveredKey = ref<string | null>(null)
const focusedKey = ref<string | null>(null)
/** The handle whose menu is open: drawn pressed while it is. */
const menuHandleKey = ref<string | null>(null)

let hoverFrame = 0
let hoverAt: { x: number; y: number; target: EventTarget | null } | null = null

function onDocumentPointerMove(event: PointerEvent) {
  if (event.pointerType === 'touch' || !editable.value) {
    return
  }
  hoverAt = { x: event.clientX, y: event.clientY, target: event.target }
  if (!hoverFrame) {
    hoverFrame = requestAnimationFrame(readHover)
  }
}

/** The block the pointer is over — or level with, in the gutters, so the pointer on its way
 *  to a handle keeps it. In the gap between two blocks the last one stays. */
function readHover() {
  hoverFrame = 0
  const at = hoverAt
  const box = scroller.value
  if (!at || !box) {
    return
  }
  let block = at.target instanceof Element ? at.target.closest<HTMLElement>('[data-block]') : null
  if (!block) {
    const column = box.querySelector('.prose')?.getBoundingClientRect()
    if (column && (at.x < column.left || at.x > column.right)) {
      block = document.elementFromPoint(column.left + 1, at.y)?.closest<HTMLElement>('[data-block]') ?? null
    }
  }
  if (block && box.contains(block)) {
    hoveredKey.value = block.dataset.block ?? null
  }
}

function onDocumentPointerLeave() {
  hoveredKey.value = null
}

function onDocumentFocusIn(event: FocusEvent) {
  const block = event.target instanceof Element ? event.target.closest<HTMLElement>('[data-block]') : null
  focusedKey.value = block?.dataset.block ?? null
}

function onDocumentFocusOut(event: FocusEvent) {
  if (!(event.relatedTarget instanceof Node) || !scroller.value?.contains(event.relatedTarget)) {
    focusedKey.value = null
  }
}

/**
 * A press on one of the viewer's controls among the blocks (`data-chrome`), noted on
 * `pointerdown` — before the blur it causes, since Safari focuses no button on a click and
 * the blur's `relatedTarget` cannot be trusted. The open editor's blur that follows it is not
 * a leave.
 */
let chromePressed = false

function onDocumentPointerDown(event: PointerEvent) {
  chromePressed = event.target instanceof Element && event.target.closest('[data-chrome]') !== null
}

function forgetChromePress() {
  if (chromePressed) {
    setTimeout(() => (chromePressed = false), 0)
  }
}

/** Each block stays one tab stop once the copy is editable; while it is read-only a block
 *  takes focus only from the viewer, when the way back hands it over. */
function blockTabindex(block: ResultBlock, pageIndex: number, index: number): number | undefined {
  if (block.kind === 'comment' || isEditing(pageIndex, index)) {
    return undefined
  }
  return editable.value ? 0 : -1
}

// --- the block menu -----------------------------------------------------------------------

interface BlockMenu {
  at: Point
  /** The rows it acts on, by key, in order. */
  keys: string[]
  header: string
  items: MenuItem[]
  /** Opened from the keyboard: its first item highlighted, and focus after it chosen by it. */
  fromKey: boolean
  /** Leaves its blocks selected when it closes: opened from the keyboard, or over a
   *  selection the keyboard made. */
  keep: boolean
}

const blockMenu = ref<BlockMenu | null>(null)
/** What the chosen action leaves for the menu's close: the blocks to select or focus, and
 *  whether focus is the close's to move — an ask moves it itself. */
let menuAfter: { keys: string[]; focus: boolean } | null = null
let menuClosedAt = 0
let menuClosedBy: EventTarget | null = null

/** The handle's click: the menu for its block — or the whole selection when the block is in
 *  one. The blocks an open editor holds have one handle; it writes the editor back first and
 *  acts on the blocks the text became. */
function onHandleClick(event: MouseEvent, key: string) {
  const handle = event.currentTarget
  if (
    performance.now() - menuClosedAt < REOPEN_GUARD_MS &&
    handle instanceof Element &&
    menuClosedBy instanceof Node &&
    handle.contains(menuClosedBy)
  ) {
    return
  }
  const target = handleTarget(key)
  void openBlockMenu(target.keys, target.at, false, target.keyboard)
}

/** The blocks a handle acts on, an open editor written back first: those the editor holding
 *  its block became; else the whole selection its block is in, or the block alone. `at` is the
 *  block focus returns to, `keyboard` whether the keyboard made the selection. */
function handleTarget(key: string): { keys: string[]; at: string; keyboard: boolean } {
  const open = editing.value
  if (open && key === blockKey(open)) {
    const count = draftBlockCount()
    commitEdit()
    const keys = rowKeysIn(open.page, open.index, count)
    return { keys, at: keys[0] ?? key, keyboard: false }
  }
  // Where the block stands once the editor is written back, read before it is.
  const at = blockKey(afterCommit(parseKey(key)))
  commitEdit()
  if (selectedKeys.value.has(at)) {
    return { keys: [...selectedKeys.value], at, keyboard: blockSelection.value?.keyboard ?? false }
  }
  return { keys: [at], at, keyboard: false }
}

/**
 * Opens the menu beside the handle, to its right and top-aligned with the block. While it is
 * open its blocks are the selection — washed, without the hint bar unless the keyboard made
 * it — so it is plain what the menu acts on. The skills are read again for the next menu; this
 * one keeps the list it opened with.
 */
async function openBlockMenu(keys: string[], handleKey: string, fromKey: boolean, keep: boolean) {
  if (!keys.length) {
    return
  }
  if (!keep) {
    selectKeys(keys, false)
  }
  void loadSkills()
  menuHandleKey.value = handleKey
  await nextTick()
  const block = scroller.value?.querySelector<HTMLElement>(`[data-block="${handleKey}"]`)
  if (!block) {
    menuHandleKey.value = null
    return
  }
  const handle = block.querySelector<HTMLElement>(':scope > .block-handle')?.getBoundingClientRect()
  const top = block.getBoundingClientRect().top
  blockMenu.value = {
    at: { x: handle ? handle.right + 4 : block.getBoundingClientRect().left, y: top },
    keys,
    header: menuHeader(keys),
    items: blockMenuItems(keys),
    fromKey,
    keep,
  }
}

function rowHead(key: string): PlacedBlock | null {
  const row = rows.value[rowIndexOf.value.get(key) ?? -1]
  return row ? (placed.value[row.first] ?? null) : null
}

/** What the menu acts on: the block's kind, or how many blocks. */
function menuHeader(keys: readonly string[]): string {
  const only = keys.length === 1 ? rowHead(keys[0]!) : null
  return only ? kindLabel(only.block) : t('viewer.block.count', { n: keys.length }, keys.length)
}

/** What *Ask* and *Translate* say they ask about. */
function askWhich(blocks: readonly ResultBlock[]): 'paragraph' | 'section' | 'formula' | 'block' | 'blocks' {
  const only = blocks.length === 1 ? blocks[0]! : null
  return only ? askKind(only) : 'blocks'
}

/** The heads of a run's rows: a collapsed heading stands for itself alone, to everything but
 *  a move (docs/web.md § Editing, *A collapsed section is its heading, except to a move*). */
function rowHeads(range: RowRange): PlacedBlock[] {
  return rows.value.slice(range.from, range.to + 1).map((row) => placed.value[row.first]!)
}

function rowsMarkdown(range: RowRange): string {
  return rowHeads(range)
    .map((entry) => entry.block.src)
    .join('\n\n')
}

/** The menu's items, in four groups (docs/web.md § Editing, *The block handle and its menu*). */
function blockMenuItems(keys: readonly string[]): MenuItem[] {
  const range = rangeOf(keys)
  if (!range) {
    return []
  }
  const blocks = rowHeads(range).map((entry) => entry.block)
  const which = askWhich(blocks)
  const kinds = blocks.map(blockKindName)
  const single = keys.length === 1 ? keys[0]! : null
  const items: MenuItem[] = [{ key: 'ask', label: t(`viewer.block.ask.${which}`), icon: 'message-circle' }]
  if (translateSkill.value && blocks.some(translatable)) {
    items.push({
      key: 'translate',
      label: t(`viewer.block.translate.${which === 'formula' ? 'block' : which}`),
      icon: 'languages',
      shortcut: '/translate',
      shortcutMono: true,
    })
  }
  items.push({
    key: 'quote',
    label: t('viewer.block.quote'),
    icon: 'notebook-pen',
    separated: true,
    disabled: excerptPassage(blocks.map((block) => block.src).join('\n\n')) === null,
  })
  if (single !== null && markers.value.has(single)) {
    items.push({ key: 'excerpt', label: t('viewer.block.excerpt'), icon: 'quote' })
  }
  items.push(
    { key: 'copy', label: t('viewer.block.copy'), icon: 'copy', shortcut: keyLabel('mod+shift+c') },
    { key: 'link', label: t('viewer.block.link'), icon: 'link' },
    // A markdown document has no original; a parse that kept none says so.
    ...(props.markdownDocument
      ? []
      : [
          {
            key: 'original',
            label: t('viewer.block.original'),
            icon: 'file-search' as const,
            disabled: !props.original,
            description: props.original ? undefined : t('viewer.noOriginal'),
          },
        ]),
    {
      key: 'turn',
      label: t('viewer.block.turnInto'),
      icon: 'repeat',
      separated: true,
      disabled: kinds.every((kind) => kind === null),
      children: TURN_KINDS.map((kind) => ({
        key: `turn:${kind}`,
        label: t(`viewer.convert.${kind}`),
        checked: kinds.every((current) => current === kind),
        shortcut: SLASH_CONVERSIONS.find((item) => item.key === kind)?.markdown || undefined,
        shortcutMono: true,
      })),
    },
    {
      key: 'up',
      label: t('viewer.block.moveUp'),
      icon: 'arrow-up',
      shortcut: keyLabel('mod+shift+up'),
      disabled: moveTarget(rows.value, range.from, range.to, 'up') === null,
    },
    {
      key: 'down',
      label: t('viewer.block.moveDown'),
      icon: 'arrow-down',
      shortcut: keyLabel('mod+shift+down'),
      disabled: moveTarget(rows.value, range.from, range.to, 'down') === null,
    },
  )
  const heading = single !== null ? headingAt.value.get(single) : undefined
  if (heading) {
    const shut = collapsed.value.has(heading.slug)
    items.push({
      key: 'fold',
      label: t(shut ? 'viewer.fold.expand' : 'viewer.fold.collapse'),
      icon: shut ? 'chevron-right' : 'chevron-down',
    })
  }
  items.push({ key: 'delete', label: t('viewer.block.delete'), icon: 'trash', danger: true, separated: true })
  return items
}

function onBlockMenuSelect(choice: string) {
  const menu = blockMenu.value
  const range = menu ? rangeOf(menu.keys) : null
  if (!menu || !range) {
    return
  }
  const heads = rowHeads(range)
  const keep = { keys: menu.keys, focus: true }
  if (choice === 'ask' || choice === 'translate') {
    const request = askAbout(heads)
    menuAfter = { keys: menu.keys, focus: false }
    void askAgent(choice === 'translate' ? { ...request, command: 'translate', send: true } : request, menu.keys[0]!)
  } else if (choice === 'quote') {
    quoteInNotes(rowsMarkdown(range), heads[0]!)
    menuAfter = keep
  } else if (choice === 'excerpt') {
    // From the keyboard focus goes into the notes, at the excerpt, so what was reached is
    // read out; from the pointer it stays, as the marker leaves it.
    revealExcerpt(menu.keys[0]!, menu.fromKey)
    menuAfter = { keys: menu.keys, focus: !menu.fromKey }
  } else if (choice === 'copy') {
    void writeClipboard(rowsMarkdown(range), t('viewer.note.copied'))
    menuAfter = keep
  } else if (choice === 'link') {
    copyLink(heads[0]!)
    menuAfter = keep
  } else if (choice === 'original') {
    // The document goes with the Markdown view, so there is no block to hand focus back to.
    menuAfter = { keys: menu.keys, focus: false }
    showInOriginal(heads[0]!)
  } else if (choice.startsWith('turn:')) {
    const turned = turnRows(range, choice.slice('turn:'.length) as BlockKindName)
    menuAfter = { keys: turned.length ? turned : menu.keys, focus: true }
  } else if (choice === 'up' || choice === 'down') {
    const moved = moveRows(range, choice)
    menuAfter = { keys: moved.length ? moved : menu.keys, focus: true }
  } else if (choice === 'fold') {
    const heading = headingAt.value.get(menu.keys[0]!)
    if (heading) {
      setFold(heading.slug, !collapsed.value.has(heading.slug))
    }
    menuAfter = keep
  } else if (choice === 'delete') {
    menuAfter = { keys: deleteRows(range), focus: true }
  }
}

/**
 * Focus after the menu (docs/web.md § Editing, *Focus after the block menu*): the first of the
 * blocks it acted on — the block now in place after a delete, the moved or converted blocks,
 * the heading after a fold — or *Add text* when no block is left. A menu the keyboard opened,
 * or opened over a selection the keyboard made, leaves its blocks selected; one the pointer
 * opened on a lone block leaves it focused and nothing selected. A press elsewhere, a scroll
 * or Tab is the reader moving on: the selection goes and focus stays where they took it.
 */
function onBlockMenuClose(cause?: Event) {
  const menu = blockMenu.value
  const after = menuAfter
  blockMenu.value = null
  menuHandleKey.value = null
  menuAfter = null
  menuClosedAt = performance.now()
  menuClosedBy = cause?.target ?? null
  if (!menu) {
    return
  }
  const tabbed = cause instanceof KeyboardEvent && cause.key === 'Tab'
  if (cause && (tabbed || !(cause instanceof KeyboardEvent))) {
    if (!(tabbed && menu.keep)) {
      blockSelection.value = null
    }
    return
  }
  void nextTick(() => {
    const keys = (after?.keys ?? menu.keys).filter((key) => rowIndexOf.value.has(key))
    if (menu.keep && keys.length) {
      selectKeys(keys, true)
    } else {
      blockSelection.value = null
    }
    if (after && !after.focus) {
      return
    }
    if (keys.length) {
      focusBlock(keys[0]!)
    } else {
      scroller.value?.querySelector<HTMLElement>('.block-add')?.focus()
    }
  })
}

// --- block actions ------------------------------------------------------------------------

/** What *Ask* puts in the composer: a lone heading as its section's chip, anything else as the
 *  blocks' markdown. */
function askAbout(heads: readonly PlacedBlock[]): AskRequest {
  const only = heads.length === 1 ? heads[0]! : null
  if (only && isHeading(only.block)) {
    return { section: { heading: only.block.text, text: sectionSource(pages.value, only.page, only.index) } }
  }
  return { selection: heads.map((entry) => entry.block.src).join('\n\n') }
}

/** Moves a run one visible item up or down; the keys of the rows it now covers, or none. */
function moveRows(range: RowRange, direction: 'up' | 'down'): string[] {
  const target = moveTarget(rows.value, range.from, range.to, direction)
  return target ? moveRun(range, target.target, target.place) : []
}

/**
 * Moves rows `from`–`to` — a collapsed heading with its whole section — before or after the
 * block at `target` of `placed` (`moveBlocks`). A fold the run lands in opens, so the reader
 * keeps sight of it; the moved headings' own folds follow them. The keys of the rows it now
 * covers, or none when nothing moved.
 */
function moveRun(range: RowRange, target: number, place: 'before' | 'after'): string[] {
  const run = rows.value.slice(range.from, range.to + 1)
  const first = placed.value[run[0]!.first]
  const last = placed.value[run[run.length - 1]!.last]
  const aim = placed.value[target]
  if (!first || !last || !aim) {
    return []
  }
  const moved = moveBlocks(markdown.value, { from: first, to: last }, aim, place)
  if (!moved) {
    return []
  }
  // Where each row's own block lands, counted from the run's first.
  const offsets = run.map((row) => row.first - run[0]!.first)
  applyDocument(moved.markdown)
  const start = placedIndex.value.get(blockKey(moved.first))
  const end = placedIndex.value.get(blockKey(moved.last))
  if (start === undefined || end === undefined) {
    return []
  }
  openFoldsOver(offsets.map((offset) => start + offset))
  showNote(t('viewer.note.moved'), true)
  return rowsCovering(start, end)
}

/** Deletes the rows' blocks — a collapsed heading alone, its section then shown — and says how
 *  many, with *Undo*. The key of the row now standing in their place, or none. */
function deleteRows(range: RowRange): string[] {
  const heads = rowHeads(range)
  const next = replaceBlockSources(
    markdown.value,
    heads.map((at) => ({ page: at.page, index: at.index, src: '' })),
  )
  if (next === markdown.value) {
    return []
  }
  applyDocument(next)
  showNote(t('viewer.note.deleted', { n: heads.length }, heads.length), true)
  const now = rows.value[range.from] ?? rows.value[range.from - 1]
  return now ? [now.key] : []
}

/** Turns each block of the run that can be into `kind` (`convertBlock`); the keys of the rows
 *  the converted run now covers, or none when nothing changed. */
function turnRows(range: RowRange, kind: BlockKindName): string[] {
  const heads = rowHeads(range)
  const edits: (BlockAt & { src: string })[] = []
  /** Blocks a conversion added on each page: what the run's last block moved by. */
  const grown = new Map<number, number>()
  for (const at of heads) {
    const converted = convertBlock(at.block.src, kind)
    if (converted === null || converted === at.block.src) {
      continue
    }
    edits.push({ page: at.page, index: at.index, src: converted })
    const count = parseBlocks(converted).length
    grown.set(at.page, (grown.get(at.page) ?? 0) + count - 1)
  }
  const next = replaceBlockSources(markdown.value, edits)
  if (next === markdown.value) {
    return []
  }
  const first = heads[0]!
  const last = heads[heads.length - 1]!
  applyDocument(next)
  // With *Undo*, as a delete: Safari takes ⌘Z off a text field (docs/web.md § Editing, *Undo
  // and the status note*).
  showNote(t('viewer.note.turned', { kind: t(`viewer.convert.${kind}`) }), true)
  const start = placedIndex.value.get(blockKey(first))
  const end = placedIndex.value.get(blockKey({ page: last.page, index: last.index + (grown.get(last.page) ?? 0) }))
  return start === undefined || end === undefined ? [] : rowsCovering(start, end)
}

/** *Copy link to block*: a reference to the block — its name linking to the app's own origin,
 *  in the current locale — as markdown and as HTML (docs/web.md § Editing, *The block handle
 *  and its menu*; § Files, *A block can be linked to*). */
function copyLink(at: BlockAt) {
  const block = pages.value[at.page]?.blocks[at.index]
  if (!block) {
    return
  }
  const anchor = blockAnchor(pages.value, at, outline.value)
  const path = localePath({ path: '/files', query: { document: String(props.documentId), block: anchor } })
  const href = new URL(path, window.location.origin).href
  const name = blockName(block, nameText.value)
  // The destination's parentheses escaped, or a `)` in the block's words would end the link.
  const markdown = `[${name.replace(/[[\]]/g, '\\$&')}](${href.replace(/\(/g, '%28').replace(/\)/g, '%29')})`
  const anchorEl = document.createElement('a')
  anchorEl.href = href
  anchorEl.textContent = name
  void writeClipboard(markdown, t('viewer.note.linkCopied'), anchorEl.outerHTML)
}

/** Writes to the clipboard — with an HTML form too, where the browser takes one — and says
 *  so; or says it could not, never *Copied* for a write the browser refused. */
async function writeClipboard(text: string, note: string, html?: string) {
  try {
    if (html && typeof ClipboardItem === 'function') {
      await navigator.clipboard.write([
        new ClipboardItem({
          'text/plain': new Blob([text], { type: 'text/plain' }),
          'text/html': new Blob([html], { type: 'text/html' }),
        }),
      ])
    } else {
      await navigator.clipboard.writeText(text)
    }
    showNote(note, false)
  } catch {
    showNote(t('viewer.note.copyFailed'), false)
  }
}

// --- undo and the status note ----------------------------------------------------------------

function currentText(file: UndoFile): string {
  return file === 'document' ? markdown.value : notes.value
}

/**
 * Undo or redo the last block action: its file put back and saved like any edit. In the
 * document what came back is selected and scrolled into view, since an undone move can land
 * off screen; in the notes it is scrolled to and washed.
 */
function stepUndo(direction: 'undo' | 'redo', keyboard: boolean) {
  const step = direction === 'undo' ? undo.undo(currentText) : undo.redo(currentText)
  if (!step) {
    return
  }
  if (step.file === 'document') {
    markdown.value = step.text
    saveState.value = 'editing'
    void contentSaves.save()
    const restored = blocksInRanges(step.text, placed.value, step.ranges)
    openFoldsOver(restored)
    const keys = restored.length ? rowsCovering(Math.min(...restored), Math.max(...restored)) : []
    selectKeys(keys, keyboard)
    void nextTick(() => {
      if (keys.length) {
        focusBlock(keys[0]!)
      }
    })
  } else {
    notes.value = step.text
    notesState.value = 'editing'
    void notesSaves.save()
    const range = step.ranges[0] ?? { start: 0, end: 0 }
    const first = blockIndexAt(step.text, range.start)
    const last = blockIndexAt(step.text, Math.max(range.start, range.end - 1))
    if (phone.value && !notesShown.value) {
      // The notes are another pane: a quote undone from the text leaves the reader there
      // (docs/web.md § Result viewer, *On a phone and a tablet*).
      notesNew.value = direction === 'redo'
    } else {
      void revealNotes(range.start, last - first + 1, false)
    }
  }
  showNote(t(direction === 'undo' ? 'viewer.note.undone' : 'viewer.note.redone'), false)
}

function isTextField(target: EventTarget | null): boolean {
  return target instanceof HTMLElement && (target.isContentEditable || target.matches('input, textarea, select'))
}

/** ⌘Z and ⇧⌘Z (Ctrl+Y elsewhere) with focus in the document pane and no editor open. Any
 *  other key is the reader's next action, which a note carrying *Undo* waits for. */
function onPaneKey(event: KeyboardEvent) {
  const undoKey = matches(event, 'mod+z')
  const redoKey = matches(event, 'mod+shift+z') || (!apple && matches(event, 'mod+y'))
  if (!undoKey && !redoKey) {
    // Tab, and the keys pressed on the note's own buttons, reach the note rather than end it.
    const onNote = event.target instanceof Element && event.target.closest('.foot .note') !== null
    if (!onNote && !['Shift', 'Meta', 'Control', 'Alt', 'Tab'].includes(event.key)) {
      hideUndoNote()
    }
    return
  }
  if (!editable.value || editing.value || isTextField(event.target)) {
    return
  }
  event.preventDefault()
  hideUndoNote()
  stepUndo(undoKey ? 'undo' : 'redo', true)
}

/** The one line at the pane's foot an action with nothing else to show confirms in, and the
 *  viewer's one polite live region for what its notes, the selection and a drag say. */
const { note: statusNote, show, hold: holdNote, hide: hideNote, hideSticky: hideUndoNote, liveText, announce } = useStatusNote()
/** Where the note's *View* leads: the excerpt a phone quoted into the notes, another pane. */
let noteView: { at: number; count: number } | null = null

function showNote(text: string, undoable: boolean, view: { at: number; count: number } | null = null) {
  noteView = view
  show(text, undoable, view !== null)
}

/** The note's *View*: the notes, on what the note was about. */
function viewNoted() {
  const view = noteView
  hideNote()
  noteView = null
  if (view) {
    void revealNotes(view.at, view.count, false)
  }
}

watch(
  () => (showHint.value ? selectedKeys.value.size : 0),
  (count, before) => {
    if (count && count !== before) {
      announce(t('viewer.select.count', { n: count }, count))
    }
  },
)

// --- dragging blocks ----------------------------------------------------------------------

/** The rows a drag carries, by key, and their run, while it is in the air. */
const dragKeys = ref<ReadonlySet<string>>(new Set())
let dragRun: RowRange | null = null
/** Where the drop would land, and the line that marks it, in the pane's coordinates. */
let dropAt: { target: number; place: 'before' | 'after' } | null = null
const dropLine = ref<{ top: number; left: number; width: number } | null>(null)
let dropSaid = ''
const dragCard = ref<DragCardControls | null>(null)

/** What each block's handle reads to know whether it is drawn (docs/web.md § Editing, *The
 *  block handle and its menu*): read by the handle itself, so a hover or focus move
 *  re-renders handles, not the document. */
const handleState: BlockHandleState = {
  editable,
  hovered: hoveredKey,
  focused: focusedKey,
  menuKey: menuHandleKey,
  menuOpen: computed(() => blockMenu.value !== null),
  selected: selectedKeys,
  moving: dragKeys,
  label: (block) => t('viewer.block.handle', { name: blockName(block, nameText.value) }),
}

/**
 * The handle's drag carries its block, or the whole selection when its block is in one
 * (docs/web.md § Editing, *Moving blocks*). An open editor is written back first, so the run
 * is the document as it stands. The drag holds the blocks' markdown as text, so dropped on
 * another text field it inserts what a paste would.
 */
function onHandleDragStart(event: DragEvent, key: string) {
  const transfer = event.dataTransfer
  if (!transfer || !editable.value) {
    event.preventDefault()
    return
  }
  chromePressed = false
  const range = rangeOf(handleTarget(key).keys)
  if (!range) {
    event.preventDefault()
    return
  }
  dragRun = range
  dragKeys.value = new Set(rows.value.slice(range.from, range.to + 1).map((row) => row.key))
  transfer.effectAllowed = 'copyMove'
  transfer.setData(BLOCK_DRAG_TYPE, JSON.stringify([...dragKeys.value]))
  transfer.setData('text/plain', rowsMarkdown(range))
  // A small card rather than the browser's picture of the block: written here, since the
  // drag image is taken before the next render.
  const head = rowHeads(range)[0]
  if (head) {
    dragCard.value?.paint(transfer, blockPlain(head.block) || blockName(head.block, nameText.value))
  }
}

/** Image files dragged over the editable document, where it can hold them: theirs to land
 *  between blocks on the dragged block's drop line (docs/web.md § Editing, *Images*). */
function carriesImageFiles(event: DragEvent): boolean {
  return !dragRun && editable.value && carriesFiles(event.dataTransfer)
}

/** Blocks dragged from an answer in the agent panel: a copy to land on the drop line, with no
 *  run of the document's to move (docs/web.md § The agent panel, *An answer is blocks*). */
function carriesAnswerBlocks(event: DragEvent): boolean {
  return !dragRun && editable.value && carries(event.dataTransfer, ANSWER_DRAG_TYPE)
}

/** The last `dragover` the pane took a copy for — image files or an answer's blocks: any
 *  other means the pointer left it. */
let paneCopyEvent: DragEvent | null = null

/** `dragover` decides (`app/lib/dnd.ts`): over the pane a block drag, an answer's blocks or
 *  image files are claimed, the pane scrolls near its edges, and the drop line follows the
 *  pointer. */
function onPaneDragOver(event: DragEvent) {
  const images = carriesImageFiles(event)
  const copy = images || carriesAnswerBlocks(event)
  if (!copy && (!dragRun || !carries(event.dataTransfer, BLOCK_DRAG_TYPE))) {
    return
  }
  claimDrag(event, images ? 'image' : 'block')
  paneCopyEvent = copy ? event : null
  if (copy) {
    window.addEventListener('pointermove', endCopyDrag, { once: true })
  }
  event.preventDefault()
  setDropEffect(event, copy ? 'copy' : 'move')
  const box = scroller.value
  if (box) {
    const rect = box.getBoundingClientRect()
    if (event.clientY < rect.top + AUTOSCROLL_EDGE_PX) {
      box.scrollTop -= AUTOSCROLL_STEP_PX
    } else if (event.clientY > rect.bottom - AUTOSCROLL_EDGE_PX) {
      box.scrollTop += AUTOSCROLL_STEP_PX
    }
  }
  placeDropLine(event.clientY)
}

/**
 * The drop line, in the gap the pointer is nearest: before or after the hovered row by its
 * vertical middle, a collapsed section one row. A drop inside the moving run, or where it
 * would move nothing, draws no line; files have no run, and land in any gap. A screen reader
 * hears the target as it changes.
 */
function placeDropLine(y: number) {
  const box = scroller.value
  const pane = paneEl.value
  const run = dragRun
  const list = rows.value
  if (!box || !pane || !list.length) {
    return
  }
  const rectAt = (index: number) => box.querySelector(`[data-block="${list[index]!.key}"]`)?.getBoundingClientRect() ?? null
  // The last row whose top is above the pointer: rows run down the pane in order.
  let low = 0
  let high = list.length - 1
  let found = 0
  while (low <= high) {
    const middle = (low + high) >> 1
    const rect = rectAt(middle)
    if (rect && rect.top <= y) {
      found = middle
      low = middle + 1
    } else {
      high = middle - 1
    }
  }
  const rect = rectAt(found)
  const after = rect !== null && y >= (rect.top + rect.bottom) / 2
  // The drop goes before row `gap`.
  const gap = after ? found + 1 : found
  if (!rect || (run && gap >= run.from && gap <= run.to + 1)) {
    clearDropLine()
    return
  }
  const above = gap > 0 ? rectAt(gap - 1) : null
  const below = gap < list.length ? rectAt(gap) : null
  const lineY = above && below ? (above.bottom + below.top) / 2 : above ? above.bottom + 10 : below ? below.top - 10 : y
  const column = box.querySelector('.prose')?.getBoundingClientRect()
  const paneRect = pane.getBoundingClientRect()
  dropAt = after ? { target: list[found]!.last, place: 'after' } : { target: list[found]!.first, place: 'before' }
  dropLine.value = {
    top: lineY - paneRect.top,
    left: (column?.left ?? paneRect.left) - paneRect.left,
    width: column?.width ?? paneRect.width,
  }
  const said = `${list[found]!.key}:${after}`
  if (said !== dropSaid) {
    dropSaid = said
    const name = blockName(placed.value[list[found]!.first]!.block, nameText.value)
    announce(t(after ? 'viewer.block.dropAfter' : 'viewer.block.dropBefore', { name }))
  }
}

function clearDropLine() {
  dropAt = null
  dropLine.value = null
}

function onPaneDrop(event: DragEvent) {
  if (carriesImageFiles(event)) {
    event.preventDefault()
    const at = dropAt
    endDrag()
    const files = droppedFiles(event).filter(isImageFile)
    if (files.length) {
      void dropImages(files, at)
    }
    return
  }
  if (carriesAnswerBlocks(event)) {
    event.preventDefault()
    const at = dropAt
    endDrag()
    const blocks = droppedBlocksMarkdown(event.dataTransfer?.getData('text/plain') ?? '')
    const { target, place } = commitDropAt(at)
    if (blocks !== null && landBlocks(blocks, target, place)) {
      showNote(t('viewer.note.blockAdded'), false)
    }
    return
  }
  if (!dragRun || !carries(event.dataTransfer, BLOCK_DRAG_TYPE)) {
    return
  }
  event.preventDefault()
  const run = dragRun
  const at = dropAt
  endDrag()
  if (at) {
    blockSelection.value = null
    moveRun(run, at.target, at.place)
  }
}

/** Writes an open editor back and answers where the drop line was in the document that
 *  leaves: the draft may become more blocks or fewer, and a block after it moves by the
 *  difference (`afterCommit`). */
function commitDropAt(at: { target: number; place: 'before' | 'after' } | null): { target: BlockAt | null; place: 'before' | 'after' } {
  const aimed = at ? placed.value[at.target] : undefined
  const open = editing.value
  let target: BlockAt | null = null
  let place = at?.place ?? 'after'
  if (aimed && open && aimed.page === open.page && aimed.index >= open.index && aimed.index < open.index + span.value) {
    // On the open draft's own edge: after its last block, or before its first — or before
    // what follows it, when it becomes no block at all.
    const count = draftBlockCount()
    const after = place === 'after' && count > 0
    target = { page: open.page, index: after ? open.index + count - 1 : open.index }
    place = after ? 'after' : 'before'
  } else if (aimed) {
    target = afterCommit({ page: aimed.page, index: aimed.index })
  }
  commitEdit()
  return { target, place }
}

/** Image files dropped on the document: each uploaded, then all of them inserted where the
 *  line was — at the end without one — as one block action. An open editor is written back
 *  first, and again once the files are in, so no block under an editor moves out from under
 *  it. The line's place is held by the blocks around it (`placeNear`): the reader may edit
 *  while the files upload. */
async function dropImages(files: File[], at: { target: number; place: 'before' | 'after' } | null) {
  const { target, place } = commitDropAt(at)
  const near = placeNear(markdown.value, target, place)
  const id = props.documentId
  const lines: string[] = []
  for (const file of files) {
    const line = await uploadImage(file)
    // The viewer closed, or turned to another document, while it uploaded: nothing lands,
    // and the rest are not sent (docs/web.md § Editing, *Images*).
    if (closed || id !== props.documentId) {
      return
    }
    if (line) {
      lines.push(line)
    }
  }
  commitEdit()
  const found = findPlace(markdown.value, near)
  if (lines.length && landBlocks(lines.join('\n\n'), found.target, found.place)) {
    showNote(t('viewer.note.imagesAdded', { n: lines.length }, lines.length), false)
  }
}

/** Blocks inserted before or after `target` — at the end without one — as one block action,
 *  a fold over them opened. False when nothing was inserted. */
function landBlocks(blocks: string, target: BlockAt | null, place: 'before' | 'after'): boolean {
  const inserted = insertBlocks(markdown.value, target, place, blocks)
  if (!inserted) {
    return false
  }
  applyDocument(inserted.markdown)
  const start = placedIndex.value.get(blockKey(inserted.first))
  if (start !== undefined) {
    openFoldsOver([start])
  }
  return true
}

/** Anything not claimed for a block drag — or, for files, any `dragover` but the pane's own —
 *  takes the line away: the pointer left the pane. */
function onWindowDragOver(event: DragEvent) {
  if (dragRun ? dragClaim(event) !== 'block' : dropLine.value && paneCopyEvent !== event) {
    clearDropLine()
  }
}

/** A copy's drop line outliving its drag — the drag's source taken off the page, as an
 *  answer's block is when the answer is stored, so its `dragend` never reached the window —
 *  goes at the next pointer move, which no drag fires (docs/web.md § Editing, *Moving
 *  blocks*). */
function endCopyDrag() {
  if (!dragRun) {
    endDrag()
  }
}

/** Escape, a drop outside the document, or a reload: the drag is over. */
function endDrag() {
  dragRun = null
  paneCopyEvent = null
  dragKeys.value = new Set()
  dropSaid = ''
  clearDropLine()
  scheduleWaitingImages()
}

// --- the selection toolbar ------------------------------------------------------------------

interface ToolbarState {
  /** The surface the selection is on: the document pane or the notes card. */
  where: 'document' | 'notes'
  first: ToolbarRect
  last: ToolbarRect
  bounds: ToolbarRect
  translate: boolean
}

const toolbar = ref<ToolbarState | null>(null)
const paneEl = ref<HTMLElement | null>(null)
/** The notes under the card's head, which the notes' toolbar is positioned against. */
const notesBody = ref<HTMLElement | null>(null)
/** A press on a surface — the document pane or the notes card — is down: the toolbar waits
 *  for its release (docs/web.md § Editing, *When it shows*). */
let surfaceHeld = false
let toolbarTimer: ReturnType<typeof setTimeout> | undefined
let toolbarFrame = 0
/** A coarse pointer: the toolbar sits under the selection, where the platform's callout is not. */
const coarse = ref(false)
let coarseQuery: MediaQueryList | null = null

function onCoarseChange(change: MediaQueryListEvent) {
  coarse.value = change.matches
  layout.value = readLayout()
}

/** A primary press on a surface hides the toolbar and holds it until the release. A press on
 *  the toolbar itself is its own, and a press with another button — a right click, for the
 *  browser's menu — neither hides nor holds it (docs/web.md § Editing, *When it shows*). */
function onSurfacePointerDown(event: PointerEvent) {
  if (event.button !== 0 || (event.target instanceof Element && event.target.closest('[role="toolbar"]'))) {
    return
  }
  surfaceHeld = true
  clearTimeout(toolbarTimer)
  toolbar.value = null
}

function onWindowPointerUp() {
  forgetChromePress()
  if (!surfaceHeld) {
    return
  }
  surfaceHeld = false
  // After the release's own work: a drag over rendered blocks opens an editor on mouseup.
  void nextTick(() => requestAnimationFrame(readToolbar))
}

function onSelectionChange() {
  if (surfaceHeld) {
    return
  }
  clearTimeout(toolbarTimer)
  const selection = window.getSelection()
  if (!selection || selection.isCollapsed) {
    toolbar.value = null
    return
  }
  toolbarTimer = setTimeout(readToolbar, TOOLBAR_SETTLE_MS)
}

function screenRect(rect: DOMRect): ToolbarRect {
  return { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom }
}

/** The key of the block a node is in, inside the document pane. */
function blockOfNode(node: Node): string | null {
  const element = node instanceof Element ? node : node.parentElement
  const block = element?.closest<HTMLElement>('[data-block]')
  return block && scroller.value?.contains(block) ? (block.dataset.block ?? null) : null
}

/** Shows the toolbar over a non-collapsed selection on one of its surfaces — the document
 *  pane on the Markdown view, in the open editor or over rendered blocks, or the notes card on
 *  either view (docs/web.md § Editing, *The notes have it too*) — or hides it. Only once the
 *  copy is editable. */
function readToolbar() {
  const selection = window.getSelection()
  if (!editable.value || !selection || selection.isCollapsed || !selection.rangeCount) {
    toolbar.value = null
    return
  }
  const firstRange = selection.getRangeAt(0)
  const lastRange = selection.getRangeAt(selection.rangeCount - 1)
  const holds = (box: HTMLElement | null) =>
    box !== null && box.contains(firstRange.commonAncestorContainer) && box.contains(lastRange.commonAncestorContainer)
  const where = tab.value === 'markdown' && holds(scroller.value) ? 'document' : holds(notesBody.value) ? 'notes' : null
  const surface = where === 'document' ? paneEl.value : where === 'notes' ? notesBody.value : null
  if (!where || !surface) {
    toolbar.value = null
    return
  }
  const first = [...firstRange.getClientRects()].find((rect) => rect.width > 0 && rect.height > 0)
  const last = [...lastRange.getClientRects()].filter((rect) => rect.width > 0 && rect.height > 0).pop()
  if (!first || !last) {
    toolbar.value = null
    return
  }
  toolbar.value = {
    where,
    first: screenRect(first),
    last: screenRect(last),
    bounds: screenRect(surface.getBoundingClientRect()),
    translate: where === 'document' && translateSkill.value && selectionTranslates(selection),
  }
}

/** Whether the selection touches a block `/translate` translates. */
function selectionTranslates(selection: Selection): boolean {
  const open = editing.value
  const start = blockOfNode(selection.getRangeAt(0).startContainer)
  if (open && start === blockKey(open)) {
    const picked = blockEditor?.selectedMarkdown()
    return picked !== null && picked !== undefined && parseBlocks(picked.markdown).some(translatable)
  }
  const end = blockOfNode(selection.getRangeAt(selection.rangeCount - 1).endContainer)
  const from = start === null ? undefined : placedIndex.value.get(start)
  const to = end === null ? undefined : placedIndex.value.get(end)
  return from !== undefined && to !== undefined && placed.value.slice(from, to + 1).some((entry) => translatable(entry.block))
}

/** The passage the toolbar acts on, as markdown, and the block it starts in once an open
 *  editor is written back: inside the editor its own serializer over its selection, over
 *  rendered blocks the walk Ctrl+C makes. */
function toolbarPassage(): { markdown: string; at: BlockAt } | null {
  const selection = window.getSelection()
  if (!selection || selection.isCollapsed || !selection.rangeCount) {
    return null
  }
  const start = blockOfNode(selection.getRangeAt(0).startContainer)
  const open = editing.value
  if (open && start === blockKey(open)) {
    const picked = blockEditor?.selectedMarkdown()
    if (!picked) {
      return null
    }
    // Counted on their own, the blocks before can come to one more than the whole draft holds
    // there — a list right before a list reads as one — so the index stays within the draft.
    const before = parseBlocks(picked.before).length
    return { markdown: picked.markdown, at: { page: open.page, index: open.index + Math.min(before, draftBlockCount() - 1) } }
  }
  const text = selectionMarkdown(selection)
  return text && start ? { markdown: text, at: afterCommit(parseKey(start)) } : null
}

function onToolbarAction(action: 'ask' | 'quote' | 'copy') {
  const passage = toolbarPassage()
  if (!passage) {
    return
  }
  if (action === 'copy') {
    void writeClipboard(passage.markdown, t('viewer.note.copied'))
    return
  }
  toolbar.value = null
  if (action === 'quote') {
    // The excerpt names the section as the document has it with the draft written in.
    const focus = commitOpenEditor(null)
    quoteInNotes(passage.markdown, passage.at)
    if (focus !== null) {
      void nextTick(() => focusBlock(focus))
    }
  } else {
    void askAgent({ selection: passage.markdown }, blockKey(passage.at))
  }
}

/** The toolbar's skill list: every user-invocable skill, `translate` only where the selection
 *  touches something it translates (docs/web.md § Editing, *The selection toolbar*). */
const toolbarSkills = computed((): ToolbarSkill[] =>
  skills.value
    .filter((skill) => skill.name !== 'translate' || toolbar.value?.translate)
    .map((skill) => ({ name: skill.name, description: skill.description, icon: skillIcon(skill.name) })),
)

/** A skill picked from the toolbar's list, with the passage read at the press. */
function onToolbarSkill(name: string) {
  const passage = toolbarPassage()
  if (!passage) {
    return
  }
  toolbar.value = null
  void askAgent({ selection: passage.markdown, command: name, send: true }, blockKey(passage.at))
}

/** The notes' toolbar (docs/web.md § Editing, *The notes have it too*): the notes editor's
 *  selection as markdown, asked about or copied. Focus stays in the notes when a running turn
 *  leaves the composer unfocused, since the toolbar took none. */
function onNotesToolbarAction(action: 'ask' | 'copy') {
  const markdown = notesEditor.value?.selectedMarkdown()?.markdown
  if (!markdown) {
    return
  }
  if (action === 'copy') {
    void writeClipboard(markdown, t('viewer.note.copied'))
    return
  }
  toolbar.value = null
  void askAgent({ selection: markdown }, null)
}

/** The toolbar follows its selection as its surface scrolls or is resized. */
function repositionToolbar() {
  if (toolbar.value && !toolbarFrame) {
    toolbarFrame = requestAnimationFrame(() => {
      toolbarFrame = 0
      readToolbar()
    })
  }
}

// --- skills and asking the agent ---------------------------------------------------------------

/** The user-invocable skills, read when the copy becomes editable and as each block or slash
 *  menu opens; the latest read is the one shown. */
const skills = ref<Skill[]>([])
const skillsLoaded = ref(false)
let skillsSeq = 0

async function loadSkills() {
  const seq = ++skillsSeq
  try {
    const { skills: list } = await listSkills()
    if (seq === skillsSeq) {
      skills.value = list.filter((skill) => skill.user_invocable)
      skillsLoaded.value = true
    }
  } catch {
    // The menus keep the list last read; a skill that cannot be listed is not offered.
  }
}

const translateSkill = computed(() => skills.value.some((skill) => skill.name === 'translate'))

/** The slash menu's skills for an editor's text: null until the first read answers, and
 *  `translate` only where the text holds something it translates. */
function slashSkills(text: string): SlashSkill[] | null {
  if (!skillsLoaded.value) {
    return null
  }
  const translates = parseBlocks(text).some(translatable)
  return skills.value
    .filter((skill) => skill.name !== 'translate' || translates)
    .map((skill) => ({ name: skill.name, description: skill.description }))
}

/** The agent panel: the reader's view asks it (`ask`) to take a passage, a section or a
 *  command (docs/web.md § The agent panel). */
const chatPanel = ref<{
  ask: (request: AskRequest) => Promise<'sent' | 'focused' | 'kept' | 'full'>
  focus: () => void
} | null>(null)

const limits = computed(() => auth.me.value?.limits ?? null)

/** Writes an open editor back for an action that leaves the reader in the document, and gives
 *  where focus then goes: the first block the editor became, else `focusKey`. */
function commitOpenEditor(focusKey: string | null): string | null {
  const open = editing.value
  if (!open) {
    return focusKey
  }
  const count = draftBlockCount()
  commitEdit()
  return rowKeysIn(open.page, open.index, count)[0] ?? focusKey
}

/**
 * Asks the agent (docs/web.md § The agent panel, *Asked from the document*): the column opens,
 * an open editor is written back first, and a sending ask waits for both files' saves — one
 * that fails or meets a 409 leaves the ask in the composer unsent. Focus goes to the composer
 * when the ask waits there; otherwise it stays in the document, on `focusKey` or on the first
 * block an open editor became.
 */
async function askAgent(request: AskRequest, focusKey: string | null) {
  const focus = commitOpenEditor(focusKey)
  // On a phone an ask that waits in the composer shows the agent; one that sends at once leaves
  // the reader where they asked, the switch saying the agent is at work (docs/web.md § Result
  // viewer, *On a phone and a tablet*).
  if (phone.value) {
    agentKept.value = true
    if (!request.send) {
      await showPane('agent')
    }
  } else {
    openColumn('agent')
  }
  let next = request
  if (request.send && !(await flushSaves())) {
    next = { ...request, send: false }
  }
  await nextTick()
  const outcome = await chatPanel.value?.ask(next)
  if (outcome === 'full') {
    const n = limits.value?.sections_per_message ?? 0
    showNote(t('viewer.note.sectionsMax', { n }, n), false)
  }
  // A sending ask that did not go waits in the composer, where the reader has to see it — and
  // type: the composer's own focus came while the pane was inert.
  if (phone.value && request.send && outcome !== 'sent') {
    await showPane('agent')
    if (outcome === 'focused') {
      chatPanel.value?.focus()
    }
  }
  if (outcome !== 'focused' && focus !== null && documentShown.value) {
    focusBlock(focus)
  }
  return outcome
}

/** *Ask the agent* from a notes block's menu (docs/web.md § Notes, *The menu*): the unit's
 *  markdown as the selection; the notes take focus back when the composer did not take it. */
async function onNotesAsk(markdown: string, refocus: () => void) {
  if ((await askAgent({ selection: markdown }, null)) !== 'focused' && notesShown.value) {
    refocus()
  }
}

/** A skill picked from the slash menu, with the editor's text as the passage. */
function runSkill(name: string, text: string) {
  void askAgent({ selection: text, command: name, send: true }, null)
}

// --- excerpts --------------------------------------------------------------------------------

/**
 * *Quote in notes* (docs/web.md § Notes, *Excerpts*): the passage as an excerpt at the end of
 * the notes' Excerpts section, which is made when there is none — or, when it is there
 * already, that one shown instead. The notes open on it, washed; the reader stays in the
 * document. A block action: the viewer's undo takes it back.
 */
function quoteInNotes(text: string, at: BlockAt) {
  const passage = excerptPassage(text)
  if (passage === null) {
    return
  }
  const heading = sectionOf(outline.value, at)
  const excerpt = excerptMarkdown(passage, heading ? { text: heading.text, slug: heading.slug } : null, t('viewer.excerpt.beginning'))
  const appended = appendExcerpt(notes.value, passage, excerpt, `## ${t('viewer.excerpt.heading')}`)
  // On a phone the notes are another pane: the reader stays in the text, and the note says
  // where the excerpt went, with the way to it (docs/web.md § Result viewer, *On a phone and a
  // tablet*).
  if (appended.duplicate) {
    if (phone.value) {
      showNote(t('viewer.note.alreadyInNotes'), false, { at: appended.at, count: 2 })
      return
    }
    void revealNotes(appended.at, 2, false)
    showNote(t('viewer.note.alreadyInNotes'), false)
    return
  }
  applyNotes(appended.notes)
  if (phone.value) {
    notesNew.value = true
    showNote(t('viewer.note.addedToNotes'), true, { at: appended.at, count: 2 })
    return
  }
  void revealNotes(appended.at, 2, false)
}

/** An answer block's *Add to notes* (docs/web.md § The agent panel, *An answer is blocks*):
 *  at the end of the notes as blocks, the notes opened on it, washed. A block action. */
function addToNotes(text: string) {
  const appended = appendBlocks(notes.value, text)
  if (!appended) {
    return
  }
  applyNotes(appended.notes)
  // On a phone the reader stays with the agent; the switch says the notes have something new.
  if (phone.value) {
    notesNew.value = true
    return
  }
  void revealNotes(appended.at, appended.count, false)
}

/** Opens the notes on the blocks starting at `at`, washed once — and with `focus`, the caret
 *  at their start, so what the keyboard reached is read out. */
async function revealNotes(at: number, count: number, focus: boolean) {
  if (phone.value) {
    await showPane('notes')
    // Drawn before it is washed, so the wash is seen.
    await new Promise((done) => requestAnimationFrame(done))
  } else {
    openColumn('notes')
  }
  await nextTick()
  const index = blockIndexAt(notes.value, at)
  notesEditor.value?.wash(index, Math.max(1, count))
  if (focus) {
    notesEditor.value?.focusBlock(index)
  }
}

/** The excerpts the notes hold, matched against the document: the markers, and how each
 *  section link in the notes is drawn. Matched a beat after the last change to either. */
const excerptMatches = shallowRef<ExcerptMatch[]>([])
let excerptsTimer: ReturnType<typeof setTimeout> | undefined

function matchNow() {
  clearTimeout(excerptsTimer)
  excerptMatches.value = editable.value ? matchExcerpts(notes.value, pages.value, outline.value) : []
  notesEditor.value?.refreshLinks()
}

watch([notes, pages], () => {
  clearTimeout(excerptsTimer)
  excerptsTimer = setTimeout(matchNow, EXCERPTS_DEBOUNCE_MS)
})

/** The backlink markers, by the block each passage ends in. */
const markers = computed(() => excerptMarkers(excerptMatches.value))
const matchByLink = computed(() => new Map(excerptMatches.value.map((match) => [`${match.anchor}\u0000${passageText(match.passage)}`, match])))

/** Each marker's next excerpt: a block quoted by several leads to each in turn. */
const markerTurns = new Map<string, number>()

/** The marker writes an open editor back, then opens the notes on its excerpt; focus stays.
 *  It leads into the notes, not around the document, so it sets no way back. */
function onMarkerClick(key: string) {
  const list = markers.value.get(key)
  commitEdit()
  if (!list?.length) {
    return
  }
  const turn = markerTurns.get(key) ?? 0
  markerTurns.set(key, turn + 1)
  void revealNotes(list[turn % list.length]!.at, 2, false)
}

/** *See the excerpt in notes*, from the block menu. */
function revealExcerpt(key: string, focus: boolean) {
  const match = markers.value.get(key)?.[0]
  if (match) {
    void revealNotes(match.at, 2, focus)
  }
}

/** The link the document now shows what it located for: drawn pressed. */
let pressedLink: SectionLinkTarget | null = null
let pressTimer: ReturnType<typeof setTimeout> | undefined

function pressLink(target: SectionLinkTarget | null) {
  clearTimeout(pressTimer)
  pressedLink = target
  notesEditor.value?.refreshLinks()
  if (target) {
    pressTimer = setTimeout(() => pressLink(null), FLASH_MS + FADE_MS)
  }
}

/** How the notes draw their section links, and what a press on one does: read as the notes
 *  editor is built, so both read the viewer's state when they are called. */
const notesLinks = {
  state: (target: SectionLinkTarget): SectionLinkState => {
    const pressed = pressedLink
    if (pressed && pressed.label === target.label && pressed.anchor === target.anchor && pressed.passage === target.passage) {
      return 'pressed'
    }
    if (target.anchor === '') {
      return 'chip'
    }
    if (target.passage !== null) {
      const match = matchByLink.value.get(`${target.anchor}\u0000${passageText(target.passage)}`)
      if (match) {
        return match.found || match.heading ? 'chip' : 'text'
      }
    }
    // Only a block reference (`~` in its anchor) reads the passage keys.
    const keys = target.anchor.includes('~') ? placedKeys.value : undefined
    return linkResolves(pages.value, outline.value, target, placed.value, keys) ? 'chip' : 'text'
  },
  locate: (target: SectionLinkTarget) => void locateLink(target),
  rewrite: (markdown: string) => rewriteBlockLinks(markdown, blockLinkAnchor),
}

/**
 * The block anchor an address carries when it is this document's *Copy link to block* — the
 * app's own origin, the files page in any locale, this document — else null (docs/web.md
 * § Notes, *Quotes and section links*). The anchor as the address wrote it, still escaped;
 * empty for the top of the document.
 */
function blockLinkAnchor(address: string): string | null {
  let url: URL
  try {
    url = new URL(address)
  } catch {
    return null
  }
  if (url.origin !== window.location.origin || !/\/files\/?$/.test(url.pathname)) {
    return null
  }
  if (url.searchParams.get('document') !== String(props.documentId)) {
    return null
  }
  // Present but empty is an anchor too: a wordless block before the first heading, the top.
  const block = /[?&]block=([^&#]*)/.exec(url.search)
  return block ? block[1]! : null
}

/**
 * A section link in the notes, followed (docs/web.md § Notes, *Locate*): an excerpt's passage
 * is found by its text within the linked section, then anywhere, and its own text washed; a
 * passage no longer there leads to its heading, washed like a located heading; `#` is the top.
 * An open editor is written back first, a fold holding the target opens, and the jump sets the
 * way back.
 */
async function locateLink(target: SectionLinkTarget) {
  await toMarkdownView()
  commitEdit()
  await nextTick()
  if (target.anchor.includes('~')) {
    // A block reference: revealed as opening its address does.
    await revealAnchor(target.anchor, () => pressLink(target))
    return
  }
  const heading = target.anchor === '' ? null : findHeading(outline.value, target.label, target.anchor)
  const found = target.passage === null ? null : locatePassage(pages.value, target.passage, heading)
  const box = scroller.value
  if (!box || (!found && !heading && target.anchor !== '')) {
    return
  }
  await jump(async () => {
    pressLink(target)
    if (found && target.passage !== null) {
      const start = placedIndex.value.get(blockKey(found.start))
      const end = placedIndex.value.get(blockKey(found.end))
      if (start !== undefined && end !== undefined) {
        openFoldsOver(Array.from({ length: end - start + 1 }, (_, offset) => start + offset))
      }
      await nextTick()
      const range = passageRange(found, target.passage)
      const element = box.querySelector(`[data-block="${blockKey(found.start)}"]`)
      const rect = range?.getBoundingClientRect() ?? element?.getBoundingClientRect()
      if (rect) {
        scrollNearTop(box, rect)
      }
      if (!range || !highlightPassage(range)) {
        flashBlock(blockKey(found.start))
      }
    } else if (heading) {
      await showHeading(heading, true)
    } else {
      box.scrollTop = 0
    }
  })
}

/** The Markdown tab shown and drawn before a jump into it, after the tab's own watcher has put
 *  the reader's old place back. */
async function toMarkdownView() {
  if (tab.value !== 'markdown') {
    tab.value = 'markdown'
    await nextTick()
    await new Promise((done) => requestAnimationFrame(done))
  }
}

/** A jump within the text: from another pane on a phone, the text shown first; the way back set
 *  before `go` moves the pane and armed once it has landed. */
async function jump(go: () => Promise<void>) {
  const from = await toText()
  setWayBack()
  await go()
  paneWayBack(from)
  armWayBack()
}

/** A block reference followed — revealed as opening its address does, `before` run as the jump
 *  starts; a block the document no longer has leads nowhere. */
async function revealAnchor(anchor: string, before?: () => void) {
  const at = resolveAnchor(pages.value, readBlockAnchor(anchor), outline.value)
  if (!at || !placedIndex.value.has(blockKey(at))) {
    return
  }
  await jump(async () => {
    before?.()
    await revealBlock(at)
  })
}

/** The pane scrolled so that `rect` stands just below its top. */
function scrollNearTop(box: HTMLElement, rect: DOMRect) {
  box.scrollTop += rect.top - box.getBoundingClientRect().top - LOCATE_MARGIN_PX
}

/** The located passage in the rendered blocks: the text walk find makes, each formula read as
 *  its TeX, matched as the matcher matched it (`findPassage`). */
function passageRange(found: { start: BlockAt; end: BlockAt }, passage: string): Range | null {
  const box = scroller.value
  const start = placedIndex.value.get(blockKey(found.start))
  const end = placedIndex.value.get(blockKey(found.end))
  if (!box || start === undefined || end === undefined) {
    return null
  }
  const parts: { node: Node; atom: boolean; text: string }[] = []
  const walk = (node: Node) => {
    if (node.nodeType === Node.TEXT_NODE) {
      parts.push({ node, atom: false, text: node.textContent ?? '' })
      return
    }
    if (!(node instanceof HTMLElement) || node.matches('[data-chrome], .figure-frame, [hidden]')) {
      return
    }
    if (node.matches('.md-inline-math')) {
      parts.push({ node, atom: true, text: (node.dataset.tex ?? '').replace(/^\$|\$$/g, '') })
    } else if (node.matches('.md-math-block')) {
      parts.push({ node, atom: true, text: (node.dataset.md ?? '').replace(/^\$\$|\$\$$/g, '') })
    } else {
      node.childNodes.forEach(walk)
    }
  }
  for (let index = start; index <= end; index += 1) {
    const element = box.querySelector(`[data-block="${blockKey(placed.value[index]!)}"]`)
    if (element) {
      walk(element)
    }
  }
  const hit = findPassage(
    parts.map((part) => part.text),
    passageText(passage),
  )
  if (!hit) {
    return null
  }
  const from = parts[hit.start.part]!
  const to = parts[hit.end.part]!
  const range = document.createRange()
  if (from.atom) {
    range.setStartBefore(from.node)
  } else {
    range.setStart(from.node, hit.start.offset)
  }
  if (to.atom) {
    range.setEndAfter(to.node)
  } else {
    range.setEnd(to.node, hit.end.offset)
  }
  return range
}

/** The passage washed through the CSS Custom Highlight API, never by rewriting the DOM; false
 *  where the browser has no such API. */
const locateFading = ref(false)
let locateTimer: ReturnType<typeof setTimeout> | undefined

function highlightPassage(range: Range): boolean {
  if (typeof Highlight === 'undefined' || !('highlights' in CSS)) {
    return false
  }
  clearTimeout(locateTimer)
  locateFading.value = false
  CSS.highlights.set('sightread-locate', new Highlight(range))
  locateTimer = setTimeout(() => {
    locateFading.value = true
    locateTimer = setTimeout(() => {
      CSS.highlights.delete('sightread-locate')
      locateFading.value = false
    }, FADE_MS)
  }, FLASH_MS)
  return true
}

// --- the agent panel's view of the document ---------------------------------------

/** The document as rendered, with its outline and its blocks in reading order, read when
 *  the panel needs it rather than handed over whole. */
function documentIndex(): DocumentIndex {
  return { pages: pages.value, outline: outline.value, placed: placed.value }
}

/** The document's current selection as text, for the agent — null when there is none or
 *  it lies outside the document pane. Read off a clone of the range, so each formula goes
 *  as its TeX rather than as KaTeX's glyphs (`selectionText`). */
function documentSelection(): string | null {
  // A passage left selected behind another pane is never sent unseen.
  if (!documentShown.value) {
    return null
  }
  const selection = window.getSelection()
  const box = scroller.value
  if (!selection || selection.isCollapsed || !box || selection.rangeCount === 0) {
    return null
  }
  const range = selection.getRangeAt(0)
  if (!box.contains(range.commonAncestorContainer)) {
    return null
  }
  const text = selectionText(range.cloneContents().childNodes)
  return text || null
}

/** The heading of the section in view: the last one drawn above a third of the way down the
 *  pane, where a reader's eye is. Null above the first heading. Read off the heading blocks in
 *  one query, once a scroll frame; a key the outline does not have yet — the DOM a render behind
 *  an edit — names no heading. */
function currentSection(): { page: number; index: number } | null {
  const box = scroller.value
  if (!box || tab.value !== 'markdown') {
    return null
  }
  const line = box.getBoundingClientRect().top + box.clientHeight / 3
  let found: string | undefined
  for (const element of box.querySelectorAll<HTMLElement>('.block[data-kind="h2"], .block[data-kind="h3"]')) {
    // A folded heading, or one an open editor holds, is hidden and has no box.
    if (!element.getClientRects().length) {
      continue
    }
    if (element.getBoundingClientRect().top > line) {
      break
    }
    found = element.dataset.block
  }
  const entry = found === undefined ? undefined : headingAt.value.get(found)
  return entry ? { page: entry.page, index: entry.index } : null
}

/** The block a section link just led to, by `page-index`, washed for a moment; then the one
 *  whose wash is fading. */
const flashed = ref<string | null>(null)
const fading = ref<string | null>(null)
let flashTimer: ReturnType<typeof setTimeout> | null = null

function flashBlock(key: string) {
  if (flashTimer !== null) {
    clearTimeout(flashTimer)
  }
  fading.value = null
  flashed.value = key
  flashTimer = setTimeout(() => {
    fading.value = flashed.value
    flashed.value = null
    flashTimer = setTimeout(() => {
      fading.value = null
      flashTimer = null
    }, FADE_MS)
  }, FLASH_MS)
}

/**
 * Takes the reader to a heading: an open editor holding it is written back first — and the
 * heading found again, since that can move it — a fold holding it opens, and it lands near
 * the pane's top. Washed when a link led there; not when the reader picked it by name.
 */
async function showHeading(entry: OutlineEntry, wash: boolean) {
  let heading: OutlineEntry | null = entry
  const open = editing.value
  if (open && open.page === entry.page && entry.index >= open.index && entry.index < open.index + span.value) {
    commitEdit()
    await nextTick()
    heading = findHeading(outline.value, entry.plain, entry.slug)
  }
  const at = heading ? placedIndex.value.get(blockKey(heading)) : undefined
  if (!heading || at === undefined) {
    return
  }
  openFoldsOver([at])
  await nextTick()
  const box = scroller.value
  const element = box?.querySelector(`[data-block="${blockKey(heading)}"]`)
  if (!box || !element) {
    return
  }
  scrollNearTop(box, element.getBoundingClientRect())
  if (wash) {
    flashBlock(blockKey(heading))
  }
}

/**
 * An answer's section link, followed (docs/web.md § The agent panel, *Section links*): the
 * heading scrolled near the pane's top and washed for a moment, and the way back set. An
 * answer's block link — a figure it used (*Links*) — reveals its block as opening its
 * address does.
 */
async function locateSection(target: { label: string; anchor: string }) {
  await toMarkdownView()
  if (target.anchor.includes('~')) {
    await revealAnchor(target.anchor)
    return
  }
  const heading = findHeading(outline.value, target.label, target.anchor)
  if (!heading) {
    return
  }
  await jump(() => showHeading(heading, true))
}

// --- the way back --------------------------------------------------------------------------

/** Where the reader was before the last jump: the block at the pane's top and how far into it,
 *  found again by its source — the jump may have opened a fold above it. `key` is empty for a
 *  place given as a scroll offset alone. */
const wayBack = ref<{
  key: string
  src: string
  offset: number
  label: string
  /** On a phone, a jump from another pane leads back to that pane, not to a place in the text;
   *  `landing` is where the jump left the text, which the pill stays near. */
  pane?: 'notes' | 'agent'
  landing?: number
} | null>(null)
/** Set a frame after the jump's own scroll, so that scroll does not count as the reader's. */
let wayBackArmed = false

function setWayBack() {
  const box = scroller.value
  if (!box) {
    return
  }
  wayBackArmed = false
  const section = currentSection()
  const entry = section ? headingAt.value.get(blockKey(section)) : undefined
  const label = entry ? t('viewer.back.heading', { heading: entry.plain }) : t('viewer.back.top')
  const top = box.getBoundingClientRect().top
  const list = rows.value
  // The first row whose bottom is below the pane's top.
  let low = 0
  let high = list.length - 1
  let found = -1
  while (low <= high) {
    const middle = (low + high) >> 1
    const rect = box.querySelector(`[data-block="${list[middle]!.key}"]`)?.getBoundingClientRect()
    if (rect && rect.bottom > top) {
      found = middle
      high = middle - 1
    } else {
      low = middle + 1
    }
  }
  const row = found === -1 ? null : list[found]!
  const rect = row ? box.querySelector(`[data-block="${row.key}"]`)?.getBoundingClientRect() : undefined
  wayBack.value =
    row && rect
      ? { key: row.key, src: placed.value[row.first]!.block.src, offset: top - rect.top, label }
      : { key: '', src: '', offset: box.scrollTop, label }
}

function armWayBack() {
  requestAnimationFrame(() => requestAnimationFrame(() => (wayBackArmed = true)))
}

/** The block the way back names, found again: by its key where its source still matches, else
 *  the nearest block with that source. */
function wayBackKey(back: { key: string; src: string }): string | null {
  if (!back.key) {
    return null
  }
  const at = placedIndex.value.get(back.key)
  if (at !== undefined && placed.value[at]?.block.src === back.src) {
    return back.key
  }
  let best: string | null = null
  let distance = Number.POSITIVE_INFINITY
  placed.value.forEach((entry, index) => {
    if (entry.block.src === back.src && Math.abs(index - (at ?? 0)) < distance) {
      distance = Math.abs(index - (at ?? 0))
      best = blockKey(entry)
    }
  })
  return best
}

/** The scroll position that restores the way back, or null when its block is gone. */
function wayBackTop(back: { key: string; src: string; offset: number }): number | null {
  const box = scroller.value
  if (!box) {
    return null
  }
  if (!back.key) {
    return back.offset
  }
  const key = wayBackKey(back)
  const element = key ? box.querySelector(`[data-block="${key}"]`) : null
  if (!element) {
    return null
  }
  return box.scrollTop + element.getBoundingClientRect().top - box.getBoundingClientRect().top + back.offset
}

/** The pill, or ⌘[: back to where the jump started, focus on the block there. */
async function goBack() {
  const back = wayBack.value
  const box = scroller.value
  wayBack.value = null
  if (!back || !box) {
    return
  }
  // Off the phone — the window widened since — the pane is a card, opened or brought forward.
  if (back.pane) {
    if (phone.value) {
      void showPane(back.pane)
    } else {
      openColumn(back.pane)
    }
    return
  }
  // ⌘[ pressed on Notes or Agent: the text shows first, so the reader sees where it lands.
  await toText()
  const key = wayBackKey(back)
  const at = key ? placedIndex.value.get(key) : undefined
  if (at !== undefined) {
    openFoldsOver([at])
    await nextTick()
  }
  const top = wayBackTop(back)
  if (top !== null) {
    box.scrollTop = top
  }
  const focusKey = key ?? rows.value[0]?.key
  if (focusKey) {
    scroller.value?.querySelector<HTMLElement>(`[data-block="${focusKey}"]`)?.focus({ preventScroll: true })
  }
}

/** The pill hides once the reader has scrolled back near that place themselves. */
function checkWayBack() {
  const back = wayBack.value
  const box = scroller.value
  if (!back || !wayBackArmed || !box) {
    return
  }
  // A way back to another pane goes once the reader has read on from where the link led.
  if (back.pane) {
    if (Math.abs(box.scrollTop - (back.landing ?? 0)) > box.clientHeight) {
      wayBack.value = null
    }
    return
  }
  const top = wayBackTop(back)
  if (top !== null && Math.abs(box.scrollTop - top) < box.clientHeight / 3) {
    wayBack.value = null
  }
}

// --- the outline ---------------------------------------------------------------------------

const paneHeight = ref(0)
/** The room left of the column: what the outline needs beside a heading's own controls. Null
 *  until a page is laid out, so neither the ticks nor the header's button shows before the
 *  test that picks one can be taken. */
const gutter = ref<number | null>(null)
const paneFoot = ref<{ root: HTMLElement | null } | null>(null)
/** A phone's status note over Notes or Agent. */
const noteFoot = ref<{ root: HTMLElement | null } | null>(null)
/** How far up from the pane's foot its pieces reach: their height and what they stand on,
 *  which is less under the hint bar (`PaneFoot`); 0 with none. */
const footReach = ref(0)
/** The current section, by outline index. */
const currentHeading = ref<number | null>(null)
let paneObserver: ResizeObserver | null = null
let footObserver: ResizeObserver | null = null

function measureGutter() {
  const pane = paneEl.value
  const page = scroller.value?.querySelector('.page')
  gutter.value = pane && page ? page.getBoundingClientRect().left - pane.getBoundingClientRect().left : null
}

watch(paneEl, (pane) => {
  paneObserver?.disconnect()
  paneObserver = null
  if (pane) {
    paneObserver = new ResizeObserver(() => {
      paneHeight.value = pane.clientHeight
      measureGutter()
      repositionToolbar()
    })
    paneObserver.observe(pane)
  }
})

function measureFoot() {
  const root = paneFoot.value?.root
  if (!root?.offsetHeight) {
    footReach.value = 0
    return
  }
  const stands = Number.parseFloat(getComputedStyle(root).bottom)
  footReach.value = root.offsetHeight + (Number.isNaN(stands) ? OUTLINE_INSET_PX : stands)
}

watch(
  () => paneFoot.value?.root ?? null,
  (root) => {
    footObserver?.disconnect()
    footObserver = null
    if (root) {
      footObserver = new ResizeObserver(measureFoot)
      footObserver.observe(root)
    }
  },
)
// The hint bar stands lower than the other pieces: its coming or going moves the foot even
// where its size does not change.
watch(showHint, measureFoot, { flush: 'post' })

watch(pages, () => {
  void nextTick(() => {
    measureGutter()
    readCurrent()
  })
})
// A step of Body margins chosen in Settings over an open viewer moves the column, not the
// pane: the outline moves between the gutter and the header with it.
watch(paperMargin, measureGutter, { flush: 'post' })

/** The ticks where they fit, the header's *Outline* button where they do not — never both. */
const outlineAt = computed(() =>
  tab.value === 'markdown'
    ? outlinePlace(outline.value.length, gutter.value, editable.value ? OUTLINE_GUTTER_EDITABLE_PX : OUTLINE_GUTTER_READ_ONLY_PX)
    : null,
)
const showOutline = computed(() => outlineAt.value === 'ticks')
const showOutlineButton = computed(() => outlineAt.value === 'button')

/** The ticks run down to where the pieces at the pane's foot begin, never under them. */
const outlineRoom = computed(() => {
  const bottom = paneHeight.value - (footReach.value ? footReach.value + 8 : OUTLINE_INSET_PX)
  return { top: OUTLINE_INSET_PX, height: Math.max(0, bottom - OUTLINE_INSET_PX) }
})
/** The panel opens at the pane's top, which is the cards' top, and ends at most where they
 *  end: their bottom margin above the pane's foot. */
const outlinePanelHeight = computed(() => Math.max(0, paneHeight.value - CARD_GAP))

function readCurrent() {
  const section = currentSection()
  currentHeading.value = section ? outline.value.findIndex((entry) => entry.page === section.page && entry.index === section.index) : null
}

/** An outline row: a jump, not washed — the reader picked it by name. */
async function jumpToHeading(index: number) {
  const entry = outline.value[index]
  if (!entry) {
    return
  }
  await jump(() => showHeading(entry, false))
}

/** An outline row's ask. An open editor is written back first — Safari gives a pressed button
 *  no focus, so one can still be open — and the heading found again where it then stands, so
 *  the section is read as the reader sees it; a heading the draft took away asks nothing. */
function askAboutHeading(index: number, translate: boolean) {
  const entry = outline.value[index]
  if (!entry) {
    return
  }
  const at = afterCommit(entry)
  const focus = commitOpenEditor(null)
  const heading = outline.value.find((row) => row.page === at.page && row.index === at.index)
  if (heading) {
    const section = { heading: heading.text, text: sectionSource(pages.value, heading.page, heading.index) }
    void askAgent(translate ? { section, command: 'translate', send: true } : { section }, focus)
  } else if (focus !== null) {
    void nextTick(() => focusBlock(focus))
  }
}

let scrollFrame = 0

/** The pane scrolled: the current section, the toolbar's place and the way back are read again,
 *  once a frame. */
function onDocumentScroll() {
  repositionToolbar()
  if (scrollFrame) {
    return
  }
  scrollFrame = requestAnimationFrame(() => {
    scrollFrame = 0
    readCurrent()
    checkWayBack()
  })
}

// --- a block link ---------------------------------------------------------------------------

/**
 * `/files?document=…&block=…`, followed once the copy can be edited — a running parse is
 * followed until it can be: the block near the pane's top, washed, a fold holding it opened,
 * and the way back set to the top of the document (docs/web.md § Files).
 */
let linkFollowed = false

watch(
  editable,
  async (now) => {
    if (!now || linkFollowed || !props.initialBlock) {
      return
    }
    linkFollowed = true
    const at = resolveAnchor(pages.value, props.initialBlock, outline.value)
    if (!at || !placedIndex.value.has(blockKey(at))) {
      return
    }
    wayBackArmed = false
    wayBack.value = { key: '', src: '', offset: 0, label: t('viewer.back.top') }
    await revealBlock(at)
    armWayBack()
  },
  { immediate: true },
)

/** A linked block shown: the fold holding it opened, the pane scrolled to put it near the top,
 *  the block washed (docs/web.md § Files, *A block can be linked to*). */
async function revealBlock(at: BlockAt) {
  const index = placedIndex.value.get(blockKey(at))
  if (index === undefined) {
    return
  }
  openFoldsOver([index])
  await nextTick()
  const box = scroller.value
  const element = box?.querySelector(`[data-block="${blockKey(at)}"]`)
  if (box && element) {
    scrollNearTop(box, element.getBoundingClientRect())
    flashBlock(blockKey(at))
  }
}

// --- following the shown document ------------------------------------------------------------

/**
 * Whenever the shown document changes — a block action, an edit, an undo, the agent's edit —
 * the folds, remembered and shown alike, follow their headings, a fold an edit landed in
 * opens, and the block selection follows its blocks (docs/web.md § Result viewer, *A fold
 * follows its heading through an edit*). Synchronous, so nothing reads the new document with
 * the old folds. Slugs the document no longer has are forgotten once its copy has loaded: a copy
 * is the whole document, never a partial result.
 */
let shown: { placed: PlacedBlock[]; outline: OutlineEntry[]; editable: boolean } | null = null

watch(
  [placed, outline],
  ([nextPlaced, nextOutline]) => {
    const before = shown
    shown = { placed: nextPlaced, outline: nextOutline, editable: editable.value }
    if (before && before.editable === editable.value) {
      collapsed.value = followFolds(before.placed, before.outline, nextPlaced, nextOutline, collapsed.value)
      keepFolds(followFolds(before.placed, before.outline, nextPlaced, nextOutline, rememberedFolds))
      // A partial result growing page by page is not an edit: only the copy's changes open.
      if (editable.value) {
        openFoldsOver(changedBlocks(before.placed, nextPlaced))
      }
      followSelection(before.placed, nextPlaced)
    }
    if (editable.value) {
      const slugs = new Set(nextOutline.map((entry) => entry.slug))
      if ([...collapsed.value].some((slug) => !slugs.has(slug))) {
        collapsed.value = new Set([...collapsed.value].filter((slug) => slugs.has(slug)))
      }
      keepFolds(new Set([...rememberedFolds].filter((slug) => slugs.has(slug))))
    }
  },
  { flush: 'sync', immediate: true },
)

// --- the layout: phone, tablet, desktop --------------------------------------------------------

/** The window's layout (docs/web.md § Result viewer, *On a phone and a tablet*): read at once —
 *  Files renders on the client, so the first paint is already the right one — and again as the
 *  window changes size. */
function readLayout(): ViewerLayout {
  return viewerLayout({ width: window.innerWidth, height: window.innerHeight }, window.matchMedia('(pointer: coarse)').matches)
}

const layout = ref<ViewerLayout>(readLayout())
const phone = computed(() => layout.value === 'phone')
/** The pane a phone shows. Not remembered: a phone opens on the text. */
const pane = ref<Pane>('document')
/** The agent was mounted on a phone: it stays mounted — its draft, its attachments — until the
 *  viewer closes or its card's close button closes it, whatever the layout does meanwhile. */
const agentKept = ref(false)
/** On a tablet, the card in front where both are open: the one opened or worked in last, so a
 *  rotation from the desktop keeps the card being typed in. */
const front = ref<Column>('agent')
/** What the phone's switch marks: a turn running, an answer or a failure not yet seen, notes
 *  added from another pane. */
const agentRunning = ref(false)
const agentNew = ref(false)
const notesNew = ref(false)
const uid = useId()

const cardsShown = computed(() => shownCards(layout.value, { notes: notesOpen.value, agent: agentOpen.value }, front.value))
/** The notes are mounted with the editable copy on a phone, where they are a pane; the agent the
 *  first time it is shown or asked, then kept — not because a wider screen left its card open. */
const notesMounted = computed(() => editable.value && (notesOpen.value || phone.value))
const agentMounted = computed(() => editable.value && ((agentOpen.value && !phone.value) || agentKept.value))
/** What shows: a phone's one pane; elsewhere the document, and each card shown beside it. */
const documentShown = computed(() => !phone.value || pane.value === 'document')
const notesShown = computed(() => (phone.value ? pane.value === 'notes' : cardsShown.value.notes))
const agentShown = computed(() => (phone.value ? pane.value === 'agent' : cardsShown.value.agent))

/** The phone's switch: the text always, the notes and the agent wherever the document can
 *  become editable — drawn from the first paint, disabled until it is. Not on the original. */
const paneTabs = computed(() => {
  if (!phone.value || tab.value !== 'markdown' || props.documentId === null) {
    return []
  }
  return [
    { key: 'document' as const, label: t('viewer.panes.text'), name: t('viewer.panes.text'), disabled: false, mark: false },
    {
      key: 'notes' as const,
      label: t('viewer.panes.notes'),
      name: notesNew.value ? t('viewer.panes.notesNew') : t('viewer.panes.notes'),
      disabled: !editable.value,
      mark: notesNew.value,
    },
    {
      key: 'agent' as const,
      label: t('viewer.panes.agent'),
      name: agentRunning.value
        ? t('viewer.panes.agentRunning')
        : agentNew.value
          ? t('viewer.panes.agentNew')
          : t('viewer.panes.agent'),
      disabled: !editable.value,
      mark: agentNew.value,
    },
  ]
})

/** A card opened beside the document — in front of the other, on a tablet. */
function openColumn(column: Column) {
  if (column === 'notes') {
    notesOpen.value = true
  } else {
    agentOpen.value = true
  }
  front.value = column
}

/** The header's Notes and Agent toggles: a card shown closes, any other opens in front. */
function toggleColumn(column: Column) {
  if (!cardsShown.value[column]) {
    openColumn(column)
  } else if (column === 'notes') {
    notesOpen.value = false
  } else {
    closeAgent()
  }
}

/** The agent card's close: the panel goes, and with it what a phone kept. */
function closeAgent() {
  agentOpen.value = false
  agentKept.value = false
}

/** The notes went out of sight: a toolbar over them has nothing to stand over. */
watch(notesShown, (open) => {
  if (!open && toolbar.value?.where === 'notes') {
    toolbar.value = null
  }
})

// A card closed shows the one behind it; a card opened is in front.
watch(notesOpen, (open) => (front.value = open ? 'notes' : 'agent'))
watch(agentOpen, (open) => (front.value = open ? 'agent' : 'notes'))

/**
 * Shows a phone's pane. Leaving the text takes its selection and toolbar with it, so nothing
 * reads a passage the reader can no longer see; the agent is mounted as it is first shown, and
 * a pane shown has nothing unseen any more.
 */
async function showPane(next: Pane) {
  // What the switch marked is seen — also on a pane a rotation had already put the reader on.
  markSeen(next)
  if (next === pane.value) {
    return
  }
  const box = scroller.value
  const selection = window.getSelection()
  if (pane.value === 'document' && box && selection?.rangeCount && box.contains(selection.anchorNode)) {
    selection.removeAllRanges()
  }
  toolbar.value = null
  const leaving = document.activeElement
  pane.value = next
  await nextTick()
  // Focus left in the pane now hidden — or on a control that went with the switch, the pill or
  // the note's View — goes to the switch, which raises no keyboard; a jump that lands on a
  // block moves it on from there.
  if (leaving instanceof HTMLElement && leaving !== document.body && (!leaving.isConnected || leaving.closest('[inert]'))) {
    document.getElementById(`${uid}-tab-${next}`)?.focus({ preventScroll: true })
  }
}

/** A phone's pane shown: what the switch marked on it is seen, and an agent shown is kept
 *  mounted. */
function markSeen(next: Pane) {
  if (next === 'agent') {
    agentKept.value = true
    agentNew.value = false
  } else if (next === 'notes') {
    notesNew.value = false
  }
}

/** A segment pressed: a switch made with the control ends a way back to another pane. */
function pickPane(next: Pane) {
  if (wayBack.value?.pane) {
    wayBack.value = null
  }
  void showPane(next)
}

/** ← and → move along the switch, as a tab list's keys do. */
function onPaneTabKey(event: KeyboardEvent) {
  if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') {
    return
  }
  event.preventDefault()
  const tabs = paneTabs.value.filter((entry) => !entry.disabled)
  const at = tabs.findIndex((entry) => entry.key === pane.value)
  const next = tabs[(at + (event.key === 'ArrowRight' ? 1 : -1) + tabs.length) % tabs.length]
  if (next) {
    pickPane(next.key)
    void nextTick(() => document.getElementById(`${uid}-tab-${next.key}`)?.focus())
  }
}

/** On a phone, a jump to the text from another pane: the text shown and drawn, so the wash that
 *  follows is seen, and the pane the reader came from — the way back. */
async function toText(): Promise<'notes' | 'agent' | null> {
  if (!phone.value || pane.value === 'document') {
    return null
  }
  const from = pane.value
  await showPane('document')
  await new Promise((done) => requestAnimationFrame(done))
  return from
}

/** The way back to the pane a jump came from, offered once the jump has landed. */
function paneWayBack(from: 'notes' | 'agent' | null) {
  if (from) {
    wayBack.value = { key: '', src: '', offset: 0, label: t(`viewer.back.${from}`), pane: from, landing: scroller.value?.scrollTop ?? 0 }
  }
}

/** The back button and Escape: on a phone's other pane, back to the text; else the viewer
 *  closes. */
function onBack() {
  if (phone.value && pane.value !== 'document' && tab.value === 'markdown') {
    void showPane('document')
    return
  }
  emit('close')
}

/**
 * The layout changed under an open viewer — a rotation, a Split View resize. Leaving the phone,
 * the pane that showed opens as its card, and a kept agent stays mounted behind; entering it,
 * the pane holding focus shows, else the text.
 */
watch(layout, (now, before) => {
  if (before === 'phone' && now !== 'phone') {
    if (pane.value !== 'document') {
      openColumn(pane.value)
    }
    pane.value = 'document'
  } else if (now === 'phone' && before !== 'phone') {
    const active = document.activeElement
    const card = active instanceof Element ? active.closest('aside.card') : null
    // An agent open on the wider screen stays mounted, its draft with it.
    if (agentOpen.value) {
      agentKept.value = true
    }
    pane.value = card?.classList.contains('notes') ? 'notes' : card?.classList.contains('agent') ? 'agent' : 'document'
    markSeen(pane.value)
  }
  toolbar.value = null
  void nextTick(measureGutter)
})

function onWindowResize() {
  layout.value = readLayout()
}

// The switch's marks: an answer — or a failure — that ended while the agent was not shown; and
// no turn running once the panel is gone.
watch(agentRunning, (now, before) => {
  if (before && !now && phone.value && pane.value !== 'agent') {
    agentNew.value = true
  }
})
watch(agentMounted, (mounted) => {
  if (!mounted) {
    agentRunning.value = false
  }
})

// --- column widths -----------------------------------------------------------------------

const columnsBox = ref<HTMLElement | null>(null)
/** The width the document and its columns share, kept current so the columns are clamped
 *  again when the window narrows or the other column opens — not only while dragging. */
const columnsWidth = ref(Number.POSITIVE_INFINITY)
/** The cards' widths as drawn: the widths the reader chose, as far as the window allows. */
const columnWidth = {
  notes: ref<number>(chosenWidth.notes),
  agent: ref<number>(chosenWidth.agent),
}
const notesToggle = ref<ComponentPublicInstance | null>(null)
const agentToggle = ref<ComponentPublicInstance | null>(null)
let columnsObserver: ResizeObserver | null = null

watch(columnsBox, (box) => {
  columnsObserver?.disconnect()
  columnsObserver = null
  if (box) {
    columnsObserver = new ResizeObserver(() => {
      columnsWidth.value = box.clientWidth
    })
    columnsObserver.observe(box)
  }
})

/** The widest a column may be right now: its own cap, and whatever leaves the document
 *  pane its minimum beside the other column. */
function columnMax(column: Column): number {
  const other = column === 'notes' ? 'agent' : 'notes'
  const otherOpen = cardsShown.value[other]
  const total = columnsWidth.value
  // Each card shown takes its inset from the window's edge and its grip's gap beside it.
  const gaps = ((cardsShown.value.notes ? 2 : 0) + (cardsShown.value.agent ? 2 : 0)) * CARD_GAP
  const room = total - PANE_MIN_WIDTH - gaps - (otherOpen ? columnWidth[other].value : 0)
  return Math.max(COLUMN_WIDTHS[column].min, Math.min(COLUMN_WIDTHS[column].max, room))
}

function setColumnWidth(column: Column, width: number) {
  columnWidth[column].value = Math.round(Math.min(columnMax(column), Math.max(COLUMN_WIDTHS[column].min, width)))
}

/** The grip on each card's inner edge: the notes card is left of its grip and the agent card
 *  right of its own, so a drag away from the document widens either. A card released hidden
 *  closes as its close button closes it: the toggle takes the focus (`closeColumn`). Hiding a
 *  card drops its focus to the page, where the next Escape would close the viewer, so the grip
 *  gives it back as the card returns. */
function columnGrip(column: Column, side: 'left' | 'right') {
  return useColumnGrip({
    column,
    side,
    width: columnWidth[column],
    setWidth: (value) => setColumnWidth(column, value),
    choose: (value) => chooseWidth(column, value),
    card: () => columnsBox.value?.querySelector<HTMLElement>(`aside.${column}`) ?? null,
    close: () => void closeColumn(column),
  })
}

const grips = { notes: columnGrip('notes', 'left'), agent: columnGrip('agent', 'right') }

/** Clamped from the chosen width, never from the width the window last allowed: a card the
 *  window narrowed grows back as it widens, and a step picked in Settings shows at once. The
 *  card being dragged follows the pointer instead. */
watch([columnsWidth, cardsShown, () => chosenWidth.notes, () => chosenWidth.agent], () => {
  for (const column of ['notes', 'agent'] as const) {
    if (!grips[column].dragging.value) {
      setColumnWidth(column, chosenWidth[column])
    }
  }
})

/** The grip goes with its card: focus that went with them moves to the header's toggle for
 *  that card, not to the page, where the next Escape would close the viewer. */
async function closeColumn(column: Column) {
  if (column === 'notes') {
    notesOpen.value = false
  } else {
    closeAgent()
  }
  await nextTick()
  if (!document.activeElement || document.activeElement === document.body) {
    const toggle = (column === 'notes' ? notesToggle : agentToggle).value?.$el
    if (toggle instanceof HTMLElement) {
      toggle.focus()
    }
  }
}

// --- find in document ------------------------------------------------------

/** The document's scroll region. A plain ref to the DOM: nothing renders from it. */
const scroller = ref<HTMLElement | null>(null)
const findOpen = ref(false)
const find = ref<{ focus: () => void } | null>(null)

async function openFind() {
  if (phone.value) {
    await showPane('document')
  }
  findOpen.value = true
  await nextTick()
  find.value?.focus()
}

/**
 * Ctrl/Cmd+F, taken from the browser while this dialog is open. The document is a scroll
 * region inside an overlay, and the native find bar cannot usefully reach into it — it
 * matches text the reader cannot see and scrolls the page behind the dialog. Only on the
 * Markdown view: the PDF viewer reads ⌘F for its own find, and its zoom keys, itself
 * (docs/pdf-viewer.md § Stage 2: find and the jump to the original).
 *
 * And ⌘[ (Ctrl+[ elsewhere), the way back — taken for as long as the Markdown view shows, pill
 * or not: on Apple platforms it is the browser's Back, and a reader who has learned the key
 * must not be thrown off the document by pressing it once too often. On the Original view it
 * is taken only while a jump's pill shows there.
 */
function onDocumentKey(event: KeyboardEvent) {
  const shown = tab.value === 'markdown' ? scroller.value : originalPlace.value ? originalView.value : null
  // Not while a dialog is open over the viewer — the settings dialog a conversation's
  // context card opens keeps the viewer mounted underneath. Find would then move focus into
  // the hidden document, and ⌘[ would be swallowed instead of reaching the dialog.
  const dialogs = document.querySelectorAll('[aria-modal="true"]')
  if (!shown || dialogs[dialogs.length - 1] !== shown.closest('[aria-modal="true"]')) {
    return
  }
  if (tab.value === 'original') {
    if (matches(event, 'mod+[')) {
      event.preventDefault()
      void backFromOriginal()
    }
    return
  }
  if (event.key === 'f' && (event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey) {
    event.preventDefault()
    void openFind()
  } else if (matches(event, 'mod+[')) {
    event.preventDefault()
    if (wayBack.value) {
      void goBack()
    }
  }
}

/** Where the reader was when they left for the original: the document is remounted on the
 *  way back and would otherwise open at the top. */
let documentScroll = 0

// --- the Original view's PDF ---------------------------------------------------

/** The PDF viewer (docs/pdf-viewer.md § Stage 1: the Canvas 2D viewer): what the header's
 *  zoom controls ask of it, and what it last said of itself — null until it first does, and
 *  again once the Original view has gone. */
const pdf = ref<{
  zoomIn(): void
  zoomOut(): void
  zoomTo(target: ZoomTarget): void
  openFind(): void
  closeFind(): void
} | null>(null)
const pdfState = ref<PdfViewerState | null>(null)
/** The PDF viewer's own find bar is open (docs/pdf-viewer.md § Stage 2: find and the jump to
 *  the original, *Find*). */
const pdfFinding = ref(false)
/** Where the reader was in the PDF when they left for Markdown. The viewer goes with the
 *  Original view and reads the file again on the way back, so it is handed this to open on
 *  the same page at the same zoom. */
const pdfReturn = shallowRef<{ page: number; zoom: ZoomState } | null>(null)

/** Whether the Original view of a PDF shows: the viewer's zoom controls are the header's. */
const pdfShown = computed(() => tab.value === 'original' && props.original?.kind === 'pdf')

// --- the Original view's image -------------------------------------------------

/** The image view (docs/media-viewer.md § The image view), driven from the header as the PDF
 *  viewer is: what the zoom controls ask of it, and what it last said of itself — null until
 *  it first does, and again once the Original view has gone. */
const image = ref<{
  zoomIn(): void
  zoomOut(): void
  zoomTo(target: ImageZoomTarget): void
  centre(): ImagePoint | null
} | null>(null)
const imageState = ref<ImageViewerState | null>(null)
/** Where the reader was in the image when they left for Markdown: the zoom and the image
 *  point at the pane's centre, for the view to open on again. */
const imageReturn = shallowRef<ImageReturn | null>(null)

const imageShown = computed(() => tab.value === 'original' && props.original?.kind === 'image')
/** Either original with a zoom: the header's zoom controls, and More's phone zoom group. */
const originalShown = computed(() => pdfShown.value || imageShown.value)

// --- the jump to the original ---------------------------------------------------

/** The Original view's element, for the keys read while a jump's pill shows there. */
const originalView = ref<HTMLElement | null>(null)

/**
 * A jump from a block to its place in the original (docs/pdf-viewer.md § Stage 2: find and the
 * jump to the original, *The jump from the document*): the page and, for a figure, its box,
 * which the Original view shows; the pill's text, the section the reader left; and the block
 * they came from, which takes focus on the way back. Null while there is none.
 */
const originalPlace = shallowRef<(PagePlace & { label: string; key: string; src: string }) | null>(null)

/** *Show in original*, and a figure's *See original*: the Original view at the block's page.
 *  The view is not written as the document's own: the reader is looking something up. */
function showInOriginal(entry: PlacedBlock) {
  if (!props.original) {
    return
  }
  const section = currentSection()
  const heading = section ? headingAt.value.get(blockKey(section)) : undefined
  const block = entry.block
  const sits = pages.value[entry.page]
  const [ymin, xmin, ymax, xmax] = block.kind === 'fig' ? block.bbox : [0, 0, 0, 0]
  originalPlace.value = {
    // A figure keeps its own page; any other block has the page it sits in.
    page: block.kind === 'fig' ? block.page : sits && !sits.unmarked ? sits.page : 1,
    box:
      block.kind === 'fig'
        ? { left: xmin / 1000, top: ymin / 1000, width: (xmax - xmin) / 1000, height: (ymax - ymin) / 1000 }
        : null,
    label: heading ? t('viewer.back.heading', { heading: heading.plain }) : t('viewer.back.top'),
    key: blockKey(entry),
    src: block.src,
  }
  tab.value = 'original'
}

/** A figure's *See original*, by its block's key. */
function showFigureInOriginal(key: string) {
  const entry = placed.value[placedIndex.value.get(key) ?? -1]
  if (entry) {
    showInOriginal(entry)
  }
}

/** The pill on the Original view, or ⌘[ there: Markdown where the reader was, focus on the
 *  block they came from. */
async function backFromOriginal() {
  const place = originalPlace.value
  if (!place) {
    return
  }
  tab.value = 'markdown'
  await nextTick()
  const key = wayBackKey(place)
  if (key) {
    scroller.value?.querySelector<HTMLElement>(`[data-block="${key}"]`)?.focus({ preventScroll: true })
  }
}

/** The shown original's zoom, as the header reads it: null until it has one to give (a PDF
 *  until page 1's size is known or behind a password or an error, an image until it has
 *  loaded or once it failed). `fit` is an image at fit to window, which the level names. */
const zoomReading = computed(() => {
  if (pdfShown.value) {
    const state = pdfState.value
    return state?.ready ? { scale: state.zoom.scale, fit: false, canIn: state.canZoomIn, canOut: state.canZoomOut } : null
  }
  if (imageShown.value) {
    const state = imageState.value
    return state?.ready
      ? { scale: state.zoom.scale, fit: state.zoom.mode === 'fit', canIn: state.canZoomIn, canOut: state.canZoomOut }
      : null
  }
  return null
})

/** The zoom level as a percentage in the page's locale: the button's text, and part of its
 *  name, as the visible text must be (WCAG 2.5.3). Null while there is no zoom, when the
 *  button reads a dash and is named *Zoom* alone. */
const zoomPercent = computed(() =>
  zoomReading.value
    ? new Intl.NumberFormat(locale.value, { style: 'percent' }).format(percentOf(zoomReading.value.scale) / 100)
    : null,
)

/** A zoom choice in a menu, and what choosing it asks the viewer for: checked against the
 *  viewer's zoom, and disabled while it has none. */
function zoomChoice(item: MenuItem, apply: () => void, checked: boolean): { item: MenuItem; apply: () => void } {
  return { item: { ...item, checked, disabled: !zoomReading.value }, apply }
}

function pdfZoomChoice(item: MenuItem, target: ZoomTarget) {
  const state = pdfState.value
  return zoomChoice(
    item,
    () => pdf.value?.zoomTo(target),
    state ? isZoomChecked(state.zoom, target, state.fitWidth) : false,
  )
}

function imageZoomChoice(item: MenuItem, target: ImageZoomTarget) {
  const state = imageState.value
  return zoomChoice(
    item,
    () => image.value?.zoomTo(target),
    state ? isImageZoomChecked(state.zoom, target, state.fit) : false,
  )
}

/** The zoom level's menu (docs/pdf-viewer.md § Stage 1: the Canvas 2D viewer, *Zoom*, and
 *  docs/media-viewer.md § The image view, *Zoom*): a PDF's two fits or an image's fit to
 *  window, then the presets, 100% with its key. */
const zoomChoices = computed(() => {
  const percent = new Intl.NumberFormat(locale.value, { style: 'percent' })
  const presets = ZOOM_PRESETS.map((scale, index) => ({
    item: {
      key: `zoom-${scale}`,
      label: percent.format(percentOf(scale) / 100),
      separated: index === 0,
      shortcut: scale === 1 ? keyLabel(ZOOM_SHORTCUTS.reset) : undefined,
    },
    scale,
  }))
  if (imageShown.value) {
    return [
      imageZoomChoice({ key: 'zoom-fit', label: t('viewer.image.fit') }, { mode: 'fit' }),
      ...presets.map(({ item, scale }) => imageZoomChoice(item, { mode: 'custom', scale })),
    ]
  }
  return [
    pdfZoomChoice({ key: 'fit-width', label: t('viewer.pdf.fitWidth') }, { mode: 'fit-width' }),
    pdfZoomChoice({ key: 'fit-page', label: t('viewer.pdf.fitPage') }, { mode: 'fit-page' }),
    ...presets.map(({ item, scale }) => pdfZoomChoice(item, { mode: 'custom', scale })),
  ]
})

/** A phone's zoom group in More, in multiples of the fit — fit width on a PDF, fit to window
 *  on an image: what a pinch does, for a reader who cannot pinch (VoiceOver, Switch
 *  Control). */
const phoneZoomChoices = computed(() =>
  imageShown.value
    ? [
        imageZoomChoice({ key: 'zoom-fit', label: t('viewer.image.fit'), separated: true }, { mode: 'fit' }),
        ...PHONE_MULTIPLES.map((times) =>
          imageZoomChoice(
            { key: `zoom-x${times}`, label: t('viewer.pdf.magnify', { n: times }) },
            { mode: 'multiple', times },
          ),
        ),
      ]
    : [
        pdfZoomChoice({ key: 'zoom-fit', label: t('viewer.pdf.fitWidth'), separated: true }, { mode: 'fit-width' }),
        ...PHONE_MULTIPLES.map((times) =>
          pdfZoomChoice({ key: `zoom-x${times}`, label: t('viewer.pdf.magnify', { n: times }) }, { mode: 'multiple', times }),
        ),
      ],
)

const zoomMenu = ref<Point | null>(null)
const zoomFromKey = ref(false)
/** When the menu last closed, and the press that closed it: as More's (`moreClosedBy`). */
let zoomClosedAt = 0
let zoomClosedBy: EventTarget | null = null

/** Anchored as More's menu is, under the button's right edge, so it opens leftwards under
 *  the level and clear of More. */
function toggleZoom(event: MouseEvent) {
  const button = event.currentTarget as HTMLElement
  const closedByThis = zoomClosedBy instanceof Node && button.contains(zoomClosedBy)
  if (zoomMenu.value || (closedByThis && performance.now() - zoomClosedAt < 200)) {
    zoomMenu.value = null
    return
  }
  const box = button.getBoundingClientRect()
  zoomFromKey.value = event.detail === 0
  zoomMenu.value = { x: box.right, y: box.bottom + 4 }
}

function closeZoom(cause?: Event) {
  zoomMenu.value = null
  zoomClosedAt = performance.now()
  zoomClosedBy = cause?.target ?? null
}

function onZoomSelect(key: string) {
  zoomChoices.value.find((entry) => entry.item.key === key)?.apply()
}

/** The find bar belongs to the document, so leaving the document for the original closes
 *  it rather than leaving it hanging over the original; an open block is written back
 *  first, and everything the Markdown view adds goes with it. The watcher runs before the
 *  DOM changes, so the old document is still there to measure. */
watch(tab, async (view) => {
  if (view === 'original') {
    documentScroll = scroller.value?.scrollTop ?? 0
    // The original is the file alone; the Markdown view comes back on the text.
    pane.value = 'document'
    findOpen.value = false
    commitEdit()
    wayBack.value = null
    blockSelection.value = null
    closeOverBlocks()
    return
  }
  // A jump's place and its pill go with the Original view, however it is left. While they
  // still showed, the reader was looking something up: the place they had in the original
  // before it is kept, with the zoom they left at.
  const lookup = originalPlace.value !== null
  originalPlace.value = null
  pdfFinding.value = false
  // The PDF viewer goes with the Original view: where it stood is kept for the way back,
  // unless it never got that far (a password prompt or an error).
  const left = pdfState.value
  if (left?.ready && left.page > 0) {
    pdfReturn.value = { page: lookup ? (pdfReturn.value?.page ?? 1) : left.page, zoom: left.zoom }
  }
  pdfState.value = null
  // The image view goes the same way, and may read the file again on the way back: it is
  // served `no-store`.
  const leftImage = imageState.value
  const centre = image.value?.centre()
  if (leftImage?.ready && centre && !lookup) {
    imageReturn.value = { zoom: leftImage.zoom, centre }
  }
  imageState.value = null
  zoomMenu.value = null
  await nextTick()
  if (scroller.value) {
    scroller.value.scrollTop = documentScroll
  }
  measureGutter()
})

/** A reload, or leaving the Markdown view, closes what was open over the blocks: the blocks
 *  they named may have moved (docs/web.md § Editing). */
function closeOverBlocks() {
  blockMenu.value = null
  menuHandleKey.value = null
  menuAfter = null
  if (toolbar.value?.where === 'document') {
    toolbar.value = null
  }
  endDrag()
}

// --- the header's More menu ------------------------------------------------

const moreMenu = ref<Point | null>(null)
const moreFromKey = ref(false)
/** When the menu last closed, and the press that closed it. A press on More while the menu is
 *  open closes it (a press outside the menu) and is followed by that button's click, which must
 *  not open it again; a close by any other cause leaves More free at once. */
let moreClosedAt = 0
let moreClosedBy: EventTarget | null = null
/** What the open menu is made of, taken when it opens: it does not grow while open, so a fact
 *  the browser learns meanwhile (an image's dimensions) is in it the next time
 *  (docs/media-viewer.md § The More menu). */
const moreSnapshot = shallowRef<{ items: MenuItem[]; facts: MenuFact[] } | null>(null)

/** Anchored under the button's right edge: More sits at the dialog's right, so the menu
 *  opens leftwards under it (`placeMenu` flips it). */
function toggleMore(event: MouseEvent) {
  const button = event.currentTarget as HTMLElement
  const closedByThis = moreClosedBy instanceof Node && button.contains(moreClosedBy)
  if (moreMenu.value || (closedByThis && performance.now() - moreClosedAt < 200)) {
    moreMenu.value = null
    moreSnapshot.value = null
    return
  }
  const box = button.getBoundingClientRect()
  // A click the keyboard made carries no pointer detail.
  moreFromKey.value = event.detail === 0
  moreSnapshot.value = { items: moreItems.value, facts: moreFacts.value }
  moreMenu.value = { x: box.right, y: box.bottom + 4 }
}

function closeMore(cause?: Event) {
  moreMenu.value = null
  moreSnapshot.value = null
  moreClosedAt = performance.now()
  moreClosedBy = cause?.target ?? null
}

/** What the parse was: read once, not every time the document is open. */
const parseFacts = computed<MenuFact[]>(() => {
  const result = props.result
  if (!result) {
    return []
  }
  const facts: MenuFact[] = [
    { label: t('viewer.fact.model'), value: result.meta.model, mono: true },
    { label: t('viewer.fact.pages'), value: String(result.pages.length) },
    { label: t('viewer.fact.bbox'), value: result.meta.bbox_format, mono: true },
  ]
  // The figure check, once the result's figures went through one: how many passed it, or
  // how many of them are unverified (docs/web.md § Result viewer).
  const check = result.meta.figure_check
  const total = check ? check.verified + check.adjusted + check.unverified : 0
  if (check && total > 0) {
    facts.push({
      label: t('viewer.fact.figureCheck'),
      value: check.unverified
        ? t('viewer.fact.figuresUnverified', { count: check.unverified, n: total })
        : t('viewer.fact.figuresPassed', { n: total }, total),
    })
  }
  return facts
})

/** The facts over the views: the parse's, or the row's while the file is not converted —
 *  with an image's dimensions after its kind once the image view has them. */
const moreFacts = computed<MenuFact[]>(() => {
  if (converted.value) {
    return parseFacts.value
  }
  const size = imageShown.value ? imageState.value?.size : null
  if (!size) {
    return props.facts
  }
  return [
    ...props.facts.slice(0, 1),
    {
      label: t('viewer.file.dimensions'),
      value: t('viewer.file.dimensionsValue', { width: String(size.width), height: String(size.height) }),
    },
    ...props.facts.slice(1),
  ]
})

/** More holds Find on a phone's Markdown view and on a PDF's Original view, above the facts. */
const moreFind = computed(() => phone.value && (tab.value === 'markdown' || pdfShown.value))

/** And on a phone's Markdown view, *Download Markdown* after Find: the header's button, which
 *  a phone's header has no room for. */
const moreDownload = computed(() => phone.value && tab.value === 'markdown' && converted.value)

/** Whether More has what its menu is made of: the result, for a converted document — a menu
 *  that grew under the pointer when the facts arrived would no longer fit where it was
 *  placed — and, for a file not yet converted, its row's facts, which it has at once. A
 *  markdown document has no parse to wait for and nothing to choose, so its More stays
 *  disabled, except on a phone, where it holds Find. */
const moreReady = computed(() => (props.markdownDocument ? moreFind.value : converted.value ? props.result !== null : true))

/** The two views, as a pair of choices (docs/web.md § Result viewer, *Original and
 *  Markdown*): Original is disabled where no original was kept, with the reason under it;
 *  Markdown, on a file not yet converted, is the conversion. Over a PDF's or an image's
 *  original, a phone's zoom group follows. Then, on anything but a markdown document, the
 *  Files page's file operations on the row, and over the original *Open in new tab*: the
 *  browser's own viewer, which finds and prints in the whole file (docs/media-viewer.md
 *  § The More menu). */
const moreItems = computed<MenuItem[]>(() => [
  // On a phone Find leaves the header for More, first (docs/web.md § Result viewer, *On a
  // phone and a tablet*).
  ...(moreFind.value
    ? [
        {
          key: 'find',
          label: t('viewer.findLabel'),
          icon: 'search' as const,
          // A PDF has nothing to search until it is open.
          disabled: pdfShown.value && !pdfState.value?.ready,
        },
      ]
    : []),
  ...(moreDownload.value
    ? [{ key: 'download-markdown', label: t('files.downloadMarkdown'), icon: 'download' as const, disabled: !editable.value }]
    : []),
  {
    key: 'original',
    label: t('viewer.view.original'),
    checked: tab.value === 'original',
    disabled: !props.original,
    description: props.original ? undefined : t('viewer.noOriginal'),
    separated: moreFacts.value.length > 0 || moreDownload.value,
  },
  {
    key: 'markdown',
    label: t('viewer.view.markdown'),
    checked: tab.value === 'markdown',
    disabled: !converted.value && !props.convertible,
    // A failed parse has no document until a retry succeeds; any other file not converted
    // is one the parse agent does not accept.
    description:
      converted.value || props.convertible
        ? undefined
        : t(props.failure ? 'viewer.failed.noMarkdown' : 'viewer.notConvertible'),
  },
  ...(originalShown.value && phone.value ? phoneZoomChoices.value.map((choice) => choice.item) : []),
  ...(!props.markdownDocument
    ? [
        { key: 'rename', label: t('files.rename'), icon: 'edit' as const, separated: true },
        { key: 'duplicate', label: t('files.duplicate'), icon: 'copy-plus' as const },
        { key: 'show', label: t('viewer.file.showInFiles'), icon: 'folder-open' as const },
        { key: 'trash', label: t('files.moveToTrash'), icon: 'trash' as const, danger: true, separated: true },
      ]
    : []),
  // An image the view could not show has none: its sheet's *Download* is the way to the file.
  ...(originalShown.value && props.original?.newTab && !(imageShown.value && imageState.value?.failed)
    ? [
        {
          key: 'open-tab',
          label: t('viewer.pdf.openInNewTab'),
          icon: 'external-link' as const,
          href: props.original.url,
          newTab: true,
          separated: true,
        },
      ]
    : []),
])

/** The original, saved: a failed parse's, or the one the Original view shows. A button
 *  rather than a link: the dialog gives its first link the focus on open, and Enter must not
 *  start a download. */
function downloadOriginal() {
  const href = props.failure?.download ?? props.original?.download
  if (href) {
    downloadFile(href)
  }
}

/** Set while a file operation waits for the saves: a second choice of one meanwhile is
 *  dropped rather than run twice. */
let operating = false

/** Set while the text waits for its saves before it downloads: a second press meanwhile is
 *  dropped rather than downloading twice. */
let exporting = false

/** The document's text saved as a download (`…/export`): `.md`, or a `.zip` of it and its
 *  pictures. What is open is written back and saved first, as More's file operations do, so
 *  the download holds the last edit; a save that fails or meets a 409 stops it, and the
 *  header's *Not saved* or the reload note says why (docs/web.md § Result viewer). */
async function downloadMarkdown() {
  const id = props.documentId
  if (id === null || exporting) {
    return
  }
  exporting = true
  commitEdit()
  landWaitingImages()
  try {
    if (await flushSaves()) {
      downloadFile(documentExportUrl(id))
    }
  } finally {
    exporting = false
  }
}

/**
 * One of More's file operations, handed to the Files page the moment it is chosen
 * (docs/media-viewer.md § The More menu), so a viewer closed while the saves settle does not
 * drop it. A converted document first writes back what is open — the open block, the images
 * waiting on it — and `ready` waits for both files' saves, as a sending ask does: a copy then
 * holds the last edit. A save that fails or meets a 409 makes it false, and the Files page
 * does not run the operation; the header's *Not saved* or the reload note says why. A file
 * not converted, or a failed parse, has nothing to save.
 */
function fileOperation(operation: 'rename' | 'duplicate' | 'show' | 'trash') {
  if (operating) {
    return
  }
  operating = true
  let ready = Promise.resolve(true)
  if (props.documentId !== null) {
    commitEdit()
    landWaitingImages()
    ready = flushSaves()
  }
  void ready.finally(() => {
    operating = false
  })
  switch (operation) {
    case 'rename':
      emit('rename', ready)
      break
    case 'duplicate':
      emit('duplicate', ready)
      break
    case 'show':
      emit('show', ready)
      break
    case 'trash':
      emit('trash', ready)
      break
  }
}

function onMoreSelect(key: string) {
  if (key === 'find') {
    if (pdfShown.value) {
      pdf.value?.openFind()
    } else {
      void openFind()
    }
    return
  }
  // *Open in new tab* is a link, and has opened the tab itself.
  if (key === 'open-tab') {
    return
  }
  if (key === 'download-markdown') {
    void downloadMarkdown()
    return
  }
  if (key === 'rename' || key === 'duplicate' || key === 'show' || key === 'trash') {
    fileOperation(key)
    return
  }
  const zoom = phoneZoomChoices.value.find((choice) => choice.item.key === key)
  if (zoom) {
    zoom.apply()
    return
  }
  if (key === 'markdown' && !converted.value) {
    if (props.convertible) {
      emit('convert')
    }
    return
  }
  if ((key !== 'original' && key !== 'markdown') || key === tab.value || (key === 'original' && !props.original)) {
    return
  }
  tab.value = key
  // The view the reader switched to is the one the document opens on next time.
  if (converted.value) {
    emit('view', key)
  }
}

/** The live "x of y pages" line a partial result carries; empty once the job is done. */
const progress = computed(() => {
  const result = props.result
  if (!result || !partial.value) {
    return ''
  }
  const total = result.meta.page_count
  const done = result.meta.pages_done ?? pages.value.length
  return total ? t('viewer.parsing', { done, total }) : t('viewer.parsingSimple')
})

// --- figures ---------------------------------------------------------------

/** Crops that answered 404 — old results, or a crop that failed — drawn as the dashed
 *  placeholder instead of a broken image. */
const failedCrops = reactive(new Set<string>())

/** A partial result can expose a placeholder a beat before the worker has written its
 *  crop (billing is persisted first, docs/parsing.md), so its request 404s. Each new
 *  snapshot forgets past failures and retries — the image appears as soon as the file
 *  exists, instead of staying hidden until the viewer is reopened. */
watch(
  () => props.result,
  () => {
    failedCrops.clear()
  },
)

/** Where a figure's crop is — by its own page, which a move does not change (docs/web.md
 *  § Result viewer) — or an image's file, by the name its line carries; null without a route. */
function pictureAddress(block: ResultBlock): string | null {
  if (block.kind === 'fig') {
    return props.figureBase ? `${props.figureBase}/${block.page}/${block.bbox.join(',')}` : null
  }
  if (block.kind === 'img') {
    return `${props.imageBase}/${block.name}`
  }
  return null
}

/** The picture to load for a figure or an image block, or null for the placeholder. */
function figureUrl(block: ResultBlock): string | null {
  const address = pictureAddress(block)
  return address && !failedCrops.has(address) ? address : null
}

function onFigureError(block: ResultBlock) {
  const address = pictureAddress(block)
  if (address) {
    failedCrops.add(address)
  }
}

/** The figures the figure check could not confirm, by the page and bbox their placeholders
 *  carry, so a figure moved to another page keeps its note (docs/web.md § Result viewer). */
const unverifiedFigures = computed(() => {
  const keys = new Set<string>()
  for (const figure of props.result?.figures ?? []) {
    if (figure.check === 'unverified') {
      keys.add(`${figure.page}/${figure.bbox.join(',')}`)
    }
  }
  return keys
})

/** The note under a figure the figure check could not confirm, or null. */
function figureNote(block: ResultBlock): string | null {
  return block.kind === 'fig' && unverifiedFigures.value.has(`${block.page}/${block.bbox.join(',')}`)
    ? t('viewer.figureUnverified')
    : null
}

/** What the editors draw a figure or an image with: the same addresses and notes, and the
 *  frame's words. */
const editorFigures = computed<RichOptions['figures']>(() => ({
  url: figureUrl,
  note: figureNote,
  pending: { figure: t('viewer.figurePending'), image: t('viewer.imagePending') },
}))

// --- inserted images ---------------------------------------------------------------

/** One file sent as the document's image, its line answered; a refusal — the browser's own
 *  size check, or the server's — is said on the status note (docs/web.md § Editing, *Images*). */
async function uploadImage(file: File): Promise<string | null> {
  const id = props.documentId
  const cap = limits.value?.image_max_bytes
  if (id === null) {
    return null
  }
  if (cap !== undefined && file.size > cap) {
    showNote(t('viewer.imageTooLarge', { size: formatBytes(cap, locale.value, { limit: true }) }), false)
    return null
  }
  try {
    const { path } = await uploadDocumentImage(id, file)
    return imageLine(file.name, path)
  } catch (error) {
    showNote(await resolve(error), false)
    return null
  }
}

/**
 * An image whose editor closed before it uploaded (docs/web.md § Editing, *Images*): it lands
 * in the document, or the notes, where it was to go, found by the blocks around it — not when
 * the viewer has closed or moved on to another document since, which is false: send no more.
 * In the document it waits while another block's editor is open (`waitingImages`).
 */
function landStrayed(file: 'document' | 'notes', id: number, line: string, near: PlaceNear): boolean {
  if (closed || id !== props.documentId) {
    return false
  }
  if (file === 'notes') {
    const next = insertNoteBlocks(notes.value, near, line)
    if (next !== null) {
      applyNotes(next)
    }
    return true
  }
  waitingImages.push({ line, near })
  scheduleWaitingImages()
  return true
}

/** Strayed images on their way into the document, in the order they uploaded: landing one
 *  writes the document back, which would close the editor the reader is typing in, and moves
 *  every block after it a place down, so they wait while anything holds blocks by place. */
const waitingImages: { line: string; near: PlaceNear }[] = []
let waitingTimer: ReturnType<typeof setTimeout> | undefined

/** A task later, not in the tick that closed what held the blocks: the close's own work — a
 *  menu opening on the blocks it read, a drop, focus given back to a block — runs first, on
 *  the document as it was. */
function scheduleWaitingImages() {
  if (!waitingImages.length || waitingTimer !== undefined) {
    return
  }
  waitingTimer = setTimeout(() => {
    waitingTimer = undefined
    if (!closed && !editing.value && !dragRun && !blockMenu.value && toolbar.value?.where !== 'document') {
      landWaitingImages()
    }
  }, 0)
}

function landWaitingImages() {
  clearTimeout(waitingTimer)
  waitingTimer = undefined
  const before = placed.value
  const active = document.activeElement
  const focused = active instanceof HTMLElement && scroller.value?.contains(active) ? active.dataset.block : undefined
  let landed = 0
  for (const { line, near } of waitingImages.splice(0)) {
    const { target, place } = findPlace(markdown.value, near)
    if (landBlocks(line, target, place)) {
      landed += 1
    }
  }
  if (!landed) {
    return
  }
  showNote(t('viewer.note.imagesAdded', { n: landed }, landed), false)
  // Blocks are drawn by place, so focus would stay on the place: it goes with its block.
  const at = focused === undefined ? -1 : before.findIndex((entry) => blockKey(entry) === focused)
  const moved = at < 0 ? null : (followBlocks(before, placed.value)[at] ?? null)
  if (moved !== null) {
    const key = blockKey(placed.value[moved]!)
    void nextTick(() => focusBlock(key))
  }
}

watch([editing, blockMenu, toolbar], scheduleWaitingImages)

/** What the editors insert images with: only for a library document, which has an images route. */
const editorImages = computed(() => {
  const id = props.documentId
  return id !== null
    ? {
        upload: uploadImage,
        accept: (limits.value?.image_media_types ?? ['image/*']).join(','),
        strayed: (line: string, near: PlaceNear) => landStrayed('document', id, line, near),
      }
    : undefined
})

/** The blocks around the open editor's run, and where it starts among the document's blocks:
 *  where an image goes whose block editor closed holding no other block beside it. */
const openRunNear = computed<PlaceNear | null>(() => {
  const open = editing.value
  if (!open) {
    return null
  }
  const flat = pages.value.flatMap((page, pageIndex) => page.blocks.map((block, index) => ({ src: block.src, pageIndex, index })))
  const found = flat.findIndex((entry) => entry.pageIndex > open.page || (entry.pageIndex === open.page && entry.index >= open.index))
  const start = found === -1 ? flat.length : found
  // A new block's editor holds no block of the document yet.
  const run = flat.filter((entry) => entry.pageIndex === open.page && entry.index >= open.index && entry.index < open.index + span.value).length
  // The neighbour on the editor's own page first: the place stays on it.
  const prefer = flat[start - 1]?.pageIndex !== open.page && flat[start + run]?.pageIndex === open.page ? 'before' : 'after'
  return { after: flat[start - 1]?.src ?? null, before: flat[start + run]?.src ?? null, gap: start, prefer }
})

/** The block editors' images: the editor's place in the document goes with them. */
const blockImages = computed(() => editorImages.value && { ...editorImages.value, outer: openRunNear.value })

const notesImages = computed(() => {
  const id = props.documentId
  return editorImages.value && id !== null
    ? { ...editorImages.value, strayed: (line: string, near: PlaceNear) => landStrayed('notes', id, line, near) }
    : undefined
})

// --- copy as markdown ------------------------------------------------------

/**
 * What the cloned fragment can no longer say about a list selection: the clone drops the
 * range's common ancestor, so an all-inside-one-list selection arrives as bare `li` runs.
 * The live range still knows the list — its kind, and the number the first selected item
 * carries — and hands both to the serializer.
 */
function orphanListContext(range: Range): OrphanListContext | undefined {
  const container = range.commonAncestorContainer
  const element = container instanceof Element ? container : container.parentElement
  const list = element?.closest('.md-list')
  if (!list) {
    return undefined
  }
  if (list.tagName !== 'OL') {
    return { ordered: false, start: 1 }
  }
  const start = Number.parseInt(list.getAttribute('start') ?? '1', 10) || 1
  const startNode = range.startContainer
  const startElement = startNode instanceof Element ? startNode : startNode.parentElement
  const item = startElement?.closest('li')
  const items = Array.from(list.children).filter((child) => child.tagName === 'LI')
  const offset = item ? Math.max(0, items.indexOf(item)) : 0
  return { ordered: true, start: start + offset }
}

/**
 * Firefox reports a table-region selection as one range per selected cell. Serialized
 * range by range that becomes a stack of one-cell tables, so when every range sits in a
 * cell of the same table, the live cells are grouped by their row and serialized as the
 * one table the user actually selected. Any other multi-range selection falls through to
 * the per-range path.
 */
function tableRegionMarkdown(selection: Selection): string | null {
  if (selection.rangeCount < 2) {
    return null
  }
  const cells: Element[] = []
  for (let index = 0; index < selection.rangeCount; index += 1) {
    const node = selection.getRangeAt(index).startContainer
    const element = node instanceof Element ? node : node.parentElement
    const cell = element?.closest('td, th')
    if (!cell) {
      return null
    }
    cells.push(cell)
  }
  const table = cells[0]?.closest('table')
  if (!table || !cells.every((cell) => cell.closest('table') === table)) {
    return null
  }
  // Ranges arrive in document order, so insertion order groups rows top to bottom.
  const rows = new Map<Element, Element[]>()
  for (const cell of cells) {
    const row = cell.closest('tr')
    if (!row) {
      return null
    }
    const group = rows.get(row) ?? []
    group.push(cell)
    rows.set(row, group)
  }
  return cellGroupsToMarkdown([...rows.values()])
}

/**
 * Display-math blocks a selection boundary sits inside. `cloneContents` keeps such a
 * block's element — and its full `data-md` — over truncated KaTeX children, so the
 * serializer must not trust the source for these blocks and copies their surviving glyph
 * text instead. A block the selection swallowed whole leaves both boundaries outside it
 * and is not collected here. Blocks are named by their per-occurrence `data-md-id`, not
 * their source — a document can repeat a formula, and a boundary in one twin must not
 * downgrade the other.
 */
function partialMathBlocks(selection: Selection): Set<string> {
  const partial = new Set<string>()
  for (let index = 0; index < selection.rangeCount; index += 1) {
    const range = selection.getRangeAt(index)
    for (const container of [range.startContainer, range.endContainer]) {
      const element = container instanceof Element ? container : container.parentElement
      const id = element?.closest('.md-math-block')?.getAttribute('data-md-id')
      if (id) {
        partial.add(id)
      }
    }
  }
  return partial
}

/** A selection over the rendered blocks as markdown, tables included (docs/web.md): what
 *  Ctrl+C copies and the selection toolbar reads. Empty when it holds nothing to copy. */
function selectionMarkdown(selection: Selection): string {
  const partialMath = partialMathBlocks(selection)
  const region = tableRegionMarkdown(selection)
  if (region) {
    return region
  }
  const fragments: string[] = []
  for (let index = 0; index < selection.rangeCount; index += 1) {
    const range = selection.getRangeAt(index)
    // A selection confined to a code or math block copies verbatim: the clone is a bare
    // text node whose whitespace the serializer would collapse, and in a <pre> the line
    // breaks and indentation are the content.
    const container = range.commonAncestorContainer
    const element = container instanceof Element ? container : container.parentElement
    if (element?.closest('pre')) {
      fragments.push(range.toString())
      continue
    }
    // A selection wholly inside one KaTeX block never reaches the serializer's
    // `data-md` (the clone drops the block root): selecting every visible glyph is
    // the whole formula and copies as its `$$…$$` source; anything less copies as
    // the glyph text it looks like.
    const mathBlock = element?.closest('.md-math-block')
    if (mathBlock) {
      const glyphs = mathBlock.querySelector('.katex-html')?.textContent ?? ''
      const covered = range.toString().replace(/\s+/g, ' ').trim() === glyphs.replace(/\s+/g, ' ').trim()
      const source = mathBlock.getAttribute('data-md')
      fragments.push(covered && source ? source : range.toString())
      continue
    }
    const markdown = nodesToMarkdown(range.cloneContents().childNodes, orphanListContext(range), partialMath)
    if (markdown) {
      fragments.push(markdown)
    }
  }
  return fragments.join('\n')
}

/** Ctrl+C inside the document copies markdown, tables included (docs/web.md). A copy
 *  from inside an open block editor is the textarea's own, and is left to it. */
function onCopy(event: ClipboardEvent) {
  // A textarea copies its text; an open rich editor has already written markdown.
  if (event.defaultPrevented || event.target instanceof HTMLTextAreaElement) {
    return
  }
  const selection = window.getSelection()
  if (!selection || selection.isCollapsed || !event.clipboardData) {
    return
  }
  const text = selectionMarkdown(selection)
  if (!text) {
    return
  }
  event.preventDefault()
  event.clipboardData.setData('text/plain', text)
}

/**
 * Pages the pipeline could not transcribe. A job with some pages failed still finishes as
 * `succeeded` and simply omits them from the markdown (docs/jobs.md), so without this the
 * document reads as complete.
 */
const failedPages = computed(() => props.result?.errors ?? [])

/** The skeleton while the editable copy is being read for the first time. */
const awaitingContent = computed(() => contentWanted.value && !contentLoaded.value && !contentError.value)

// --- the viewer's lifetime ----------------------------------------------------------------

/** A press anywhere: the reader's next action, which a note carrying *Undo* waited for — and,
 *  outside the viewer's own controls and menus, the end of a block selection. */
function onWindowPointerDown(event: PointerEvent) {
  notePress(event)
  const target = event.target instanceof Element ? event.target : null
  const onFoot = target !== null && Boolean(paneFoot.value?.root?.contains(target) || noteFoot.value?.root?.contains(target))
  if (!onFoot) {
    hideUndoNote()
  }
  if (target?.closest('[data-chrome], [role="menu"]') || onFoot || blockMenu.value) {
    return
  }
  blockSelection.value = null
}

onMounted(() => {
  // Capture, because the modal's own Escape/Tab handler is bound to `document` too and a
  // child's listener is registered first; capture puts this one ahead of it.
  document.addEventListener('keydown', onDocumentKey, true)
  document.addEventListener('selectionchange', onSelectionChange)
  window.addEventListener('pointerdown', onWindowPointerDown, true)
  window.addEventListener('pointerup', onWindowPointerUp)
  // A press the browser takes over — a touch scroll, a long press that becomes the platform's
  // own selection — never sends pointerup; it ends the surface's hold all the same.
  window.addEventListener('pointercancel', onWindowPointerUp)
  window.addEventListener('dragover', onWindowDragOver)
  window.addEventListener('dragend', endDrag, true)
  coarseQuery = window.matchMedia('(pointer: coarse)')
  coarse.value = coarseQuery.matches
  coarseQuery.addEventListener('change', onCoarseChange)
  window.addEventListener('resize', onWindowResize)
})

onBeforeUnmount(() => {
  document.removeEventListener('keydown', onDocumentKey, true)
  document.removeEventListener('selectionchange', onSelectionChange)
  window.removeEventListener('pointerdown', onWindowPointerDown, true)
  window.removeEventListener('pointerup', onWindowPointerUp)
  window.removeEventListener('pointercancel', onWindowPointerUp)
  window.removeEventListener('dragover', onWindowDragOver)
  window.removeEventListener('dragend', endDrag, true)
  window.removeEventListener('pointermove', endCopyDrag)
  coarseQuery?.removeEventListener('change', onCoarseChange)
  window.removeEventListener('resize', onWindowResize)
  columnsObserver?.disconnect()
  paneObserver?.disconnect()
  footObserver?.disconnect()
  cancelAnimationFrame(hoverFrame)
  cancelAnimationFrame(scrollFrame)
  cancelAnimationFrame(toolbarFrame)
  for (const timer of [toolbarTimer, excerptsTimer, pressTimer, locateTimer]) {
    clearTimeout(timer)
  }
  if (flashTimer !== null) {
    clearTimeout(flashTimer)
  }
  if (typeof Highlight !== 'undefined' && 'highlights' in CSS) {
    CSS.highlights.delete('sightread-locate')
  }
})

watch(
  editable,
  (now) => {
    if (now) {
      void loadSkills()
      matchNow()
      // A markdown document opened empty — just made — is opened to be written in.
      if (props.markdownDocument && !markdown.value.trim()) {
        startNewBlock()
      }
    }
  },
  { immediate: true },
)

watch(
  contentWanted,
  (wanted) => {
    if (wanted && !contentLoaded.value) {
      void loadContent()
    }
  },
  { immediate: true },
)
</script>

<template>
  <UiModal
    :title="title"
    size="full"
    tall
    flush
    back
    :compact="phone"
    :back-label="phone && pane !== 'document' && tab === 'markdown' ? t('viewer.backToText') : undefined"
    @close="onBack"
  >
    <template #title>
      <!-- A phone's header: the filename — the outline's button — over the switch between the
           text, the notes and the agent (docs/web.md § Result viewer, *On a phone and a
           tablet*). -->
      <div v-if="phone" class="phone-head">
        <div class="phone-name">
          <ViewerOutlineButton
            v-if="tab === 'markdown' && outline.length >= 2"
            :filename="title"
            :entries="outline"
            :current="currentHeading"
            :actions="editable"
            :translate="translateSkill"
            @jump="jumpToHeading"
            @translate="askAboutHeading($event, true)"
            @context="askAboutHeading($event, false)"
          />
          <h2 v-else class="phone-title" :title="title">{{ title }}</h2>
          <span
            v-if="editable"
            class="save-state"
            :class="statusWord === 'failed' ? 'failed' : 'sr-only'"
            role="status"
            aria-live="polite"
          >
            {{ t(`viewer.status.${statusWord}`) }}
          </span>
        </div>
        <UiSegmented v-if="paneTabs.length" glass class="panes" role="tablist" :aria-label="t('viewer.panes.label')">
          <button
            v-for="entry in paneTabs"
            :id="`${uid}-tab-${entry.key}`"
            :key="entry.key"
            type="button"
            role="tab"
            class="segment"
            :class="{ active: pane === entry.key }"
            :aria-selected="pane === entry.key ? 'true' : 'false'"
            :aria-controls="`${uid}-pane-${entry.key}`"
            :aria-label="entry.name"
            :tabindex="pane === entry.key ? 0 : -1"
            :disabled="entry.disabled"
            @click="pickPane(entry.key)"
            @keydown="onPaneTabKey"
          >
            {{ entry.label }}
            <UiSpinner v-if="entry.key === 'agent' && agentRunning && pane !== 'agent'" :size="12" />
            <span v-else-if="entry.mark" class="pane-dot" aria-hidden="true" />
          </button>
        </UiSegmented>
      </div>
      <div v-else class="doc-head">
        <h2 class="doc-title" :title="title">{{ title }}</h2>
        <!-- Where the edits are, announced as they move; drawn only when a save failed,
             the one state that needs the reader (docs/web.md § Editing). -->
        <span
          v-if="editable"
          class="save-state"
          :class="statusWord === 'failed' ? 'failed' : 'sr-only'"
          role="status"
          aria-live="polite"
        >
          {{ t(`viewer.status.${statusWord}`) }}
        </span>
      </div>
    </template>

    <template #actions>
      <!-- The switches for the markdown view, then More: one glass capsule, each button
           named by its label (docs/web.md § Result viewer). None of the switches means
           anything over the original, which has a PDF's or an image's zoom and Download
           instead. -->
      <UiCapsule :label="t('viewer.tools')">
        <template v-if="tab === 'markdown' && !phone">
          <UiButton
            variant="ghost"
            icon-only
            :label="t('viewer.findLabel')"
            :aria-pressed="findOpen ? 'true' : 'false'"
            @click="findOpen ? (findOpen = false) : openFind()"
          >
            <template #icon><UiIcon name="search" /></template>
          </UiButton>
          <!-- The outline where its ticks have no room beside the text (docs/web.md § Result
               viewer, *Outline, collapse and the way back*). -->
          <ViewerOutlineButton
            v-if="showOutlineButton"
            :entries="outline"
            :current="currentHeading"
            :actions="editable"
            :translate="translateSkill"
            @jump="jumpToHeading"
            @translate="askAboutHeading($event, true)"
            @context="askAboutHeading($event, false)"
          />
          <template v-if="editable">
            <UiButton
              ref="notesToggle"
              variant="ghost"
              icon-only
              :label="t('viewer.notesLabel')"
              :aria-pressed="cardsShown.notes ? 'true' : 'false'"
              @click="toggleColumn('notes')"
            >
              <template #icon><UiIcon name="notebook" /></template>
            </UiButton>
            <UiButton
              ref="agentToggle"
              variant="ghost"
              icon-only
              :label="t('viewer.agentLabel')"
              :aria-pressed="cardsShown.agent ? 'true' : 'false'"
              @click="toggleColumn('agent')"
            >
              <template #icon><UiIcon name="message-circle" /></template>
            </UiButton>
          </template>
          <span class="capsule-rule" aria-hidden="true" />
          <!-- The text, saved, as Download saves the original on the Original view: drawn
               from the first paint so the capsule keeps its shape, usable once the copy has
               loaded (docs/web.md § Result viewer, *The header*). -->
          <UiButton
            v-if="converted"
            variant="ghost"
            icon-only
            :label="t('files.downloadMarkdown')"
            :disabled="!editable"
            @click="downloadMarkdown"
          >
            <template #icon><UiIcon name="download" /></template>
          </UiButton>
        </template>

        <!-- A PDF's or an image's zoom, on desktop: the viewer does the zooming, the header
             holds its controls (docs/pdf-viewer.md § Stage 1: the Canvas 2D viewer, *Zoom*;
             docs/media-viewer.md § The image view, *Zoom*). Natively disabled until the
             viewer has a zoom, and at either end of the range. A phone has its zoom group in
             More instead. -->
        <template v-if="originalShown && !phone">
          <UiButton
            variant="ghost"
            icon-only
            :label="t('viewer.pdf.zoomOut')"
            :disabled="!zoomReading?.canOut"
            @click="pdfShown ? pdf?.zoomOut() : image?.zoomOut()"
          >
            <template #icon><UiIcon name="minus" /></template>
          </UiButton>
          <!-- A dash where there is no level yet: not a word, so not the catalog's. -->
          <UiButton
            variant="ghost"
            :label="
              zoomPercent
                ? t(zoomReading?.fit ? 'viewer.image.zoomLevelFit' : 'viewer.pdf.zoomLevel', { percent: zoomPercent })
                : t('viewer.pdf.zoom')
            "
            :disabled="!zoomReading"
            aria-haspopup="menu"
            :aria-expanded="zoomMenu ? 'true' : 'false'"
            @click="toggleZoom"
          >
            {{ zoomPercent ?? '–' }}
          </UiButton>
          <UiButton
            variant="ghost"
            icon-only
            :label="t('viewer.pdf.zoomIn')"
            :disabled="!zoomReading?.canIn"
            @click="pdfShown ? pdf?.zoomIn() : image?.zoomIn()"
          >
            <template #icon><UiIcon name="plus" /></template>
          </UiButton>
          <span class="capsule-rule" aria-hidden="true" />
          <!-- Find over the PDF's own text; an image has none. -->
          <UiButton
            v-if="pdfShown"
            variant="ghost"
            icon-only
            :label="t('viewer.findLabel')"
            :aria-pressed="pdfFinding ? 'true' : 'false'"
            :disabled="!pdfState?.ready"
            @click="pdfFinding ? pdf?.closeFind() : pdf?.openFind()"
          >
            <template #icon><UiIcon name="search" /></template>
          </UiButton>
        </template>

        <!-- The original, saved, wherever it shows. A failed parse's is *Download original*,
             the file the reader still has (docs/web.md § Files, *A failed parse opens on its
             original*). -->
        <UiButton
          v-if="failure || (tab === 'original' && original)"
          variant="ghost"
          icon-only
          :label="t(failure ? 'viewer.failed.download' : 'viewer.file.download')"
          @click="downloadOriginal"
        >
          <template #icon><UiIcon name="download" /></template>
        </UiButton>
        <!-- What the parse was, and the two views: read now and then, so one press away
             rather than on the header for good. The facts are the result, so More waits for
             it — a file not yet converted has its facts from its row, and waits for nothing. -->
        <UiButton
          variant="ghost"
          icon-only
          :label="t('viewer.more')"
          :disabled="!moreReady"
          aria-haspopup="menu"
          :aria-expanded="moreMenu ? 'true' : 'false'"
          @click="toggleMore"
        >
          <template #icon><UiIcon name="ellipsis" /></template>
        </UiButton>
      </UiCapsule>
      <UiContextMenu
        v-if="moreMenu && moreSnapshot"
        :at="moreMenu"
        :items="moreSnapshot.items"
        :label="t('viewer.more')"
        :header="moreSnapshot.facts.length ? t(converted ? 'viewer.details' : 'viewer.file.details') : undefined"
        :facts="moreSnapshot.facts"
        :lead="(moreFind ? 1 : 0) + (moreDownload ? 1 : 0)"
        :focus-first="moreFromKey"
        @select="onMoreSelect"
        @close="closeMore"
      />
      <UiContextMenu
        v-if="zoomMenu"
        :at="zoomMenu"
        :items="zoomChoices.map((choice) => choice.item)"
        :label="t('viewer.pdf.zoom')"
        :focus-first="zoomFromKey"
        @select="onZoomSelect"
        @close="closeZoom"
      />
    </template>

    <div class="body" :class="layout">
      <!-- The original: the file itself, whatever the parse made of it — a PDF drawn by the
           app's own viewer, an image in the image view (docs/web.md § Result viewer,
           *Original and Markdown*; docs/media-viewer.md § The image view). -->
      <div v-if="tab === 'original' && original" ref="originalView" class="original-view">
        <!-- A failed parse: that the conversion did not finish, what the reader still has,
             and the retry (docs/web.md § Files, *A failed parse opens on its original*).
             Always rendered, as the document's notes are: grid auto-placement would
             otherwise put the original in this row. -->
        <div class="doc-notes">
          <UiBanner v-if="failure" tone="error">
            <strong>{{
              failure.pages ? t('viewer.failed.pages', { n: failure.pages }, failure.pages) : t('viewer.failed.whole')
            }}</strong>
            {{ t('viewer.failed.body') }}
            <template #actions>
              <UiButton size="sm" @click="emit('retry')">
                {{
                  failure.pages ? t('viewer.failed.retry', { n: failure.pages }, failure.pages) : t('viewer.failed.retryWhole')
                }}
              </UiButton>
            </template>
          </UiBanner>
        </div>
        <!-- Its pane fills the row under the notes; its *Back to Files*, on a file that is
             no longer there, closes the viewer as the back button does. -->
        <PdfViewer
          v-if="original.kind === 'pdf'"
          ref="pdf"
          :url="original.url"
          :name="title"
          :download="original.download"
          :download-size="original.downloadSize"
          :phone="phone"
          :initial="pdfReturn"
          :place="originalPlace"
          @state="pdfState = $event"
          @finding="pdfFinding = $event"
          @place-left="originalPlace = null"
          @close="emit('close')"
        />
        <MediaImageViewer
          v-else
          ref="image"
          :url="original.url"
          :name="title"
          :download="original.download"
          :download-size="original.downloadSize"
          :phone="phone"
          :initial="imageReturn"
          :box="originalPlace?.box ?? null"
          @state="imageState = $event"
          @close="emit('close')"
        />
        <!-- After a jump from the document: the way back to it, as the Markdown view's pill. -->
        <PaneFoot v-if="originalPlace" :hint="false" :back="originalPlace.label" :note="null" @back="backFromOriginal" />
      </div>

      <UiBanner v-else-if="errorMessage" class="state" tone="error">{{ errorMessage }}</UiBanner>
      <UiSkeleton v-else-if="pending || awaitingContent" class="state" :rows="5" />
      <!-- A markdown document is its copy alone: one that cannot be read has nothing
           else to show. -->
      <UiBanner v-else-if="markdownDocument && !editable && contentError" class="state" tone="error">
        {{ contentError }}
      </UiBanner>

      <!-- A result with no markdown has nothing to show; a document emptied by its reader
           has an editor to type into (docs/web.md § Editing). -->
      <UiEmptyState
        v-else-if="!pages.length && !partial && !editable"
        class="state"
        :title="t('viewer.empty')"
        :body="t('viewer.emptyBody')"
      />

      <div v-else class="markdown">
        <!-- What is true of the whole document, not of one page. Always rendered, empty or
             not, because grid auto-placement would otherwise put the pane in this row.
             Banner and progress can hold at once — a page can fail while the rest is still
             parsing, and the failure must not silence the live progress. -->
        <div class="doc-notes">
          <UiBanner v-if="reconvertNote">{{ reconvertNote }}</UiBanner>
          <UiBanner v-if="failedPages.length" tone="error">
            {{
              t('viewer.degraded', {
                count: failedPages.length,
                pages: failedPages.map((entry) => entry.page).join(', '),
              })
            }}
          </UiBanner>
          <UiBanner v-if="contentError" tone="error">{{ contentError }}</UiBanner>
          <UiBanner v-if="saveError" tone="error">{{ saveError }}</UiBanner>
          <UiBanner v-if="notesError" tone="error">{{ notesError }}</UiBanner>
          <UiBanner v-if="notice" tone="warn">
            {{ notice }}
            <template #actions>
              <UiButton variant="ghost" size="xs" icon-only :label="t('common.close')" @click="notice = null">
                <template #icon><UiIcon name="close" /></template>
              </UiButton>
            </template>
          </UiBanner>
          <!-- The parse is still running; pages below are what exists so far
               (docs/api.md § Partial results). -->
          <div v-if="partial" class="parsing-note">
            <UiSpinner />
            <span>{{ progress }}</span>
          </div>
        </div>

        <!-- The document pane and, either side of it, the cards the header toggles. -->
        <div ref="columnsBox" class="columns">
          <!-- Notes: a card at the document's left, its head the name and a close, then
               the same in-place editor over the whole file, always open (docs/web.md
               § Notes). The grip on its right edge resizes it, and a drag past half its
               minimum hides it until the drag ends. -->
          <template v-if="notesMounted">
            <!-- On a phone a pane, its head not drawn; elsewhere a card, and on a tablet one
                 behind the agent keeps its box out of sight (docs/web.md § Result viewer, *On a
                 phone and a tablet*). -->
            <aside
              v-show="!grips.notes.hidden.value"
              :id="`${uid}-pane-notes`"
              class="notes card"
              :class="{ away: !notesShown }"
              :style="{ '--column-width': `${columnWidth.notes.value}px` }"
              :role="paneTabs.length ? 'tabpanel' : undefined"
              :aria-labelledby="paneTabs.length ? `${uid}-tab-notes` : undefined"
              :aria-label="paneTabs.length ? undefined : t('viewer.notesLabel')"
              :inert="!notesShown"
              @pointerdown="onSurfacePointerDown"
              @focusin="front = 'notes'"
            >
              <header v-if="!phone" class="card-head">
                <h3 class="card-title">{{ t('viewer.notesLabel') }}</h3>
                <UiButton variant="ghost" icon-only :label="t('viewer.closeNotes')" @click="notesOpen = false">
                  <template #icon><UiIcon name="panel-left-close" /></template>
                </UiButton>
              </header>
              <!-- The notes and, over them, their selection toolbar — positioned against this
                   box, never laid out in the scroller (docs/web.md § Editing, *The notes have
                   it too*). -->
              <div ref="notesBody" class="notes-body">
                <div class="notes-view md-side" @click="onNotesClick" @scroll.passive="repositionToolbar">
                  <RichEditor
                    ref="notesEditor"
                    variant="notes"
                    :source="notes"
                    :placeholder="t('viewer.notesPlaceholder')"
                    :label="t('viewer.notesLabel')"
                    :links="notesLinks"
                    :figures="editorFigures"
                    :images="notesImages"
                    blocks
                    @change="onNotesChange"
                    @ask="onNotesAsk"
                    @note="showNote($event, false)"
                  />
                </div>
                <ViewerToolbar
                  v-if="toolbar?.where === 'notes'"
                  :first="toolbar.first"
                  :last="toolbar.last"
                  :bounds="toolbar.bounds"
                  :coarse="coarse"
                  :skills="[]"
                  :quote="false"
                  solid
                  @ask="onNotesToolbarAction('ask')"
                  @copy="onNotesToolbarAction('copy')"
                />
              </div>
            </aside>
            <div
              v-if="cardsShown.notes"
              class="column-grip"
              :class="{ dragging: grips.notes.dragging.value }"
              role="separator"
              tabindex="0"
              aria-orientation="vertical"
              :aria-label="t('viewer.resizeNotes')"
              :aria-valuenow="columnWidth.notes.value"
              :aria-valuemin="COLUMN_WIDTHS.notes.min"
              :aria-valuemax="columnMax('notes')"
              v-bind="grips.notes.handlers"
            />
          </template>

          <!-- What floats over the document — the find bar, the outline, the toolbar, the
               pieces at its foot — is positioned against this, never laid out in it. -->
          <div
            :id="`${uid}-pane-document`"
            ref="paneEl"
            class="pane"
            :class="{ away: !documentShown }"
            :role="paneTabs.length ? 'tabpanel' : undefined"
            :aria-labelledby="paneTabs.length ? `${uid}-tab-document` : undefined"
            :inert="!documentShown"
            @keydown.capture="onPaneKey"
            @pointerdown="onSurfacePointerDown"
            @dragover="onPaneDragOver"
            @drop="onPaneDrop"
          >
            <MdFind
              v-if="findOpen"
              ref="find"
              class="doc-find"
              :scroller="scroller"
              @close="findOpen = false"
              @expand="onFindExpand"
            />

            <div
              ref="scroller"
              class="document"
              :class="{ 'locate-fading': locateFading }"
              :data-margin="paperMargin"
              @copy="onCopy"
              @mousedown.capture="forgetPress"
              @mouseup="editable && onBlockClick()"
              @pointerdown.capture="onDocumentPointerDown"
              @pointermove="onDocumentPointerMove"
              @pointerleave="onDocumentPointerLeave"
              @focusin="onDocumentFocusIn"
              @focusout="onDocumentFocusOut"
              @scroll="onDocumentScroll"
            >
              <!-- Keyed by position: a document can repeat a page number (a marker the reader
                   typed is a page like any parsed one). -->
              <section
                v-for="(blocks, pageIndex) in pageBlocks"
                :key="pageIndex"
                class="page"
              >
                <article class="prose">
                  <!-- Every block is edited in place: clicked, it becomes a rich editor drawn
                       exactly as it was read, caret where the click landed; left, it renders
                       again (docs/web.md § Editing). Read-only until the copy has loaded. The
                       viewer's own controls among the blocks — the handle, the chevron, the
                       fold note, a backlink marker — are `data-chrome`: copy, find and the
                       agent's selection pass over them. -->
                  <div
                    v-for="({ block, key }, index) in blocks"
                    :key="index"
                    class="block"
                    :class="{
                      editable: editable && block.kind !== 'comment',
                      open: isEditing(pageIndex, index),
                      flash: flashed === key,
                      'flash-fade': fading === key,
                      selected: selectedKeys.has(key),
                      folded: folds.hidden.has(key),
                      moving: dragKeys.has(key),
                    }"
                    :data-kind="block.kind"
                    :tabindex="blockTabindex(block, pageIndex, index)"
                    :data-block="key"
                    :hidden="isHeldByEditor(pageIndex, index) || folds.hidden.has(key)"
                    @mousedown="editable && onBlockPress($event, pageIndex, index)"
                    @keydown="onBlockKey"
                  >
                    <ViewerBlockHandle
                      v-if="block.kind !== 'comment'"
                      :block-key="key"
                      :block="block"
                      :state="handleState"
                      @press="onHandleClick"
                      @drag-start="onHandleDragStart"
                      @drag-end="endDrag"
                    />
                    <button
                      v-if="isHeading(block)"
                      type="button"
                      class="block-chevron"
                      :class="{ shut: folds.counts.has(key) }"
                      data-chrome
                      :tabindex="editable ? -1 : 0"
                      :aria-label="t(folds.counts.has(key) ? 'viewer.fold.expand' : 'viewer.fold.collapse')"
                      :aria-expanded="folds.counts.has(key) ? 'false' : 'true'"
                      @pointerdown.stop
                      @mousedown.stop
                      @mouseup.stop
                      @click.stop="toggleFold(key)"
                    >
                      <UiIcon :name="folds.counts.has(key) ? 'chevron-right' : 'chevron-down'" />
                    </button>
                    <template v-if="isEditing(pageIndex, index)">
                      <RichEditor
                        v-if="RICH_KINDS.has(block.kind)"
                        :ref="setBlockEditor"
                        :key="editorKey"
                        :source="editorSource"
                        :caret="editorCaret"
                        :label="t('viewer.blockSource')"
                        :on-navigate="navigateFrom"
                        :on-merge="mergeBack"
                        :skills="slashSkills"
                        :figures="editorFigures"
                        :images="blockImages"
                        @change="onEditorChange"
                        @leave="leaveEditor"
                        @slash-open="loadSkills"
                        @run-skill="runSkill"
                      />
                      <!-- A figure or an image: the picture stays a picture, its caption is
                           edited as a line of text under it. -->
                      <div v-else-if="block.kind === 'fig' || block.kind === 'img'" class="figure-edit">
                        <MdBlock
                          :block="{ ...block, caption: null }"
                          :figure-url="figureUrl(block)"
                          :figure-note="figureNote(block)"
                          :figure-original="original !== null"
                          @figure-error="onFigureError(block)"
                          @figure-original="showFigureInOriginal(key)"
                        />
                        <RichEditor
                          :ref="setBlockEditor"
                          :key="editorKey"
                          class="caption-editor"
                          :source="editorSource"
                          :caret="editorCaret"
                          :placeholder="t('viewer.captionPlaceholder')"
                          :label="t('viewer.captionSource')"
                          single-line
                          :on-navigate="navigateFrom"
                          @change="onEditorChange"
                          @leave="leaveEditor"
                        />
                      </div>
                      <!-- A contents page has no rich-text form: its lines, in the prose face. -->
                      <textarea
                        v-else
                        :ref="setLineEditor"
                        v-model="draft"
                        class="block-editor"
                        :rows="lineEditorRows"
                        :aria-label="t('viewer.blockSource')"
                        spellcheck="false"
                        @blur="leaveEditor('blur')"
                        @keydown="onLineEditorKey"
                      />
                    </template>
                    <MdBlock
                      v-else
                      :block="block"
                      :figure-url="figureUrl(block)"
                      :figure-note="figureNote(block)"
                      :figure-original="original !== null"
                      @figure-error="onFigureError(block)"
                      @figure-original="showFigureInOriginal(key)"
                    />
                    <!-- What a collapsed section hides, named for what pressing it does. -->
                    <button
                      v-if="folds.counts.get(key)"
                      type="button"
                      class="fold-note"
                      data-chrome
                      :aria-label="t('viewer.fold.expandNote', { n: folds.counts.get(key) }, folds.counts.get(key) ?? 0)"
                      @pointerdown.stop
                      @mousedown.stop
                      @mouseup.stop
                      @click.stop="expandFromNote(key)"
                    >
                      {{ t('viewer.fold.note', { n: folds.counts.get(key) }, folds.counts.get(key) ?? 0) }}
                    </button>
                    <!-- A passage the notes quote ends here (docs/web.md § Notes, *Backlink
                         markers*): no tab stop — the block menu is the keyboard's route. -->
                    <button
                      v-if="editable && markers.has(key)"
                      type="button"
                      class="block-marker"
                      data-chrome
                      tabindex="-1"
                      :aria-label="t('viewer.block.excerpt')"
                      :title="t('viewer.block.excerpt')"
                      @pointerdown.stop
                      @mousedown.stop
                      @mouseup.stop
                      @click.stop="onMarkerClick(key)"
                    >
                      <UiIcon name="quote" />
                    </button>
                  </div>
                </article>
              </section>

              <!-- A document with no block left to draw — none at all, or only comments, which
                   draw as nothing — keeps one way back in (docs/web.md § Editing): an editor
                   past the last page's last block, or the control that opens one. With nothing
                   drawn, any open editor is that one. A page a move or a delete emptied draws
                   nothing — the blocks around it are the way in. -->
              <section v-if="editable && !rows.length" class="page">
                <article class="prose">
                  <RichEditor
                    v-if="editing"
                    :ref="setBlockEditor"
                    :key="editorKey"
                    :source="editorSource"
                    :caret="editorCaret"
                    :placeholder="t('viewer.blockPlaceholder')"
                    :label="t('viewer.blockSource')"
                    :skills="slashSkills"
                    :figures="editorFigures"
                    :images="blockImages"
                    @change="onEditorChange"
                    @leave="leaveEditor"
                    @slash-open="loadSkills"
                    @run-skill="runSkill"
                  />
                  <button v-else type="button" class="block-add" @click="startNewBlock()">
                    {{ t('viewer.blockAdd') }}
                  </button>
                </article>
              </section>

              <!-- Where the next page will land, while the parse is still running. -->
              <section v-if="partial" class="page" aria-hidden="true">
                <UiSkeleton class="page-skeleton" :rows="4" />
              </section>
            </div>

            <ViewerOutline
              v-if="showOutline"
              :entries="outline"
              :current="currentHeading"
              :room="outlineRoom"
              :panel-height="outlinePanelHeight"
              :actions="editable"
              :translate="translateSkill"
              @jump="jumpToHeading"
              @translate="askAboutHeading($event, true)"
              @context="askAboutHeading($event, false)"
            />

            <ViewerToolbar
              v-if="toolbar?.where === 'document' && tab === 'markdown'"
              :first="toolbar.first"
              :last="toolbar.last"
              :bounds="toolbar.bounds"
              :coarse="coarse"
              :skills="toolbarSkills"
              @ask="onToolbarAction('ask')"
              @quote="onToolbarAction('quote')"
              @copy="onToolbarAction('copy')"
              @skill="onToolbarSkill"
            />

            <!-- Where a dragged block would land. -->
            <DropLine v-if="dropLine" :line="dropLine" />

            <PaneFoot
              v-if="tab === 'markdown'"
              ref="paneFoot"
              :hint="showHint"
              :back="wayBack?.label ?? null"
              :note="documentShown ? statusNote : null"
              @back="goBack"
              @view="viewNoted"
              @undo="stepUndo('undo', false)"
              @hold="holdNote"
            />

            <!-- The drag's picture, written as the drag starts; never seen in place. -->
            <DragCard ref="dragCard" />
          </div>

          <!-- The agent's thread about this document (docs/web.md § The agent panel). -->
          <div
            v-if="agentMounted && cardsShown.agent"
            class="column-grip"
            :class="{ dragging: grips.agent.dragging.value }"
            role="separator"
            tabindex="0"
            aria-orientation="vertical"
            :aria-label="t('viewer.resizeAgent')"
            :aria-valuenow="columnWidth.agent.value"
            :aria-valuemin="COLUMN_WIDTHS.agent.min"
            :aria-valuemax="columnMax('agent')"
            v-bind="grips.agent.handlers"
          />
          <aside
            v-if="agentMounted && documentId !== null"
            v-show="!grips.agent.hidden.value"
            :id="`${uid}-pane-agent`"
            class="agent card"
            :class="{ away: !agentShown }"
            :style="{ '--column-width': `${columnWidth.agent.value}px` }"
            :role="paneTabs.length ? 'tabpanel' : undefined"
            :aria-labelledby="paneTabs.length ? `${uid}-tab-agent` : undefined"
            :aria-label="paneTabs.length ? undefined : t('chat.panel')"
            :inert="!agentShown"
            @focusin="front = 'agent'"
          >
            <ChatPanel
              ref="chatPanel"
              :document-id="documentId"
              :document-selection="documentSelection"
              :document-index="documentIndex"
              :current-section="currentSection"
              :closable="!phone"
              @changed="loadContent()"
              @filed="emit('filed')"
              @locate="locateSection"
              @to-notes="addToNotes"
              @close="closeAgent"
              @running="agentRunning = $event"
            />
          </aside>

          <!-- A phone's status note while Notes or Agent shows: over that pane, not under the
               hidden text (docs/web.md § Result viewer, *On a phone and a tablet*). -->
          <PaneFoot
            v-if="phone && !documentShown && statusNote"
            ref="noteFoot"
            class="pane-note"
            :hint="false"
            :back="null"
            :note="statusNote"
            @view="viewNoted"
            @undo="stepUndo('undo', false)"
            @hold="holdNote"
          />

          <!-- One polite region for the notes, the selection's count and a drag's target —
               outside every pane, none of which a phone's switch can make inert. -->
          <p class="sr-only" role="status" aria-live="polite">{{ liveText }}</p>
        </div>
      </div>
    </div>

    <!-- The block menu and the toolbar's skills: the viewer's own, so a toolbar or a handle
         going away does not take its menu with it. -->
    <UiContextMenu
      v-if="blockMenu"
      :at="blockMenu.at"
      :items="blockMenu.items"
      :label="t('viewer.block.menu')"
      :header="blockMenu.header"
      :focus-first="blockMenu.fromKey"
      @select="onBlockMenuSelect"
      @close="onBlockMenuClose"
    />
  </UiModal>
</template>

<style scoped>
.body {
  min-width: 0;
  min-height: 0;
  height: 100%;
  overflow: hidden;
}

/* The states that replace the document rather than sitting inside it. */
.state {
  margin: var(--space-6);
}

/* The filename, centred between the back button and the capsule. */
.doc-head {
  display: flex;
  align-items: baseline;
  justify-content: center;
  gap: var(--space-3);
  min-width: 0;
}

.doc-title {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: var(--display-xs);
  font-weight: var(--weight-semibold);
  letter-spacing: -0.01em;
}

/* Drawn only when a save failed — the danger colour, beside the title; every other state is
   in the live region and nowhere on screen. */
.save-state {
  flex-shrink: 0;
  color: var(--danger);
  font-size: var(--text-xs);
  white-space: nowrap;
}

/* --- Markdown view -------------------------------------------------------- */

/* The head band always has its own row, even when it is empty: a warning about the whole
   document and the live progress note push the pane down rather than scrolling away inside
   it. The find bar sits inside the pane instead (see `.pane`). */
.markdown {
  display: grid;
  /* `minmax(0, 1fr)` and not the implicit `auto` track it would otherwise get: an auto
     column is sized by its content, so the widest line in the document would stretch the
     pane — and with it the dialog — past the window instead of scrolling inside it. */
  grid-template-columns: minmax(0, 1fr);
  grid-template-rows: auto minmax(0, 1fr);
  min-height: 0;
  height: 100%;
}

/* The notes card, the pane and the agent card, side by side. The cards take their width
   from the pane and never float over it; closing one gives the width back (docs/web.md
   § Notes). */
.columns {
  position: relative;
  display: flex;
  min-width: 0;
  min-height: 0;
}

/* The positioning context for everything that floats over the document. */
.pane {
  position: relative;
  display: grid;
  flex: 1 1 auto;
  min-height: 0;
  min-width: 0;
}

.doc-notes {
  display: grid;
  gap: var(--space-2);
  padding-inline: var(--space-4);
}

.doc-notes:not(:empty) {
  padding-bottom: var(--space-3);
}

/* A fact about the whole document — it is still growing: a quiet capsule under the header. */
.parsing-note {
  display: flex;
  align-items: center;
  justify-self: center;
  gap: var(--space-2);
  height: var(--control-height-sm);
  padding: 0 var(--space-4);
  border-radius: var(--radius-full);
  background: var(--fill-weak);
  color: var(--muted);
  font-size: var(--text-xs);
}

/* Top right of the pane, over the document's margin. */
.doc-find {
  position: absolute;
  top: var(--space-4);
  right: var(--space-6);
  z-index: 3;
  width: min(400px, calc(100% - var(--space-12)));
}

/* One continuous scroll of the whole document: a reader comparing two pages should not have
   to click between them. The scrollbar is hidden on this region, as on the two columns
   beside it; it still scrolls. The located passage's wash fades by this property (below).
   `--page-width` is the column's share of the pane, the rest being the body margins the
   reader chose in Settings (docs/web.md § Body margins): 70% until chosen. */
.document {
  --block-heading: var(--display-lg);
  --block-subheading: var(--display-sm);
  --block-text: var(--text-read);
  --block-text-sm: var(--text-read-sm);
  --page-width: 70%;

  min-width: 0;
  min-height: 0;
  overflow: auto;
  overscroll-behavior: contain;
  padding: var(--space-7) var(--space-10) var(--space-12);
  scrollbar-width: none;
  /* Text scrolling up under the header fades out rather than being cut at a line. A mask,
     so it is the text's own alpha and works over any surface. */
  -webkit-mask-image: linear-gradient(to bottom, transparent, black var(--space-6));
  mask-image: linear-gradient(to bottom, transparent, black var(--space-6));
  transition: --locate-fade var(--duration-slow) var(--ease);
}

.document::-webkit-scrollbar {
  display: none;
}

.document.locate-fading {
  --locate-fade: 1;
}

/* None: the whole pane, with the side padding the stacked layout keeps — and its one gutter
   slot for a heading's chevron and handle (Phone and tablet, below). */
.document[data-margin='none'] {
  --page-width: 100%;
  padding-inline: var(--space-8);
}

.document[data-margin='narrow'] {
  --page-width: 85%;
}

.document[data-margin='wide'] {
  --page-width: 55%;
}

.document[data-margin='widest'] {
  --page-width: 40%;
}

/* The column, centered in the pane. The page boundary carries no rule and no label: it is
   the grouping the data has, not a division the reader is asked to see, so consecutive pages
   are separated by exactly the gap the blocks inside one page already keep. */
.page {
  width: var(--page-width);
  margin-inline: auto;
}

.page + .page {
  margin-top: 18px;
}

.prose {
  display: flex;
  flex-direction: column;
  gap: 20px;
  /* A run longer than the column — a URL, an identifier in inline code, a long word — breaks
     where it has to: the scroller never gets a sideways overflow, which a touch screen would
     pan with the whole column (docs/web.md § Body margins). Code, formulas and tables keep
     their lines and scroll in their own boxes. */
  overflow-wrap: anywhere;
}

/* A block is a click target only when there is a document to write to; the cursor says
   so, and nothing else does — a hover fill on every paragraph would make reading noisy.
   It is the positioning context for its own controls, which sit in the gutters beside it.
   Never given a `display`: hidden blocks are `[hidden]`, which an author `display` outranks.
   `--first-line` is the height of its first line, which the handle and the chevron centre
   on, and of its last, beside which a marker sits. */
.block {
  --first-line: calc(var(--block-text) * 1.75);

  position: relative;
  min-width: 0;
}

.block[data-kind='h2'] {
  --first-line: calc(var(--block-heading) * 1.2);
}

.block[data-kind='h3'] {
  --first-line: calc(var(--block-subheading) * 1.3);
}

.block[data-kind='code'],
.block[data-kind='math'] {
  --first-line: calc(var(--block-text-sm) * 1.7);
}

.block[data-kind='table'] {
  --first-line: 32px;
}

.block[data-kind='fig'],
.block[data-kind='img'] {
  --first-line: 24px;
}

/* A heading an answer's section link led to, a located passage's block where the browser
   has no highlights, a block link's block: the accent's wash for a moment, spread past the
   text so it reads as a place rather than a highlight (docs/web.md § The agent panel). The
   wash is a layer behind the block, so the spread moves nothing, and only its background
   changes — in, and back out as the block fades. */
.block.flash,
.block.flash-fade,
.block.selected {
  isolation: isolate;
}

.block.flash::before,
.block.flash-fade::before {
  content: '';
  position: absolute;
  inset: calc(-1 * var(--space-2));
  z-index: -1;
  border-radius: var(--radius);
  background: var(--accent-wash);
  pointer-events: none;
  transition: background var(--duration-slow) var(--ease);
}

.block.flash-fade::before {
  background: transparent;
}

@starting-style {
  .block.flash::before {
    background: transparent;
  }
}

/* Selected whole blocks (docs/web.md § Editing, *Keyboard block selection*): the same kind of
   layer, 4px past the block above and below and 6px to each side, so the text does not move. */
.block.selected:not(.flash, .flash-fade)::before {
  content: '';
  position: absolute;
  inset: -4px -6px;
  z-index: -1;
  border-radius: var(--radius);
  background: var(--block-selected);
  pointer-events: none;
}

/* In the air, the moving blocks stay where they were, faded, so the reader sees what they
   picked up. */
.block.moving {
  opacity: 0.4;
}

.block.editable {
  cursor: text;
}

.block.editable:focus-visible {
  outline-offset: 6px;
}

/* A block's gutter controls — the handle, a heading's chevron, a backlink marker: one 24px
   square each, over the block's text. */
.block-handle,
.block-chevron,
.block-marker {
  position: absolute;
  z-index: 1;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border-radius: var(--radius);
  color: var(--faint);
  transition:
    background var(--duration-fast) var(--ease),
    color var(--duration-fast) var(--ease);
}

/* The handle: in the gutter left of the block's first line, 4px from the text (docs/web.md
   § Editing, *The block handle and its menu*). Drawn only where it can be used now. */
.block-handle {
  top: calc((var(--first-line) - 24px) / 2);
  left: -28px;
  cursor: grab;
}

.block-handle:hover {
  background: var(--rail-active);
}

.block-handle.on {
  background: var(--rail-active);
  color: var(--ink);
}

.block-handle:focus-visible {
  outline-offset: 0;
}

.block-handle > :deep(svg) {
  width: 16px;
  height: 16px;
}

/* A heading's handle sits beyond its chevron. */
.document .block[data-kind='h2'] > .block-handle,
.document .block[data-kind='h3'] > .block-handle {
  left: -56px;
}

/* The chevron, in the gutter just left of the heading's text: drawn on hover or focus within
   the heading, always on a touch screen and always while collapsed, so a fold is never
   invisible. Hidden by opacity, so it keeps its place in the tab order while the copy is
   read-only. */
.block-chevron {
  top: calc((var(--first-line) - 24px) / 2);
  left: -28px;
  padding: 0;
  border: 0;
  background: transparent;
  opacity: 0;
  cursor: pointer;
  transition:
    opacity var(--duration-fast) var(--ease),
    background var(--duration-fast) var(--ease),
    color var(--duration-fast) var(--ease);
}

.block:hover > .block-chevron,
.block:focus-within > .block-chevron,
.block-chevron.shut,
.block-chevron:focus-visible {
  opacity: 1;
}

.block-chevron:hover {
  background: var(--rail);
  color: var(--ink);
}

.block-chevron > :deep(svg) {
  width: 16px;
  height: 16px;
}

@media (hover: none) {
  .block-chevron {
    opacity: 1;
  }
}

/* Under a collapsed heading: what it hides, as a quiet line that is itself the way back in. */
.fold-note {
  display: block;
  margin-top: var(--space-1);
  padding: 0;
  border: 0;
  background: transparent;
  color: var(--faint);
  font-size: var(--text-sm);
  text-align: left;
  cursor: pointer;
  transition: color var(--duration-fast) var(--ease);
}

.fold-note:hover {
  color: var(--ink);
}

/* A backlink marker, in the right gutter beside the block's last line. */
.block-marker {
  right: -28px;
  bottom: calc((var(--first-line) - 24px) / 2);
  padding: 0;
  border: 0;
  background: transparent;
  cursor: pointer;
}

.block-marker:hover {
  background: var(--rail-active);
  color: var(--ink);
}

.block-marker > :deep(svg) {
  width: 14px;
  height: 14px;
}

/* The way back into an emptied document: a quiet text control in the measure a block had. */
.block-add {
  display: block;
  width: 100%;
  padding: var(--space-2) var(--space-3);
  border: 1px dashed var(--line-strong);
  border-radius: var(--radius);
  background: transparent;
  color: var(--muted);
  font: inherit;
  text-align: left;
  cursor: text;
}

.block-add:hover,
.block-add:focus-visible {
  color: var(--ink);
  border-color: var(--accent);
}

/* A contents page's lines, in the prose face and the measure the rendered block had: no
   box, no ring — the block is the same block with a caret in it. It grows with its lines
   rather than scrolling. */
.block-editor {
  display: block;
  width: 100%;
  min-width: 0;
  padding: 0;
  border: 0;
  background: transparent;
  color: var(--ink-soft);
  font-size: var(--text-read);
  line-height: 1.75;
  resize: none;
}

.block-editor:focus-visible {
  outline: none;
}

/* A figure open for its caption: the crop as it was, the caption editor where the caption
   sits, in the caption's own face. */
.figure-edit {
  text-align: center;
}

.caption-editor {
  --block-text: var(--text-xs);

  margin-top: var(--space-2);
}

.caption-editor :deep(.md-p) {
  color: var(--faint);
  line-height: 1.6;
  text-align: center;
}

/* Where the next page will land while the parse runs. */
.page-skeleton {
  width: 100%;
}

/* --- The cards and their grips ----------------------------------------------- */

/* The grip between a card and the document, which resizes the card (docs/web.md § Column
   widths): the whole 16px gap is the hit area. It stops where the card does. */
.column-grip {
  flex: 0 0 var(--space-4);
  margin-bottom: var(--space-4);
}

/* A card floats beside the document, inset from the window's edges as the sidebar is: the
   glass pane, the card's radius, its head and then what it holds (docs/web.md § Design
   system, *Glass is for what floats*). */
.card {
  display: flex;
  flex: 0 0 var(--column-width);
  flex-direction: column;
  min-width: 0;
  min-height: 0;
  margin-bottom: var(--space-4);
  overflow: hidden;
  border-radius: var(--radius-card);
  background: var(--glass-pane);
  -webkit-backdrop-filter: var(--glass-blur);
  backdrop-filter: var(--glass-blur);
  box-shadow: var(--shadow-pane);
}

@supports not (backdrop-filter: blur(1px)) {
  .card {
    background: var(--rail);
  }
}

.card-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: var(--space-2);
  flex-shrink: 0;
  height: 56px;
  padding: 0 10px 0 var(--space-5);
}

.card-title {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: var(--display-xs);
  font-weight: var(--weight-semibold);
  letter-spacing: -0.01em;
}

.card-head :deep(.btn) {
  color: var(--muted);
}

/* --- Notes card ----------------------------------------------------------- */

/* The notes at the UI scale: a margin beside the document, not a second document. */
.notes {
  --column-width: 320px;
  --block-heading: var(--display-2xs);
  --block-subheading: var(--text-base);
  --block-text: var(--text-sm);
  --block-text-sm: var(--text-xs);
  --rich-gap: var(--space-3);

  margin-left: var(--space-4);
}

/* The notes under the card's head, which their selection toolbar is positioned against. */
.notes-body {
  position: relative;
  display: flex;
  flex: 1 1 auto;
  flex-direction: column;
  min-height: 0;
}

/* The whole card under its head is the notes: a click below the last line still writes. The
   left padding is the gutter the blocks' handles sit in (docs/web.md § Notes). */
.notes-view {
  flex: 1 1 auto;
  min-height: 0;
  width: 100%;
  padding: var(--space-1) var(--space-5) var(--space-8) var(--space-8);
  overflow: auto;
  overscroll-behavior: contain;
  scrollbar-width: none;
  cursor: text;
}

.notes-view::-webkit-scrollbar {
  display: none;
}

.notes-view :deep(.md-p),
.notes-view :deep(.md-list) {
  line-height: 1.65;
}

/* --- Agent card ----------------------------------------------------------- */

.agent {
  --column-width: 360px;

  margin-right: var(--space-4);
}

/* --- Original view -------------------------------------------------------- */

/* The original fills what the notes over it leave: a failed parse's failure, nothing
   otherwise. The column is held to the body's width, so a PDF or an image zoomed wider than
   the window scrolls sideways in its own pane rather than widening the grid: the PDF's or the
   image's pane is the row. */
.original-view {
  position: relative;
  display: grid;
  grid-template-rows: auto minmax(0, 1fr);
  grid-template-columns: minmax(0, 1fr);
  height: 100%;
  min-height: 0;
}

/* --- Phone and tablet (docs/web.md § Result viewer, *On a phone and a tablet*) --------------- */

/* A percentage column needs a floor: under 900px the chosen share of the pane is a gutter wider
   than the text it frames, so the column is the whole pane. The gutter is the 40px padding:
   room for a handle or a chevron, not both, so a heading's two take turns in one slot. */
.body:is(.phone, .tablet) .page,
.body:is(.phone, .tablet) .page-skeleton {
  width: 100%;
}

/* One gutter slot for a heading, here and under the None margin: its chevron, or its handle
   while the heading is open in its editor, selected, moving or has its menu open — how a touch
   screen reaches a handle anyway (docs/web.md § Result viewer, *Outline, collapse and the way
   back*). */
:is(.body:is(.phone, .tablet) .document, .document[data-margin='none']) .block[data-kind='h2'] > .block-handle,
:is(.body:is(.phone, .tablet) .document, .document[data-margin='none']) .block[data-kind='h3'] > .block-handle {
  left: -28px;
}

:is(.body:is(.phone, .tablet) .document, .document[data-margin='none']) .block:is([data-kind='h2'], [data-kind='h3']):not(.open, .selected, .moving) > .block-handle:not(.on) {
  display: none;
}

:is(.body:is(.phone, .tablet) .document, .document[data-margin='none']) .block:is(.open, .selected, .moving) > .block-chevron,
:is(.body:is(.phone, .tablet) .document, .document[data-margin='none']) .block-handle.on ~ .block-chevron {
  display: none;
}

/* A tablet's card behind the one in front, or an agent kept from a phone and not open: its box
   kept — its scroll, its thread following an answer — out of the flow and out of sight. */
.body:not(.phone) .card.away {
  position: absolute;
  top: 0;
  bottom: 0;
  visibility: hidden;
}

.body:not(.phone) .notes.away {
  left: 0;
}

.body:not(.phone) .agent.away {
  right: 0;
}

/* A phone: the three panes in one cell, one shown — the others hidden, never out of layout,
   so everything that measures them still can. A pane is the page: no card surface. */
.body.phone .columns {
  display: grid;
  grid-template: minmax(0, 1fr) / minmax(0, 1fr);
}

.body.phone .columns > .pane,
.body.phone .columns > .card {
  grid-area: 1 / 1;
}

.body.phone .away {
  visibility: hidden;
}

/* The status note over Notes or Agent stands under the header: the agent's composer holds the
   pane's foot. */
.columns > .pane-note {
  top: var(--space-3);
  bottom: auto;
}

.body.phone .card {
  margin: 0;
  border-radius: 0;
  background: var(--paper);
  -webkit-backdrop-filter: none;
  backdrop-filter: none;
  box-shadow: none;
}

/* The side padding is the gutter's room: a handle or a chevron on the left, a backlink marker
   on the right. */
.body.phone .document {
  padding: var(--space-7) var(--space-8) var(--space-10);
}

.body.phone .doc-find {
  right: var(--space-4);
  width: calc(100% - var(--space-8));
}

/* The notes as a pane are read, not glanced at beside the text: the document's sizes. */
.body.phone .notes {
  --block-text: var(--text-read);
  --block-text-sm: var(--text-read-sm);
  --rich-gap: var(--space-4);
}

.body.phone .notes-view {
  padding: var(--space-6) var(--space-8) var(--space-10);
}

/* The side column's three heading levels, scaled with its text to the reading size. */
.body.phone .notes-view :deep(.md-h2[data-level='1']) {
  font-size: var(--display-md);
}

.body.phone .notes-view :deep(.md-h2:not([data-level='1'])) {
  font-size: var(--display-sm);
}

.body.phone .notes-view :deep(.md-h3) {
  font-size: var(--text-read);
}

/* The phone's header: the filename over the switch, between the back button and More. */
.phone-head {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 2px;
  min-width: 0;
}

/* A phone on its side has width to spare and little height: one line. */
@media (max-height: 500px) {
  .phone-head {
    flex-direction: row;
    gap: var(--space-3);
  }
}

.phone-name {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: var(--space-2);
  max-width: 100%;
  min-width: 0;
  min-height: 22px;
}

.phone-title {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: var(--text-sm);
  font-weight: var(--weight-semibold);
  /* No tracking, as the file viewer's compact title (docs/media-viewer.md § The shell): an h2
     otherwise takes the headings' tight tracking. */
  letter-spacing: normal;
}

/* The segments keep the track's whole height as what a finger presses. */
.phone-head .panes :deep(.segment) {
  position: relative;
  padding: 0 var(--space-3);
}

.phone-head .panes :deep(.segment)::before {
  content: '';
  position: absolute;
  inset: -4px 0;
}

.phone-head .panes :deep(.segment:disabled) {
  color: var(--faint);
  cursor: default;
}

.pane-dot {
  width: 7px;
  height: 7px;
  border-radius: var(--radius-full);
  background: var(--accent);
}
</style>

<style>
/* The located passage's wash (docs/web.md § Notes, *Locate*): the find highlight's accent,
   painted through the CSS Custom Highlight API and faded by a registered property the
   document transitions — where the browser animates a highlight's colour; elsewhere the wash
   simply ends. Global: a highlight is named for the whole page, not for a component. */
@property --locate-fade {
  syntax: '<number>';
  inherits: true;
  initial-value: 0;
}

::highlight(sightread-locate) {
  background-color: color-mix(in srgb, var(--find) calc((1 - var(--locate-fade)) * 100%), transparent);
}
</style>
