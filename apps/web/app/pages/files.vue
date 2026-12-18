<script setup lang="ts">
/**
 * The file library: the folder that is open, and a Trash (docs/web.md § Files).
 *
 * It works the way the desktop's file manager does — Finder's model, with ⌘ read as Ctrl off
 * Apple platforms — because that is the one model every reader already has. Each of these is
 * a decision rather than a detail:
 *
 *  - **One read.** `GET /api/library` returns the whole tree and the Trash, so opening a
 *    folder is a filter over data already in memory. There is no spinner between a click and
 *    a list.
 *  - **A click selects, a double click opens**, and every action takes the selection — the
 *    menus, Finder's keys, a drag. Nothing that can be undone asks first: Move to Trash is
 *    immediate, and ⌘Z takes back any file operation made here.
 *  - **Nothing pops up.** A new item and a rename are named in their row; only the two
 *    deletes nothing can undo ask, in a strip over the Trash's list.
 *  - **Uploading is a queue.** The server caps running jobs per user, so a five-file drop
 *    earns 429s if it fires at once. Files go up one at a time and a refusal is treated as
 *    back-pressure: the file waits and tries again. Every dropped file is a row from the
 *    moment it is dropped, well before the server knows about it.
 *  - **Polling, not streaming.** While anything is queued or running, the same one read
 *    repeats every couple of seconds and refreshes every row's status and progress at once.
 *
 * Nothing on this screen explains itself in prose: the drop target, the empty folder and
 * the menu items say what they are.
 */
import type { ComponentPublicInstance } from 'vue'
import type { LocationQueryRaw } from 'vue-router'
import {
  ApiRequestError,
  copyDocument,
  copyFolder,
  createDocument,
  createFolder,
  deleteDocument,
  deleteFolder,
  dismissReconvert,
  emptyTrash,
  getDocumentResult,
  getLibrary,
  restoreDocument,
  restoreFolder,
  trashDocument,
  trashFolder,
  updateDocument,
  updateFolder,
  uploadDocument,
  creditsRefusalOf,
  documentFiguresBase,
  documentExportUrl,
  documentFileUrl,
  documentImagesBase,
  documentOriginalUrl,
  downloadFile,
  putDocumentView,
  type CreditsRefusal,
  type DocumentView,
  type JobResult,
  type LibraryDocument,
  type LibraryFolder,
  type TrashedDocument,
  type TrashedFolder,
} from '~/lib/api'
import {
  carries,
  carriesFiles,
  claimDrag,
  dragClaim,
  droppedFiles,
  ROWS_DRAG_TYPE,
  setDropEffect,
} from '~/lib/dnd'
import { formatBytes, formatShortDateTime } from '~/lib/format'
import type { IconName } from '~/lib/icons'
import type { MenuFact, MenuItem, Point } from '~/lib/menu'
import {
  acceptsUpload,
  childFolders,
  DOCUMENT_NAME_MAX,
  FOLDER_NAME_MAX,
  documentGlyph,
  documentsIn,
  failedWithOriginal,
  folderPath,
  initialView,
  isPending,
  isReconverting,
  keyRange,
  originalKind,
  renameSelectionEnd,
  subtreeIds,
  typeAheadMatch,
  uploadCap,
  type FolderId,
  type LibraryPlace,
} from '~/lib/library'
import type { LibraryItem as Item, LibraryMove as Move, LibraryStep as Step } from '~/lib/steps'
import type { TableColumn } from '~/lib/table'

definePageMeta({ middleware: 'authed' })

/** How often the list re-reads itself while a parse is in flight. */
const POLL_MS = 2000
/** How long a file refused by the per-user job cap waits before trying again. */
const BACKOFF_MS = 3000
/** How long a row reached through `?document=`, or one the Agent changed, stays lit. */
const REVEAL_MS = 2400
/** How long a drag rests on a folder before the folder springs open under it. */
const SPRING_MS = 800
/** How long typed letters keep adding to the name being looked for. */
const TYPE_AHEAD_MS = 1000
/** How many file operations ⌘Z can take back. */
const UNDO_MAX = 50

const { t, locale } = useI18n()
const auth = useAuth()
const { resolve } = useApiError()
const { apple, label, matches } = useShortcuts()
const localePath = useLocalePath()
const kindLabel = useKindLabel()
const { data, pending, errorMessage, refresh } = useAuthedData(() => getLibrary())

const folders = computed<LibraryFolder[]>(() => data.value?.folders ?? [])
const documents = computed<LibraryDocument[]>(() => data.value?.documents ?? [])
const trash = computed(() => data.value?.trash ?? { folders: [], documents: [] })
const trashTotal = computed(() => trash.value.folders.length + trash.value.documents.length)

/** Which of the two tabs is showing. */
const view = ref<'files' | 'trash'>('files')

// --- where we are ----------------------------------------------------------

/**
 * The open folder and the open document live in the URL — `?folder=<id>`, `?doc=<id>` — so
 * Back and Forward walk them and a refresh or a pasted address opens the same place
 * (docs/web.md § Files). Anything that is not a positive id reads as none.
 */
const route = useRoute()
const router = useRouter()

function queryId(value: unknown): number | null {
  const id = typeof value === 'string' ? Number(value) : Number.NaN
  return Number.isInteger(id) && id > 0 ? id : null
}

/** The query the last navigation asked for, until it lands, and the navigations one after
 *  another: a navigation started before the previous one landed would cancel it, and one
 *  built from the route before it moved would undo it. */
let wantedQuery: LocationQueryRaw | null = null
let navigating: Promise<unknown> = Promise.resolve()

function writeQuery(patch: Record<string, string | undefined>, replace: boolean) {
  const query = { ...(wantedQuery ?? route.query), ...patch }
  wantedQuery = query
  navigating = navigating
    .then(() => (replace ? router.replace({ query }) : router.push({ query })))
    .finally(() => {
      if (wantedQuery === query) {
        wantedQuery = null
      }
    })
}

const currentFolder = ref<FolderId>(queryId(route.query.folder))
const crumbs = computed(() => folderPath(folders.value, currentFolder.value))
/** The large title: Home, then each folder down to the open one. */
const crumbPath = computed(() => [
  { id: null as FolderId, name: t('files.root') },
  ...crumbs.value.map((folder) => ({ id: folder.id as FolderId, name: folder.name })),
])

/** The folder in the URL: a new history entry, or the current one replaced when the folder
 *  went away on its own. */
function writeFolder(id: FolderId, replace = false) {
  if (queryId((wantedQuery ?? route.query).folder) === id) {
    return
  }
  writeQuery({ folder: id === null ? undefined : String(id) }, replace)
}

/** Back and Forward move the folder; the screen follows. */
watch(
  () => route.query.folder,
  (value) => {
    const id = queryId(value)
    if (id !== currentFolder.value) {
      currentFolder.value = id
      clearSelection()
    }
  },
)

/**
 * Open a folder. `select` is the row to select on arrival — the folder just left, when the
 * way there was up (Esc, ⌘↑, a crumb), so the keys go on from where the reader was.
 */
function openFolder(id: FolderId, select?: number) {
  currentFolder.value = id
  writeFolder(id)
  clearSelection()
  if (select !== undefined) {
    selectOnly(`folder-${select}`)
    scrollToRow(`folder-${select}`)
  }
}

/** Esc and ⌘↑: the folder above, with the one just left selected. */
function goUp() {
  const here = currentFolder.value
  if (here === null) {
    return
  }
  openFolder(folders.value.find((folder) => folder.id === here)?.parent_id ?? null, here)
}

/** A crumb opens its folder with the next folder of the path selected — the way back down. */
function openCrumb(id: FolderId) {
  const path = crumbs.value
  const index = id === null ? -1 : path.findIndex((crumb) => crumb.id === id)
  const below = path[index + 1]
  if (id === currentFolder.value) {
    return
  }
  openFolder(id, below?.id)
}

function showView(next: 'files' | 'trash') {
  if (view.value === next) {
    return
  }
  view.value = next
  confirming.value = null
  clearSelection()
}

/** ← and → between the two tabs, as a tab list is expected to. */
function onTabKeydown(event: KeyboardEvent) {
  if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') {
    return
  }
  event.preventDefault()
  showView(view.value === 'files' ? 'trash' : 'files')
  void nextTick(() => document.getElementById(`files-tab-${view.value}`)?.focus())
}

/**
 * `/files?document=<id>` — a link to a file (docs/web.md § Files). Read once and replaced
 * away, so a refresh or a later visit opens at the top level as usual. With
 * `&block=<anchor>` — a block's *Copy link to block* — the document opens too, scrolled to
 * that block.
 */
const revealId = queryId(route.query.document)
const revealBlock = typeof route.query.block === 'string' ? route.query.block : null
/** The rows lit for a moment, by key: the one a link pointed at, or those the Agent changed. */
const revealed = ref<ReadonlySet<string>>(new Set())
/** The block link's target, handed to the viewer only while it shows that document. */
const linkedBlock = ref<{ id: number; anchor: string } | null>(null)
let revealTimer: ReturnType<typeof setTimeout> | undefined
if (route.query.document !== undefined) {
  writeQuery({ document: undefined, block: undefined }, true)
}

if (revealId !== null) {
  // `once`: the first change of `data` is the first load; later polls must not pull the
  // reader back to this folder.
  watch(
    data,
    async (library) => {
      const target = library?.documents.find((row) => row.id === revealId)
      if (!target) {
        return
      }
      await revealDocument(target, true)
      if (revealBlock !== null) {
        linkedBlock.value = { id: target.id, anchor: revealBlock }
        void showResult(target)
      }
    },
    { once: true },
  )
}

/** Shows a document's row in the Files tab: its folder open — `replace` for a link read on
 *  arrival, which leaves no entry of its own — and the row lit, selected and scrolled to. */
async function revealDocument(row: LibraryDocument, replace: boolean) {
  showView('files')
  if (replace) {
    currentFolder.value = row.folder_id
    writeFolder(row.folder_id, true)
  } else if (currentFolder.value !== row.folder_id) {
    openFolder(row.folder_id)
  }
  light([`file-${row.id}`])
  await nextTick()
  selectOnly(`file-${row.id}`)
  document.querySelector('.contents tr.revealed')?.scrollIntoView({ block: 'center' })
}

/** Lights these rows for a moment — those the open folder shows; any other key lights nothing. */
function light(keys: string[]) {
  clearTimeout(revealTimer)
  revealed.value = new Set(keys)
  revealTimer = setTimeout(() => (revealed.value = new Set()), REVEAL_MS)
}

onBeforeUnmount(() => clearTimeout(revealTimer))

/** A folder deleted or trashed in another tab would otherwise leave this screen looking at
 *  nothing, and so would a `?folder` the library does not hold, Back to a folder trashed
 *  since included — checked whenever either moves, once there is a library. */
watch(
  [folders, currentFolder],
  ([list, here]) => {
    if (!data.value) {
      return
    }
    if (here !== null && !list.some((row) => row.id === here)) {
      currentFolder.value = null
      writeFolder(null, true)
    }
  },
)

// --- rows ------------------------------------------------------------------

/** A file being uploaded exists here before the server has heard of it. */
interface PendingUpload {
  localId: number
  name: string
  size: number
  folderId: FolderId
  file: File
  /** `waiting` covers both "not started" and "refused by the job cap, trying again". */
  state: 'waiting' | 'uploading'
}

type Row =
  | { kind: 'folder'; key: string; folder: LibraryFolder }
  | { kind: 'file'; key: string; document: LibraryDocument }
  | { kind: 'upload'; key: string; upload: PendingUpload }

/** A row of the Trash: an item trashed itself, never one inside a trashed folder. */
type TrashRow =
  | { kind: 'folder'; key: string; folder: TrashedFolder }
  | { kind: 'file'; key: string; document: TrashedDocument }

const queue = ref<PendingUpload[]>([])

/** Folders first, then files, then what is still going up — a file manager's order. */
const rows = computed<Row[]>(() => [
  ...childFolders(folders.value, currentFolder.value).map<Row>((folder) => ({
    kind: 'folder',
    key: `folder-${folder.id}`,
    folder,
  })),
  ...documentsIn(documents.value, currentFolder.value).map<Row>((document) => ({
    kind: 'file',
    key: `file-${document.id}`,
    document,
  })),
  ...queue.value
    .filter((upload) => upload.folderId === currentFolder.value)
    .map<Row>((upload) => ({ kind: 'upload', key: `upload-${upload.localId}`, upload })),
])

/** The latest first, folders and files together, as the Trash lists them. */
const trashRows = computed<TrashRow[]>(() =>
  [
    ...trash.value.folders.map<TrashRow>((folder) => ({ kind: 'folder', key: `folder-${folder.id}`, folder })),
    ...trash.value.documents.map<TrashRow>((document) => ({
      kind: 'file',
      key: `file-${document.id}`,
      document,
    })),
  ].sort((a, b) => trashedAt(b).localeCompare(trashedAt(a))),
)

function trashedAt(row: TrashRow): string {
  return row.kind === 'folder' ? row.folder.trashed_at : row.document.trashed_at
}

const columns = computed<TableColumn<Row>[]>(() => [
  { key: 'name', header: t('files.columnName') },
  { key: 'kind', header: t('files.columnKind'), width: '200px' },
  { key: 'size', header: t('files.columnSize'), numeric: true, width: '96px' },
  { key: 'added', header: t('files.columnAdded'), numeric: true, width: '148px' },
])

const trashColumns = computed<TableColumn<TrashRow>[]>(() => [
  { key: 'name', header: t('files.columnName') },
  { key: 'origin', header: t('files.columnOrigin'), width: '220px' },
  { key: 'size', header: t('files.columnSize'), numeric: true, width: '110px' },
  { key: 'trashed', header: t('files.columnTrashed'), numeric: true, width: '168px' },
])

/** A row's state after its name: `progress` while a counted parse runs, drawn as a bar. */
interface DocumentState {
  failed: boolean
  label: string
  progress?: { done: number; total: number }
}

/**
 * What a document that is not simply ready says after its name: a progress bar while its parse
 * runs with its pages counted, a spinner while it is otherwise in flight, the alert glyph when
 * it failed, each with the words its tooltip and accessible name carry; a ready document, and
 * a markdown document, say nothing (docs/web.md § Files).
 * A re-convert is what a parsed row says while it is on its way or failed: the version the
 * document has opens all the same.
 */
function documentState(document: LibraryDocument): DocumentState | null {
  const { reconvert } = document
  if (reconvert) {
    if (reconvert.status === 'failed') {
      return { failed: true, label: t('files.reconvertFailed') }
    }
    // Only a running re-convert has progress to draw: a queued one waits under the spinner.
    if (reconvert.checking) {
      return { failed: false, label: t('files.checking') }
    }
    return reconvert.status === 'running'
      ? withProgress(t('files.reconverting'), reconvert)
      : { failed: false, label: t('files.reconverting') }
  }
  switch (document.status) {
    case 'queued':
      return { failed: false, label: t('status.queued') }
    case 'running':
      // A running parse past its last page is being checked before it opens.
      return document.checking
        ? { failed: false, label: t('files.checking') }
        : withProgress(t('files.converting'), document)
    case 'failed':
      // A failed parse says what a retry would send: its pages without a result.
      return {
        failed: true,
        label: document.failed_pages
          ? t('files.failedPages', { n: document.failed_pages }, document.failed_pages)
          : t('status.failed'),
      }
    default:
      return null
  }
}

/** Each listed file's state by row key, worked out once per change of the list rather than
 *  in each of its cell's bindings on every render; a file that says nothing has no entry. */
const rowStates = computed(() => {
  const states = new Map<string, DocumentState>()
  for (const row of rows.value) {
    if (row.kind === 'file') {
      const state = documentState(row.document)
      if (state) {
        states.set(row.key, state)
      }
    }
  }
  return states
})

/** *Converting · 3 of 21 pages* and its bar — the pages once the parse has counted them. */
function withProgress(
  state: string,
  job: Pick<LibraryDocument, 'page_count' | 'pages_done'>,
): DocumentState {
  if (!job.page_count) {
    return { failed: false, label: state }
  }
  const done = Math.min(job.pages_done ?? 0, job.page_count)
  return {
    failed: false,
    label: `${state} · ${t('files.progress', { done, total: job.page_count })}`,
    progress: { done, total: job.page_count },
  }
}

/** Where Put Back returns an item, as the column says it: the folder's name, or Home. */
function originName(origin: string[]): string {
  return origin.at(-1) ?? t('files.root')
}

function originPath(origin: string[]): string {
  return [t('files.root'), ...origin].join(' › ')
}

// --- the selection ---------------------------------------------------------

/**
 * A row that can be selected, in either tab: everything but a file still uploading, which
 * has nothing to act on yet.
 */
interface Entry {
  kind: 'folder' | 'file'
  id: number
  key: string
  name: string
}

const entries = computed<Entry[]>(() => {
  const list: (Row | TrashRow)[] = view.value === 'files' ? rows.value : trashRows.value
  return list.flatMap<Entry>((row) => {
    if (row.kind === 'folder') {
      return [{ kind: 'folder', id: row.folder.id, key: row.key, name: row.folder.name }]
    }
    if (row.kind === 'file') {
      return [{ kind: 'file', id: row.document.id, key: row.key, name: row.document.name }]
    }
    return []
  })
})
const entryKeys = computed(() => entries.value.map((entry) => entry.key))

/** The selected rows, by key; replaced whole on every change. */
const selected = ref<ReadonlySet<string>>(new Set())
/** The row the arrow keys move from: the last one clicked or reached. */
const cursor = ref<string | null>(null)
/** Where a ⇧-click or a ⇧↑↓ run starts. */
let anchor: string | null = null

/** The selection, in list order — what every action takes. */
const selection = computed(() => entries.value.filter((entry) => selected.value.has(entry.key)))

function selectOnly(key: string) {
  selected.value = new Set([key])
  cursor.value = key
  anchor = key
}

function selectKeys(keys: string[]) {
  selected.value = new Set(keys)
  cursor.value = keys.at(-1) ?? null
  anchor = keys[0] ?? null
}

function toggleSelected(key: string) {
  const next = new Set(selected.value)
  if (!next.delete(key)) {
    next.add(key)
  }
  selected.value = next
  cursor.value = key
  anchor = key
}

/** ⇧: the run from the anchor to `key`, the anchor kept for the next one. */
function extendTo(key: string) {
  selected.value = new Set(keyRange(entryKeys.value, anchor ?? key, key))
  cursor.value = key
  anchor ??= key
}

function clearSelection() {
  selected.value = new Set()
  cursor.value = null
  anchor = null
}

/** A poll, an action or another tab can take rows away; what is gone leaves the selection. */
watch(entryKeys, (keys) => {
  const live = new Set(keys)
  if ([...selected.value].some((key) => !live.has(key))) {
    selected.value = new Set([...selected.value].filter((key) => live.has(key)))
  }
  if (cursor.value !== null && !live.has(cursor.value)) {
    cursor.value = null
  }
  if (anchor !== null && !live.has(anchor)) {
    anchor = null
  }
  // A row renamed elsewhere out of the list takes its field with it.
  if (renaming.value && !live.has(renaming.value.key)) {
    renaming.value = null
  }
})

/** After a row left the list, the one now standing in its place is selected, so the keys
 *  keep a place. */
async function selectAt(index: number) {
  await nextTick()
  const keys = entryKeys.value
  const key = keys[Math.min(index, keys.length - 1)]
  if (key === undefined) {
    clearSelection()
  } else {
    selectOnly(key)
    scrollToRow(key)
  }
}

function rowId(key: string): string {
  return `files-row-${key}`
}

function scrollToRow(key: string) {
  void nextTick(() => document.getElementById(rowId(key))?.scrollIntoView({ block: 'nearest' }))
}

/** What the last press was made with: on touch a tap opens, where a click selects. */
let pointerKind = 'mouse'

function onPointerDown(event: PointerEvent) {
  pointerKind = event.pointerType || 'mouse'
}

/** The platform's command key on a click: ⌘ on Apple platforms, Ctrl elsewhere. */
function modClick(event: MouseEvent): boolean {
  return apple ? event.metaKey : event.ctrlKey
}

function onRowClick(event: MouseEvent, key: string) {
  if (renaming.value?.key === key) {
    return
  }
  if (pointerKind === 'touch') {
    // A coarse pointer has no double click and no modifier keys (docs/web.md § Files).
    selectOnly(key)
    openEntry(key)
    return
  }
  if (event.shiftKey && anchor !== null) {
    extendTo(key)
  } else if (modClick(event)) {
    toggleSelected(key)
  } else {
    selectOnly(key)
  }
}

function onRowDblclick(event: MouseEvent, key: string) {
  if (pointerKind === 'touch' || event.shiftKey || modClick(event) || renaming.value?.key === key) {
    return
  }
  openEntry(key)
}

/** A click on the list's own empty space clears the selection, as a file manager's does. */
function onListClick(event: MouseEvent) {
  if (!(event.target as Element).closest('tbody tr, button, a, input')) {
    clearSelection()
  }
}

/** Open a row: a folder in place, a document in the viewer. Nothing in the Trash opens. */
function openEntry(key: string) {
  if (view.value === 'trash') {
    showNote(t('files.note.inTrash'), false)
    return
  }
  const row = rows.value.find((entry) => entry.key === key)
  if (row?.kind === 'folder') {
    openFolder(row.folder.id)
  } else if (row?.kind === 'file') {
    void showResult(row.document)
  }
}

// --- uploading -------------------------------------------------------------

const fileInput = ref<HTMLInputElement | null>(null)
const mutationError = ref<string | null>(null)
/** The 402 of an upload: the dialog that says what the document needs (docs/web.md § Files). */
const creditsRefusal = ref<CreditsRefusal | null>(null)
const limits = computed(() => auth.me.value?.limits ?? null)
/** The parse agent's switch: on, a PDF or an image is parsed and capped as a parse; off —
 *  as it is unless the reader turned it on — kept and capped as a file (docs/web.md
 *  § Files). The switch in Settings › Preferences writes it here. */
const autoConvert = computed(() => auth.me.value?.auto_convert ?? false)
/** The view a converted PDF or image opens on until it was switched once (Settings ›
 *  Preferences, docs/web.md § Result viewer, *Original and Markdown*). */
const defaultView = computed<DocumentView>(() => auth.me.value?.default_view ?? 'markdown')
/** How long the Trash keeps an item; 0 keeps it until emptied. */
const trashRetentionDays = computed(() => limits.value?.trash_retention_days ?? 0)
/** The 409 of an upload past the plan's storage: a banner with the way to more of it
 *  (docs/web.md § Files). */
const storageFull = ref(false)

/** The glyph of a row still going up: what the file is, by its type (`fileKind`). */
function uploadGlyph(upload: PendingUpload): IconName {
  return documentGlyph({ kind: 'file', name: upload.name, media_type: upload.file.type })
}

/** Whether Convert to document is offered: a file kept as it is that intake would parse —
 *  a PDF or an image (docs/web.md § Files). */
function convertible(document: LibraryDocument): boolean {
  return (
    document.kind === 'file' &&
    acceptsUpload({ name: document.name, type: document.media_type ?? '' }, limits.value)
  )
}

let nextLocalId = 1
let draining = false
/** Set on unmount: a queue retrying against the job cap must not outlive the screen. */
let left = false

/** Where the picker's files will land. The OS dialog answers long after the menu has gone,
 *  and the reader may have opened another folder meanwhile. */
let pickInto: FolderId = null

function pickFiles(into: FolderId) {
  pickInto = into
  fileInput.value?.click()
}

function onPicked(event: Event) {
  const input = event.target as HTMLInputElement
  addToQueue([...(input.files ?? [])], pickInto)
  // Cleared so picking the same file twice in a row still fires `change`.
  input.value = ''
}

/**
 * A file the server would refuse is refused here, from the server's own numbers
 * (`GET /api/me` § limits) — an upload that cannot succeed should not spend the upload.
 */
function rejected(file: File): string | null {
  // Size is the one refusal: every kind of file is kept (docs/web.md § Files). The cap is
  // the one intake applies to this file — a markdown document's, a parse's, a file's —
  // judged the way intake judges it, media type then extension (`lib/library.ts`).
  const cap = uploadCap(file, limits.value, autoConvert.value)
  if (!cap || file.size <= cap.bytes) {
    return null
  }
  const limit = formatBytes(cap.bytes, locale.value, { limit: true })
  return t(cap.as === 'file' ? 'files.tooLargeFile' : 'files.tooLarge', { name: file.name, limit })
}

function addToQueue(files: File[], folderId: FolderId) {
  const accepted: PendingUpload[] = []
  for (const file of files) {
    const refusal = rejected(file)
    if (refusal) {
      mutationError.value = refusal
      continue
    }
    accepted.push({
      localId: nextLocalId++,
      name: file.name,
      size: file.size,
      folderId,
      file,
      state: 'waiting',
    })
  }
  if (!accepted.length) {
    return
  }
  // One file on its own is "upload this and read it", so its result opens itself when it
  // lands. A batch does not: five dialogs racing each other is not a feature.
  autoPreviewFor = accepted.length === 1 && !queue.value.length ? -1 : null
  queue.value.push(...accepted)
  void drain()
}

/**
 * Upload the queue, one file at a time.
 *
 * Sequential because the per-user cap on running jobs is real (docs/jobs.md § Concurrency):
 * firing five uploads in parallel would just collect 429s. A 429 here is back-pressure, not
 * a failure — the file stays at the head of the queue and tries again once a job finishes.
 */
async function drain() {
  if (draining) {
    return
  }
  draining = true
  try {
    while (queue.value.length && !left) {
      const item = queue.value[0]!
      item.state = 'uploading'
      try {
        const created = await uploadDocument(item.file, item.folderId)
        queue.value.shift()
        if (autoPreviewFor === -1) {
          autoPreviewFor = created.id
        }
        await refresh()
      } catch (error) {
        const api = error instanceof ApiRequestError ? error : null
        // Back-pressure from the job cap and a request that never left the machine are
        // both "not now". Neither is a reason to make someone find the file again, which
        // is the whole promise of having a queue (docs/web.md § Files).
        if (api && (api.type === 'rate_limit' || api.isOffline)) {
          if (api.isOffline) {
            mutationError.value = await resolve(error)
          }
          item.state = 'waiting'
          await new Promise((done) => setTimeout(done, BACKOFF_MS))
          continue
        }
        queue.value.shift()
        // Not enough credits: nothing was stored or charged, and the dialog says how far
        // short the balance is (docs/billing.md § Refusals).
        const refusal = creditsRefusalOf(error)
        if (refusal) {
          creditsRefusal.value = refusal
          continue
        }
        // Past the plan's storage: nothing was stored, and the banner says where more of
        // it comes from (docs/web.md § Files).
        if (api?.type === 'storage_full') {
          storageFull.value = true
          continue
        }
        mutationError.value = await resolve(error)
      }
    }
  } finally {
    draining = false
  }
}

// --- live progress ---------------------------------------------------------

// A re-convert on its way polls too: its row shows its progress, and its document takes it
// when it succeeds (docs/web.md § Files).
const anyPending = computed(() => documents.value.some((row) => isPending(row) || isReconverting(row)))
let poller: ReturnType<typeof setInterval> | undefined

function stopPolling() {
  clearInterval(poller)
  poller = undefined
}

watch(anyPending, (running) => {
  if (!running) {
    stopPolling()
    return
  }
  poller ??= setInterval(() => {
    // Skipped while a read is already in flight, so a slow answer cannot pile requests up.
    if (!pending.value) {
      void refresh()
    }
  }, POLL_MS)
})

onBeforeUnmount(() => {
  left = true
  stopPolling()
})

// --- the result viewer -----------------------------------------------------

/** The viewer and the Agent card's chat load as chunks of their own, so the list paints
 *  without them, and are fetched at idle once it has, so the first open finds them ready. */
useIdleWarmUp(
  () => import('~/components/ResultViewer.vue'),
  () => import('~/components/ChatPanel.vue'),
)

const openDocument = ref<LibraryDocument | null>(null)
/** The failed parse whose retry dialog is open: opening a failed document opens this. A
 *  failed re-convert's comes as its document with the re-convert's state (`reconvertRetry`). */
const retrying = ref<LibraryDocument | null>(null)
/** The parsed document whose re-convert dialog is open. */
const reconverting = ref<LibraryDocument | null>(null)
/**
 * Whenever the open document changes: the block link is read once, so closing the viewer or
 * opening another document spends it; the URL follows (`writeDocQuery`); and whatever closes
 * the viewer — its own button, Escape, Back, a move to the Trash — reads the library again,
 * so a file the agent converted while it was open, whose answer the page never saw, shows
 * its true state on its row (docs/web.md § Files).
 */
watch(
  () => openDocument.value?.id ?? null,
  (id, before) => {
    if (linkedBlock.value && id !== linkedBlock.value.id) {
      linkedBlock.value = null
    }
    writeDocQuery(id)
    if (id === null && before !== null) {
      void refresh()
    }
  },
)

const results = reactive(new Map<number, JobResult>())
const resultErrors = reactive(new Map<number, string>())
/** Ids with a result request in flight, each with the parse it was made for — a map, since
 *  the viewer can be reopened on another file while the first request is still running. */
const loadingResults = reactive(new Map<number, string | null>())
/** The single upload whose result should open itself; `-1` while it has no id yet. */
let autoPreviewFor: number | null = null

/** One read of the document's result. At most one request per document and parse in
 *  flight: one made before a re-convert was taken in answers nothing, since the read for
 *  the new parse replaced it (docs/web.md § Files). */
async function fetchResult(document: LibraryDocument) {
  const job = document.job_id
  if (loadingResults.get(document.id) === job) {
    return
  }
  loadingResults.set(document.id, job)
  resultErrors.delete(document.id)
  try {
    const result = await getDocumentResult(document.id)
    if (loadingResults.get(document.id) === job) {
      results.set(document.id, result)
    }
  } catch (error) {
    const message = await resolve(error)
    if (loadingResults.get(document.id) === job) {
      resultErrors.set(document.id, message)
    }
  } finally {
    if (loadingResults.get(document.id) === job) {
      loadingResults.delete(document.id)
    }
  }
}

async function showResult(document: LibraryDocument) {
  // A parse opens only once every page has succeeded: until then its row's status and
  // progress are what there is to see (docs/web.md § Files).
  if (isPending(document)) {
    showNote(t(document.checking ? 'files.note.checking' : 'files.note.parsing'), false)
    return
  }
  // Reading something by hand settles what the screen is for; a queued auto-preview must
  // not take it away when it finishes.
  autoPreviewFor = null
  // A failed parse has no result to read until a retry succeeds: it opens on its original,
  // the retry there — or, with no original kept, nothing to show, in the retry dialog
  // (docs/web.md § Files, *A failed parse opens on its original*).
  if (document.status === 'failed' && !failedWithOriginal(document)) {
    retrying.value = document
    return
  }
  openDocument.value = document
  // A markdown document has no result: the viewer reads its copy; nor has a file kept as
  // it is, or a failed parse: its viewer shows the original (docs/web.md § Files).
  if (
    document.kind === 'markdown' ||
    document.kind === 'file' ||
    document.status === 'failed' ||
    results.has(document.id)
  ) {
    return
  }
  await fetchResult(document)
}

/**
 * The open document in the URL (`?doc=<id>`, docs/web.md § Files). Opening one pushes an
 * entry, so Back closes the viewer; closing it here goes back when the entry before is this
 * same place without the document, and drops `doc` otherwise — the viewer opened from the
 * URL itself, or another entry (Settings over the viewer) pushed between.
 */
function writeDocQuery(id: number | null) {
  if (queryId((wantedQuery ?? route.query).doc) === id) {
    return
  }
  if (id !== null) {
    writeQuery({ doc: String(id) }, false)
    return
  }
  const without = router.resolve({ query: { ...route.query, doc: undefined } }).fullPath
  if (router.options.history.state.back === without) {
    navigating = navigating.then(() => router.back())
  } else {
    writeQuery({ doc: undefined }, true)
  }
}

/** A `doc` that arrives with the URL — a refresh, a pasted address, Forward — opens once the
 *  library has it; one that cannot be opened is dropped. */
async function openDocQuery() {
  const id = queryId(route.query.doc)
  if (id === null || id === openDocument.value?.id || !data.value) {
    return
  }
  const target = documents.value.find((row) => row.id === id)
  if (target) {
    await showResult(target)
  }
  // Only while the URL still asks for this one: a reader who has moved on meanwhile keeps
  // what they opened.
  if (openDocument.value?.id !== id && queryId(route.query.doc) === id) {
    writeQuery({ doc: undefined }, true)
  }
}

/** Back taking `doc` away closes the viewer; Forward bringing one opens it. */
watch(
  () => route.query.doc,
  (value) => {
    if (queryId(value) === null) {
      openDocument.value = null
      return
    }
    void openDocQuery()
  },
)
watch(data, () => void openDocQuery(), { once: true })

/** The open viewer follows its own row: a parse only opens finished, so there is nothing
 *  more of it to read, but its name and folder can still change — and a re-convert that
 *  lands makes the document another parse, whose result is read again and whose viewer
 *  starts over on the new version. A file the agent converted while it was open is a parse
 *  on the page's next read of the library, and a failed parse the agent retried is queued
 *  again: the viewer closes as it does for *Markdown* or *Retry* chosen in it, and the
 *  document opens by itself when its parse succeeds — on its original again, when it failed
 *  (docs/web.md § Files). */
watch(documents, (list, previous) => {
  const before = new Map((previous ?? []).map((row) => [row.id, row.job_id]))
  for (const row of list) {
    if (before.has(row.id) && before.get(row.id) !== row.job_id) {
      // A read still on its way for the old parse answers nothing (`fetchResult`).
      results.delete(row.id)
      resultErrors.delete(row.id)
      loadingResults.delete(row.id)
    }
  }
  const open = openDocument.value
  const fresh = open && list.find((row) => row.id === open.id)
  if (!fresh) {
    return
  }
  // A failed parse queued again — retried by the Agent, or in another tab — or since
  // converted: the same, since it now has a document, or soon will.
  if ((open.kind === 'file' && fresh.kind !== 'file') || (open.status === 'failed' && fresh.status !== 'failed')) {
    openDocument.value = null
    if (isPending(fresh)) {
      autoPreviewFor = fresh.id
    } else {
      void showResult(fresh)
    }
    return
  }
  openDocument.value = fresh
  if (fresh.job_id !== open.job_id) {
    showNote(t('files.note.reconverted'), false)
    void fetchResult(fresh)
  }
})

/** What the open viewer says while its document is being re-converted. */
const reconvertNote = computed(() => {
  const open = openDocument.value
  return open && isReconverting(open)
    ? t('files.reconvertingNote', { model: open.reconvert?.model ?? '' })
    : null
})

/** The upload that just finished parsing opens itself — on its original, if it failed —
 *  unless the reader is already reading something, in which case taking the screen away
 *  would be rude. A retried document waits here the same way. */
watch(documents, (list) => {
  if (autoPreviewFor === null || autoPreviewFor < 0 || openDocument.value || retrying.value) {
    return
  }
  const target = list.find((row) => row.id === autoPreviewFor)
  if (!target || isPending(target)) {
    return
  }
  if (target.folder_id !== currentFolder.value || view.value !== 'files') {
    // The reader walked off to another folder while it parsed. "Upload it and read it"
    // was about the folder they were in, not about interrupting wherever they are now.
    autoPreviewFor = null
    return
  }
  void showResult(target)
})

/** Queued again: the row says so at once, and the document opens by itself once every page
 *  has succeeded — or on its original again, if a page fails again. A failed re-convert's
 *  document opens already: the re-convert is taken in when it succeeds, and nothing opens. */
async function onRetried() {
  const retried = retrying.value
  autoPreviewFor = retried && retried.reconvert?.status !== 'failed' ? retried.id : null
  retrying.value = null
  // Retried from its viewer: the row says *Queued* now, and the document opens by itself.
  const open = openDocument.value
  if (retried && open?.id === retried.id && open.status === 'failed') {
    openDocument.value = null
  }
  await refresh()
}

/** A failed re-convert as the retry dialog reads a document: the pages, the error and the
 *  model are the re-convert's, and so is what the retry sends (docs/api.md). */
function reconvertRetry(document: LibraryDocument): LibraryDocument {
  const reconvert = document.reconvert!
  return {
    ...document,
    status: reconvert.status,
    model: reconvert.model,
    error: reconvert.error,
    failed_pages: reconvert.failed_pages,
  }
}

/** Started: the row shows the re-convert from the next read on. */
async function onReconvertStarted() {
  reconverting.value = null
  await refresh()
}

// --- files kept as they are --------------------------------------------------------------

/** The file whose Convert to document… dialog is open (docs/web.md § Files). */
const converting = ref<LibraryDocument | null>(null)
/** Markdown when the dialog opened from the viewer's menu — the view the document then
 *  opens on; null from the row's menu, which leaves the reader's default to decide. */
const convertingView = ref<DocumentView | null>(null)

/** *Markdown* chosen on a PDF or an image not yet converted: the conversion, asked over the
 *  viewer (docs/web.md § Result viewer, *Original and Markdown*). */
function convertOpen() {
  convertingView.value = 'markdown'
  converting.value = openDocument.value
}

/** The view the reader switched the open document to, remembered for its next opening
 *  (`PUT …/view`); the row follows at once, so reopening before the next read agrees. */
async function recordView(document: LibraryDocument, view: DocumentView) {
  document.view = view
  try {
    await putDocumentView(document.id, view)
  } catch (error) {
    mutationError.value = await resolve(error)
  }
}

/** The open row's original for the viewer's Original view: a file kept as it is from
 *  `…/file`, a parsed document from `…/original` where it was kept; null otherwise. Shown
 *  inline and saved as an attachment, with the upload's size for a PDF that cannot be shown
 *  to offer *Download (size)* (docs/pdf-viewer.md § Stage 1: the Canvas 2D viewer, *Errors*).
 *  An SVG has no *Open in new tab*: the file route serves it as an attachment, so a tab would
 *  download it (docs/media-viewer.md § The More menu). A parse's `media_type` is never an
 *  SVG's, since the parse agent does not take one. */
const openOriginal = computed(() => {
  const open = openDocument.value
  const kind = open ? originalKind(open) : null
  if (!open || !kind || (open.kind !== 'file' && open.original === false)) {
    return null
  }
  const file = open.kind === 'file'
  return {
    url: file ? documentFileUrl(open.id) : documentOriginalUrl(open.id),
    download: file ? documentFileUrl(open.id, true) : documentOriginalUrl(open.id, true),
    downloadSize: open.size_bytes === null ? null : formatBytes(open.size_bytes, locale.value),
    kind,
    newTab: kind === 'pdf' || open.media_type !== 'image/svg+xml',
  }
})

/** The open failed parse, for the viewer: what a retry sends and where its original
 *  downloads from (docs/web.md § Files, *A failed parse opens on its original*). */
const openFailure = computed(() => {
  const open = openDocument.value
  return open?.status === 'failed'
    ? { pages: open.failed_pages ?? 0, download: documentOriginalUrl(open.id, true) }
    : null
})

/** Whether the viewer shows the open document as converted: a parse that succeeded or a
 *  markdown document, never a file or a failed parse. */
const openConverted = computed(
  () => !!openDocument.value && openDocument.value.kind !== 'file' && openDocument.value.status !== 'failed',
)

/** The open file's facts for the viewer's More menu while it is not converted, or its
 *  parse failed: what the file viewer's menu says of any file. */
const openFileFacts = computed<MenuFact[]>(() => {
  const open = openDocument.value
  if (!open) {
    return []
  }
  const size = open.size_bytes === null ? null : formatBytes(open.size_bytes, locale.value)
  return [
    { label: t('viewer.file.kind'), value: kindLabel(open) },
    ...(size ? [{ label: t('viewer.file.size'), value: size }] : []),
    { label: t('viewer.file.added'), value: formatShortDateTime(open.created_at, locale.value) },
    { label: t('viewer.file.location'), value: openLocation.value },
  ]
})

/** Converted: the row is a parse from the next read on, and the document opens by itself
 *  when the parse succeeds, as a single upload does. */
async function onConverted(id: number) {
  converting.value = null
  if (openDocument.value?.id === id) {
    openDocument.value = null
  }
  autoPreviewFor = id
  await refresh()
}

/** Where the open file is, Home first — the file viewer's *Location*. */
const openLocation = computed(() => {
  const open = openDocument.value
  if (!open) {
    return ''
  }
  return [t('files.root'), ...folderPath(folders.value, open.folder_id).map((folder) => folder.name)].join(' › ')
})

/** The open file as an entry of the list, for the viewer's menu to act on. */
function viewerEntry(): Entry | null {
  const open = openDocument.value
  return open ? { kind: 'file', id: open.id, key: `file-${open.id}`, name: open.name } : null
}

/*
 * More's file operations on the open file (docs/media-viewer.md § The More menu). The result
 * viewer hands each over the moment it is chosen, with `ready`: its saves settling, true once
 * what the reader wrote has landed. The operation acts on the file open when it was chosen,
 * once `ready` allows it, even if the viewer was closed meanwhile; a save that failed stops it.
 * The file viewer has nothing to save, and hands over none.
 */

/** Show in Files: the viewer closes on the file's row, selected and in view. False when it did
 *  not run. */
async function showOpenInFiles(ready?: Promise<boolean>): Promise<boolean> {
  const open = openDocument.value
  if (!open || (ready && !(await ready))) {
    return false
  }
  // The saves took a while and the reader has opened another file meanwhile: the list is not
  // changed behind that viewer.
  if (openDocument.value && openDocument.value.id !== open.id) {
    return false
  }
  openDocument.value = null
  showView('files')
  openFolder(open.folder_id)
  await nextTick()
  selectOnly(`file-${open.id}`)
  scrollToRow(`file-${open.id}`)
  return true
}

async function renameOpen(ready?: Promise<boolean>) {
  const entry = viewerEntry()
  if (entry && (await showOpenInFiles(ready))) {
    startRename(entry.key)
  }
}

async function duplicateOpen(ready?: Promise<boolean>) {
  const entry = viewerEntry()
  const into = openDocument.value?.folder_id ?? null
  if (entry && (!ready || (await ready))) {
    void copyInto([entry], into)
  }
}

async function trashOpen(ready?: Promise<boolean>) {
  const entry = viewerEntry()
  // `trashItems` does nothing while another operation runs, so the viewer stays open then.
  if (!entry || (ready && !(await ready)) || busy.value) {
    return
  }
  // Closed before the trash is sent, so nothing can be typed into a document on its way to the
  // Trash, and its viewer's close has nothing left to save.
  if (openDocument.value?.id === entry.id) {
    openDocument.value = null
  }
  void trashItems([entry])
}

// --- file operations -------------------------------------------------------

// An operation's items, moves and steps (`Item`, `Move`, `Step`) are `lib/steps.ts`'s: the
// shapes ⌘Z takes back (docs/web.md § Files, *Undo*), which the Agent's library tools' undo
// records share, so the card's Undo replays one with the code below.

const undoSteps: Step[] = []
const redoSteps: Step[] = []

/** A new operation: the step on the stack, and no redo past it. */
function record(step: Step) {
  undoSteps.push(step)
  if (undoSteps.length > UNDO_MAX) {
    undoSteps.shift()
  }
  redoSteps.length = 0
}

function stepItems(step: Step): Item[] {
  if (step.type === 'move') {
    return step.moves.map((move) => move.item)
  }
  return step.type === 'rename' ? [step.item] : step.items
}

/** Deleted for good: no step can bring these back, so none is kept that would try. */
function forget(gone: Item[]) {
  const ids = new Set(gone.map((item) => `${item.kind}-${item.id}`))
  for (const stack of [undoSteps, redoSteps]) {
    const kept = stack.filter((step) => !stepItems(step).some((item) => ids.has(`${item.kind}-${item.id}`)))
    stack.splice(0, stack.length, ...kept)
  }
}

/** One request in flight at a time: a second key press while one runs does nothing. */
const busy = ref(false)

/** A tab that comes back reads the library again, once: Claude may have organized it through
 *  the connector meanwhile, from another app or device (docs/web.md § Files). Not while an
 *  action of the page runs, which reads it again itself, nor over a read in flight. */
function onVisible() {
  if (document.visibilityState === 'visible' && !busy.value && !pending.value) {
    void refresh()
  }
}
onMounted(() => document.addEventListener('visibilitychange', onVisible))
onBeforeUnmount(() => document.removeEventListener('visibilitychange', onVisible))

/**
 * Every operation is the same steps: run it, re-read the library, report what went wrong
 * over the list. The re-read runs on failure too — a batch that stopped halfway has still
 * changed what it changed. A note carrying *Undo* is replaced by the next action.
 */
async function run(action: () => Promise<unknown>): Promise<boolean> {
  if (busy.value) {
    return false
  }
  busy.value = true
  mutationError.value = null
  confirming.value = null
  hideUndoNote()
  try {
    await action()
    return true
  } catch (error) {
    mutationError.value = await resolve(error)
    return false
  } finally {
    await refresh()
    busy.value = false
  }
}

function sendToTrash(item: Item): Promise<unknown> {
  return item.kind === 'folder' ? trashFolder(item.id) : trashDocument(item.id)
}

function putBackItem(item: Item): Promise<unknown> {
  return item.kind === 'folder' ? restoreFolder(item.id) : restoreDocument(item.id)
}

/** Move, rename, or both, by the item's own route; the payload carries the name it got. */
function place(item: Item, body: { folder?: FolderId; name?: string }): Promise<{ name: string }> {
  if (item.kind === 'folder') {
    return updateFolder(item.id, {
      ...(body.folder !== undefined ? { parent_id: body.folder } : {}),
      ...(body.name !== undefined ? { name: body.name } : {}),
    })
  }
  return updateDocument(item.id, {
    ...(body.folder !== undefined ? { folder_id: body.folder } : {}),
    ...(body.name !== undefined ? { name: body.name } : {}),
  })
}

/** The live row behind an item: its folder and its name now, which a stored entry may no
 *  longer have. */
function liveRow(item: Item): { parent: FolderId; name: string } | null {
  if (item.kind === 'folder') {
    const folder = folders.value.find((row) => row.id === item.id)
    return folder ? { parent: folder.parent_id, name: folder.name } : null
  }
  const document = documents.value.find((row) => row.id === item.id)
  return document ? { parent: document.folder_id, name: document.name } : null
}

/**
 * `items` to the Trash, at once, with Undo: the selection on ⌘⌫ (Delete off Apple
 * platforms), or what a drag carried to the Trash's tab — which a folder that sprang open on
 * the way has taken out of the list, and so out of the selection.
 */
async function trashItems(items: Entry[]) {
  if (!items.length || busy.value) {
    return
  }
  // -1 when the rows were left behind in another folder: the open one keeps its selection.
  const index = entryKeys.value.indexOf(items[0]!.key)
  const done: Item[] = []
  await run(async () => {
    try {
      for (const item of items) {
        await sendToTrash(item)
        done.push({ kind: item.kind, id: item.id })
      }
    } finally {
      if (done.length) {
        record({ type: 'trash', items: done })
      }
    }
  })
  if (done.length) {
    if (done.some((item) => item.kind === 'file' && item.id === openDocument.value?.id)) {
      openDocument.value = null
    }
    showNote(t('files.note.trashed', { n: done.length }, done.length), true)
    if (index !== -1) {
      await selectAt(index)
    }
  }
}

/** Put Back, from the Trash: where each came from, or the nearest live folder above. */
async function putBackSelection() {
  const items = selection.value
  if (!items.length || busy.value) {
    return
  }
  const index = entryKeys.value.indexOf(items[0]!.key)
  const done: Item[] = []
  await run(async () => {
    try {
      for (const item of items) {
        await putBackItem(item)
        done.push({ kind: item.kind, id: item.id })
      }
    } finally {
      if (done.length) {
        record({ type: 'appear', items: done })
      }
    }
  })
  if (done.length) {
    showNote(t('files.note.putBack', { n: done.length }, done.length), true)
    await selectAt(index)
  }
}

/** Copies of `items` in `destination` — a paste, a duplicate, an ⌥-drag — selected after. */
async function copyInto(items: Entry[], destination: FolderId) {
  if (!items.length || busy.value) {
    return
  }
  const made: Item[] = []
  await run(async () => {
    try {
      for (const item of items) {
        const copy = item.kind === 'folder' ? await copyFolder(item.id, destination) : await copyDocument(item.id, destination)
        made.push({ kind: item.kind, id: copy.id })
      }
    } finally {
      if (made.length) {
        record({ type: 'appear', items: made })
      }
    }
  })
  if (made.length && view.value === 'files' && destination === currentFolder.value) {
    await nextTick()
    selectKeys(made.map((item) => `${item.kind}-${item.id}`))
    scrollToRow(`${made.at(-1)!.kind}-${made.at(-1)!.id}`)
  }
}

/** `items` into `destination` — a drag, or ⌥⌘V. An item already there stays as it is. */
async function moveInto(items: Entry[], destination: FolderId): Promise<boolean> {
  if (!items.length || busy.value) {
    return false
  }
  const moves: Move[] = []
  const ok = await run(async () => {
    try {
      for (const item of items) {
        const live = liveRow(item)
        if (live?.parent === destination) {
          continue
        }
        const moved = await place(item, { folder: destination })
        moves.push({
          item: { kind: item.kind, id: item.id },
          from: live?.parent ?? null,
          to: destination,
          fromName: live?.name ?? item.name,
          toName: moved.name,
        })
      }
    } finally {
      if (moves.length) {
        record({ type: 'move', moves })
      }
    }
  })
  return ok
}

// --- the clipboard ---------------------------------------------------------

/** What ⌘C copied: the page's own, not the system's, which cannot hold a library row. */
const clipboard = ref<Entry[]>([])

/** A text selection is the browser's to copy, as it is everywhere else. */
function textSelected(): boolean {
  const range = window.getSelection()
  return !!range && !range.isCollapsed && range.toString().trim() !== ''
}

function copySelection() {
  const items = selection.value
  if (!items.length) {
    return
  }
  clipboard.value = items.map((item) => ({ ...item }))
  showNote(t('files.note.copied', { n: items.length }, items.length), false)
}

function pasteHere() {
  void copyInto(clipboard.value, currentFolder.value)
}

/** ⌥⌘V, Finder's *Move Item Here*: the copied rows move, and the clipboard empties. */
async function moveHere() {
  const items = clipboard.value
  if (!items.length) {
    return
  }
  const destination = currentFolder.value
  if (await moveInto(items, destination)) {
    clipboard.value = []
    if (view.value === 'files' && destination === currentFolder.value) {
      await nextTick()
      selectKeys(items.map((item) => item.key).filter((key) => entryKeys.value.includes(key)))
    }
  }
}

function duplicateSelection() {
  void copyInto(selection.value, currentFolder.value)
}

// --- naming ----------------------------------------------------------------

/**
 * The rename in progress: the row's name as a field in its row (docs/web.md § Files,
 * *Nothing pops up for a file operation*). `original` is what Esc puts back.
 */
const renaming = ref<{ key: string; item: Item; original: string; value: string; busy: boolean } | null>(null)
const renameField = ref<ComponentPublicInstance | null>(null)

function renameInput(): HTMLInputElement | null {
  return (renameField.value?.$el as HTMLInputElement | undefined) ?? null
}

/** The field takes focus with the name before its extension selected — Finder's choice. */
async function focusRename() {
  await nextTick()
  const editing = renaming.value
  const input = renameInput()
  if (!editing || !input) {
    return
  }
  input.focus()
  input.setSelectionRange(0, renameSelectionEnd(editing.value, editing.item.kind === 'folder'))
}

function startRename(key: string) {
  const entry = entries.value.find((row) => row.key === key)
  if (!entry || view.value !== 'files' || busy.value) {
    return
  }
  selectOnly(key)
  renaming.value = { key, item: { kind: entry.kind, id: entry.id }, original: entry.name, value: entry.name, busy: false }
  void focusRename()
}

/** The list takes focus back, so the keys go on from the row. */
function focusList() {
  listEl.value?.focus({ preventScroll: true })
}

/**
 * The list's focus ring follows the keyboard, not `:focus-visible` (docs/web.md § Files,
 * *A menu is not mouse-only*): Tab turns it on, a pointer press anywhere turns it off. Safari
 * and Chrome both match `:focus-visible` once a key is pressed in a list a click focused —
 * Esc going up, Escape closing the menu, Return ending a rename — which drew the ring around
 * the whole list in the middle of mouse work.
 */
const keyboardFocus = ref(false)

/** Tab, ⇧Tab and Safari's ⌥Tab move focus; with ⌘ or Ctrl held, Tab switches apps or tabs. */
function onTabPress(event: KeyboardEvent) {
  if (event.key === 'Tab' && !event.metaKey && !event.ctrlKey) {
    keyboardFocus.value = true
  }
}

function onPointerPress(event: PointerEvent) {
  keyboardFocus.value = false
  const target = event.target as Node | null
  // A press in a surface teleported to the body, outside the app the page is part of — the
  // card's reply toolbar, a menu or a popover opened from it, a dialog — leaves the flag as
  // it was: the card's own surfaces sit outside its box.
  const app = region.value?.closest('body > *')
  if (app && target && !app.contains(target)) {
    return
  }
  pressedInAgent = agentCard.value?.contains(target) ?? false
}

// Capture: a handler that stops the event must not leave the ring in the wrong state. The
// keyup too: ⇧Tab from the browser's toolbar lands on the list, the page's last tab stop,
// and only that key's release reaches the page.
onMounted(() => {
  window.addEventListener('keydown', onTabPress, true)
  window.addEventListener('keyup', onTabPress, true)
  window.addEventListener('pointerdown', onPointerPress, true)
})
onBeforeUnmount(() => {
  window.removeEventListener('keydown', onTabPress, true)
  window.removeEventListener('keyup', onTabPress, true)
  window.removeEventListener('pointerdown', onPointerPress, true)
})

function cancelRename() {
  renaming.value = null
  focusList()
}

/**
 * Return or a click anywhere else keeps the name. Empty or unchanged sends nothing; a name
 * the server refuses — one already taken — keeps the field open with it selected, and the
 * message over the list.
 */
async function commitRename() {
  const editing = renaming.value
  if (!editing || editing.busy) {
    return
  }
  const name = editing.value.trim()
  if (!name || name === editing.original) {
    renaming.value = null
    return
  }
  editing.busy = true
  mutationError.value = null
  hideUndoNote()
  try {
    const saved = await place(editing.item, { name })
    record({ type: 'rename', item: editing.item, from: editing.original, to: saved.name })
    await refresh()
    if (renaming.value === editing) {
      // Return leaves focus in the field; a click that ended the edit took it where it
      // meant to, and the list must not take it back from there.
      const kept = document.activeElement === renameInput() || document.activeElement === document.body
      renaming.value = null
      if (kept) {
        focusList()
      }
    }
  } catch (error) {
    mutationError.value = await resolve(error)
    if (renaming.value !== editing) {
      return
    }
    editing.busy = false
    // Still on screen: back to the field. Gone — another folder opened meanwhile — the
    // message is all that is left of it.
    if (entryKeys.value.includes(editing.key)) {
      void focusRename()
    } else {
      renaming.value = null
    }
  }
}

/** A click elsewhere keeps the name. The window losing focus — another app, a system
 *  dialog — does not end the edit: the field still holds focus there, and gets it back. */
function onRenameBlur() {
  if (document.activeElement !== renameInput()) {
    void commitRename()
  }
}

function onRenameKeydown(event: KeyboardEvent) {
  if (event.isComposing) {
    return
  }
  if (event.key === 'Enter') {
    event.preventDefault()
    void commitRename()
  } else if (event.key === 'Escape') {
    event.preventDefault()
    event.stopPropagation()
    cancelRename()
  }
}

/** New folder and New document: made at once with the default name, then named in place. */
async function createEntry(kind: 'folder' | 'file') {
  if (busy.value || view.value !== 'files') {
    return
  }
  const into = currentFolder.value
  let made: Item | null = null
  await run(async () => {
    const created =
      kind === 'folder'
        ? await createFolder({ name: t('files.newFolderName'), parent_id: into })
        : await createDocument({ name: t('files.newDocumentName'), folder_id: into })
    made = { kind, id: created.id }
    record({ type: 'appear', items: [made] })
  })
  const item = made as Item | null
  if (item && currentFolder.value === into && view.value === 'files') {
    await nextTick()
    startRename(`${item.kind}-${item.id}`)
  }
}

// --- undo ------------------------------------------------------------------

async function replay(step: Step, direction: 'undo' | 'redo') {
  const back = direction === 'undo'
  if (step.type === 'trash' || step.type === 'appear') {
    const hide = (step.type === 'trash') !== back
    for (const item of back ? [...step.items].reverse() : step.items) {
      await (hide ? sendToTrash(item) : putBackItem(item))
    }
  } else if (step.type === 'move') {
    for (const move of back ? [...step.moves].reverse() : step.moves) {
      // Back under its old name too, when the destination had suffixed it.
      const name = back && move.toName !== move.fromName ? move.fromName : undefined
      await place(move.item, { folder: back ? move.from : move.to, name })
    }
  } else {
    await place(step.item, { name: back ? step.from : step.to })
  }
}

/** ⌘Z and ⇧⌘Z. A step that fails — the library changed elsewhere — is dropped with its
 *  message, never retried. */
async function stepHistory(direction: 'undo' | 'redo') {
  const from = direction === 'undo' ? undoSteps : redoSteps
  if (busy.value || !from.length) {
    return
  }
  const step = from.pop()!
  const ok = await run(() => replay(step, direction))
  if (ok) {
    ;(direction === 'undo' ? redoSteps : undoSteps).push(step)
    showNote(t(direction === 'undo' ? 'viewer.note.undone' : 'viewer.note.redone'), false)
  }
}

/** An Agent step's Undo, from its card (docs/web.md § The Files page's Agent card): the inverse,
 *  run by the code ⌘Z runs for a step of its type, and kept off the page's own stacks, which
 *  stay the reader's. A refusal goes back to the card, which shows it under the step. Held by
 *  the page's one-request-at-a-time rule like ⌘Z: false when another action is running,
 *  which leaves the step's Undo to press again. */
async function undoAgentStep(step: Step): Promise<boolean> {
  if (busy.value) {
    return false
  }
  busy.value = true
  try {
    await replay(step, 'undo')
    return true
  } finally {
    await refresh()
    busy.value = false
  }
}

// --- the Agent card (docs/web.md § The Files page's Agent card) -----------------------------

/** Open or not; the card reads and keeps it with its width (`FilesAgent`). */
const agentOpen = ref(false)
const agentCard = ref<{ contains: (node: Node | null) => boolean; holds: boolean; sheet: boolean } | null>(null)
const agentToggle = ref<ComponentPublicInstance | null>(null)
/** The last pointer press landed in the card: a key that follows on the page is still its. */
let pressedInAgent = false

/** Where the reader is, for the card's chips and its messages: the open folder, and the rows
 *  selected on the Files tab — the Trash tab sends none. */
const agentPlace = computed<LibraryPlace>(() => {
  const path = crumbs.value.map((folder) => folder.name).join('/')
  return {
    folder: currentFolder.value,
    name: crumbs.value.at(-1)?.name ?? '',
    path,
    selection:
      view.value === 'files'
        ? selection.value.map((entry) => ({ kind: entry.kind, id: entry.id, path: path ? `${path}/${entry.name}` : entry.name }))
        : [],
  }
})

/** Closed from the card — its close, its grip, the sheet's way back: the toggle takes the
 *  focus the card had, or the More button where the toolbar is folded into it. */
async function closeAgent() {
  agentOpen.value = false
  await nextTick()
  // Chrome keeps a focused element that has just been hidden as the active one until its next
  // frame, so focus still inside the card has gone too.
  const active = document.activeElement
  if (!active || active === document.body || agentCard.value?.contains(active)) {
    for (const button of [agentToggle.value?.$el, toolbarMoreButton.value?.$el]) {
      if (button instanceof HTMLElement && button.getClientRects().length) {
        button.focus()
        return
      }
    }
  }
}

// --- the toolbar folded into More ------------------------------------------------------------
// Too narrow for the capsule and Upload beside the tabs, the toolbar is one More button whose
// menu holds the same actions (docs/web.md § Files, *The toolbar folds on a narrow screen*).

const toolbarMoreButton = ref<ComponentPublicInstance | null>(null)
const toolbarMore = ref<Point | null>(null)
const toolbarMoreFromKey = ref(false)
/** When the menu last closed itself. The press on More that closes it (a press outside the
 *  menu) is followed by that button's click, which must not open it again. */
let toolbarMoreClosedAt = 0

const toolbarMoreItems = computed<MenuItem[]>(() => [
  { key: 'upload', label: t('files.upload'), icon: 'upload' },
  { key: 'file', label: t('files.newDocument'), icon: 'file-plus', disabled: busy.value, separated: true },
  { key: 'folder', label: t('files.newFolder'), icon: 'folder-plus', disabled: busy.value },
  { key: 'refresh', label: t('common.refresh'), icon: 'refresh', disabled: pending.value },
  // The toggle's on and off, as its `aria-pressed` says it in the capsule.
  { key: 'agent', label: t('viewer.agentLabel'), icon: 'message-circle', checked: agentOpen.value, separated: true },
])

/** The menu under the button's right edge; flipped by the menu itself where it does not fit. */
function toggleToolbarMore(event: MouseEvent) {
  if (toolbarMore.value || performance.now() - toolbarMoreClosedAt < 200) {
    toolbarMore.value = null
    return
  }
  const box = (event.currentTarget as HTMLElement).getBoundingClientRect()
  // A click the keyboard made carries no pointer detail.
  toolbarMoreFromKey.value = event.detail === 0
  toolbarMore.value = { x: box.right, y: box.bottom + 4 }
}

function closeToolbarMore() {
  toolbarMore.value = null
  toolbarMoreClosedAt = performance.now()
}

// The menu belongs to the Files tab's toolbar: the Trash's has no More.
watch(view, () => {
  toolbarMore.value = null
})

function onToolbarMoreSelect(key: string) {
  toolbarMore.value = null
  switch (key) {
    case 'upload':
      return pickFiles(currentFolder.value)
    case 'file':
      return createEntry('file')
    case 'folder':
      return createEntry('folder')
    case 'refresh':
      return refresh()
    case 'agent':
      agentOpen.value = !agentOpen.value
  }
}

/** The list follows the agent: read again on its changes and as the turn ends, the rows the
 *  changes name lit where the open folder shows them. */
async function onAgentLibrary(records: Step[]) {
  await refresh()
  if (records.length) {
    light(records.flatMap(stepItems).map((item) => `${item.kind}-${item.id}`))
  }
}

/** Rows dropped on the card are what its next message is about: the selection again, in the
 *  folder they were dragged from — one the drag sprang open on its way had cleared it. */
function onAgentRows() {
  const rows = draggedRows
  const from = rows[0] ? liveRow(rows[0]) : null
  if (!from) {
    return
  }
  if (currentFolder.value !== from.parent) {
    openFolder(from.parent)
  }
  selectKeys(rows.map((row) => row.key))
}

/** An answer's link to the library: a folder opens in the list, a document's row is revealed
 *  as `?document=` reveals it. One that names nothing live any more leaves the page as it is. */
async function openFromAgent(target: { kind: 'folder' | 'document'; id: number }) {
  if (target.kind === 'folder') {
    if (folders.value.some((folder) => folder.id === target.id)) {
      showView('files')
      if (currentFolder.value !== target.id) {
        openFolder(target.id)
      }
    }
    return
  }
  const row = documents.value.find((entry) => entry.id === target.id)
  if (row) {
    await revealDocument(row, false)
  }
}

// --- deleting for good -----------------------------------------------------

/** The question the strip over the Trash's list asks: these items, or all of it. */
const confirming = ref<{ items: Entry[] } | { all: number } | null>(null)
const confirmCancel = ref<ComponentPublicInstance | null>(null)

const confirmText = computed(() => {
  const ask = confirming.value
  if (!ask) {
    return ''
  }
  if ('all' in ask) {
    return t('files.confirmEmpty', { n: ask.all }, ask.all)
  }
  return ask.items.length === 1
    ? t('files.confirmDelete', { name: ask.items[0]!.name })
    : t('files.confirmDeleteItems', { n: ask.items.length }, ask.items.length)
})

/** The strip opens with Cancel focused: the one answer that loses nothing. */
function ask(question: { items: Entry[] } | { all: number }) {
  confirming.value = question
  void nextTick(() => (confirmCancel.value?.$el as HTMLElement | undefined)?.focus())
}

function askDelete() {
  const items = selection.value
  if (items.length && !busy.value) {
    ask({ items })
  }
}

function askEmpty() {
  if (trashTotal.value && !busy.value) {
    ask({ all: trashTotal.value })
  }
}

function cancelConfirm() {
  confirming.value = null
  focusList()
}

async function confirmDelete() {
  const question = confirming.value
  if (!question || busy.value) {
    return
  }
  const index = 'items' in question ? entryKeys.value.indexOf(question.items[0]!.key) : 0
  const gone: Item[] = []
  const everything = trashRows.value.map<Item>((row) => ({ kind: row.kind, id: row.kind === 'folder' ? row.folder.id : row.document.id }))
  const ok = await run(async () => {
    try {
      if ('all' in question) {
        await emptyTrash()
        gone.push(...everything)
        return
      }
      for (const item of question.items) {
        await (item.kind === 'folder' ? deleteFolder(item.id) : deleteDocument(item.id))
        gone.push({ kind: item.kind, id: item.id })
      }
    } finally {
      forget(gone)
    }
  })
  if (ok) {
    showNote('all' in question ? t('files.note.emptied') : t('files.note.deleted', { n: gone.length }, gone.length), false)
  }
  if ('items' in question) {
    await selectAt(index)
  }
  focusList()
}

// --- the status note -------------------------------------------------------

/** The one line at the list's foot an action with nothing else to show confirms in, and the
 *  page's one polite live region, for what its notes and the keys' selection say. */
const { note, show: showNote, hold: holdNote, hideSticky: hideUndoNote, liveText, announce } = useStatusNote()

/** A selection the keys made is said: the row's name, or how many rows. */
function announceSelection() {
  const items = selection.value
  if (items.length === 1) {
    announce(items[0]!.name)
  } else if (items.length > 1) {
    announce(t('files.selected', { n: items.length }, items.length))
  }
}

// --- the keys --------------------------------------------------------------

/** The region the keys belong to: the toolbar, the title and the list under them. */
const region = ref<HTMLElement | null>(null)
const listEl = ref<HTMLElement | null>(null)

let typed = ''
let typedTimer: ReturnType<typeof setTimeout> | undefined

/** ↑ and ↓ select the next row, ⇧ extends; from nothing, they start at an end. */
function moveCursor(step: 1 | -1, extend: boolean) {
  const keys = entryKeys.value
  if (!keys.length) {
    return
  }
  const at = cursor.value === null ? -1 : keys.indexOf(cursor.value)
  const next =
    at === -1 ? keys[step > 0 ? 0 : keys.length - 1]! : keys[Math.max(0, Math.min(keys.length - 1, at + step))]!
  if (extend && anchor !== null) {
    extendTo(next)
  } else {
    selectOnly(next)
  }
  scrollToRow(next)
  announceSelection()
}

function selectEdge(last: boolean) {
  const key = last ? entryKeys.value.at(-1) : entryKeys.value[0]
  if (key !== undefined) {
    selectOnly(key)
    scrollToRow(key)
    announceSelection()
  }
}

/** Letters typed in a row select the first name they start, as a file manager's do. */
function typeAhead(char: string) {
  clearTimeout(typedTimer)
  typed += char
  typedTimer = setTimeout(() => (typed = ''), TYPE_AHEAD_MS)
  const key = typeAheadMatch(entries.value, typed)
  if (key !== null) {
    selectOnly(key)
    scrollToRow(key)
    announceSelection()
  }
}

onBeforeUnmount(() => clearTimeout(typedTimer))

/**
 * Finder's keys, read at the window so they work after a click with nothing holding focus
 * (docs/web.md § Files, *The keyboard is Finder's*). Never from a text field, an open menu,
 * a dialog or the viewer — each owns its keys — nor from anything outside this screen's
 * region, the sidebar's links among them. The layout's `main` counts as nothing: a click on
 * the title or a gap focuses it, and in Safari so does a click on any button.
 */
function onKeydown(event: KeyboardEvent) {
  if (event.defaultPrevented || event.isComposing || openDocument.value || menu.value) {
    return
  }
  if (document.querySelector('[aria-modal="true"]')) {
    return
  }
  const target = event.target as HTMLElement | null
  if (target?.isContentEditable || target?.closest('input, textarea, select')) {
    return
  }
  if (target && target !== document.body && target.id !== 'content' && !region.value?.contains(target)) {
    return
  }
  // The Agent card owns its keys, and so does a press in it that left focus on the page:
  // Safari focuses no button it clicks (docs/web.md § The Files page's Agent card).
  if (agentCard.value?.contains(target) || (pressedInAgent && (target === document.body || target?.id === 'content'))) {
    return
  }
  // A focused button or link answers Return and Space itself.
  if ((event.key === 'Enter' || event.key === ' ') && target?.closest('button, a')) {
    return
  }
  const key = (spec: string) => matches(event, spec)
  const files = view.value === 'files'
  const one = selection.value.length === 1
  const act = (handler: () => unknown) => {
    event.preventDefault()
    if (!event.repeat) {
      void handler()
    }
  }

  if (confirming.value) {
    if (key('esc')) {
      event.preventDefault()
      cancelConfirm()
    }
    return
  }
  if (key('down') || key('up')) {
    event.preventDefault()
    moveCursor(key('down') ? 1 : -1, false)
  } else if (key('shift+down') || key('shift+up')) {
    event.preventDefault()
    moveCursor(key('shift+down') ? 1 : -1, true)
  } else if (key('home') || key('end')) {
    event.preventDefault()
    selectEdge(key('end'))
  } else if (key('mod+a')) {
    event.preventDefault()
    selectKeys(entryKeys.value)
    announceSelection()
  } else if (key('mod+down') || (!apple && key('enter'))) {
    act(() => one && openEntry(selection.value[0]!.key))
  } else if (files && ((apple && key('enter')) || key('f2'))) {
    act(() => one && startRename(selection.value[0]!.key))
  } else if (files && (key('esc') || key('mod+up'))) {
    if (currentFolder.value !== null) {
      event.preventDefault()
      goUp()
    }
  } else if (files && key('alt+mod+n')) {
    act(() => createEntry('folder'))
  } else if (files && key('mod+c')) {
    if (selection.value.length && !textSelected()) {
      act(copySelection)
    }
  } else if (files && key('mod+v')) {
    act(pasteHere)
  } else if (files && key('alt+mod+v')) {
    act(moveHere)
  } else if (files && key('mod+d')) {
    act(duplicateSelection)
  } else if (files && (key('mod+backspace') || key('delete'))) {
    act(() => trashItems(selection.value))
  } else if (!files && key('mod+backspace')) {
    act(putBackSelection)
  } else if (!files && (apple ? key('alt+mod+backspace') : key('delete'))) {
    act(askDelete)
  } else if (key('mod+z')) {
    act(() => stepHistory('undo'))
  } else if (key('shift+mod+z') || (!apple && key('mod+y'))) {
    act(() => stepHistory('redo'))
  } else if (event.key.length === 1 && event.key !== ' ' && !event.metaKey && !event.ctrlKey && !event.altKey) {
    typeAhead(event.key)
  }
}

onMounted(() => window.addEventListener('keydown', onKeydown))
onBeforeUnmount(() => window.removeEventListener('keydown', onKeydown))

// --- the menu --------------------------------------------------------------

/**
 * The menus (docs/web.md § Files, *The menus act on the selection*). A row's acts on the
 * selection — the row is selected first when it was not — and the list's own empty space
 * acts on the folder that is open, or on the whole Trash.
 */
type MenuOn = 'selection' | 'list'

/** `fromKey` is how it was opened: only then does the menu open with a row highlighted. */
const menu = ref<{ on: MenuOn; at: Point; fromKey?: boolean } | null>(null)
const press = useLongPress()

function openMenu(on: MenuOn, at: Point, fromKey = false) {
  // A menu opened by the platform's own long press must not be followed by ours.
  press.cancel()
  menu.value = { on, at, fromKey }
}

function openRowMenu(key: string, at: Point) {
  if (!selected.value.has(key)) {
    selectOnly(key)
  }
  openMenu('selection', at)
}

function openListMenu(at: Point) {
  clearSelection()
  openMenu('list', at)
}

/**
 * The keyboard's route in — the Menu key, or `Shift+F10` where there is no Menu key — with
 * the list focused. It has no pointer, so the menu opens under the row it is about, as
 * Windows and GNOME both do, or under the list with nothing selected.
 */
function onListKeydown(event: KeyboardEvent) {
  if (event.key !== 'ContextMenu' && !(event.key === 'F10' && event.shiftKey)) {
    return
  }
  event.preventDefault()
  const key = cursor.value !== null && selected.value.has(cursor.value) ? cursor.value : selection.value[0]?.key
  const row = key ? document.getElementById(rowId(key)) : null
  if (row) {
    const box = row.getBoundingClientRect()
    openMenu('selection', { x: box.left, y: box.bottom }, true)
  } else {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect()
    clearSelection()
    openMenu('list', { x: box.left, y: box.top }, true)
  }
}

function folderName(id: FolderId): string {
  return folders.value.find((folder) => folder.id === id)?.name ?? t('files.root')
}

/** The document the selection is, when it is one: what the menu's parse actions act on. */
const selectedDocument = computed(() => {
  const one = selection.value.length === 1 ? selection.value[0]! : null
  return one?.kind === 'file' ? documents.value.find((row) => row.id === one.id) : undefined
})

const menuItems = computed<MenuItem[]>(() => {
  const on = menu.value?.on
  if (!on) {
    return []
  }
  const items = selection.value
  if (view.value === 'trash') {
    if (on === 'list') {
      return [{ key: 'empty', label: t('files.emptyTrash'), icon: 'trash', danger: true, disabled: !trashTotal.value }]
    }
    return [
      { key: 'putBack', label: t('files.putBack'), icon: 'undo-2', shortcut: label('mod+backspace') },
      {
        key: 'deleteNow',
        label: t('files.deleteNow'),
        icon: 'x',
        danger: true,
        separated: true,
        shortcut: label(apple ? 'alt+mod+backspace' : 'delete'),
      },
    ]
  }
  if (on === 'list') {
    const copied = clipboard.value.length
    return [
      { key: 'upload', label: t('files.upload'), icon: 'upload' },
      { key: 'newDocument', label: t('files.newDocument'), icon: 'file-plus' },
      { key: 'newFolder', label: t('files.newFolder'), icon: 'plus', shortcut: label('alt+mod+n') },
      {
        key: 'paste',
        label: copied ? t('files.pasteItems', { n: copied }, copied) : t('files.paste'),
        icon: 'clipboard-paste',
        disabled: !copied,
        separated: true,
        shortcut: label('mod+v'),
      },
      ...(copied
        ? [
            {
              key: 'moveHere',
              label: t('files.moveHere', { n: copied }, copied),
              icon: 'folder-input' as const,
              shortcut: label('alt+mod+v'),
            },
          ]
        : []),
    ]
  }
  const one = items.length === 1 ? items[0]! : null
  const parse = selectedDocument.value
  return [
    ...(one
      ? [
          {
            key: 'open',
            // A failed parse opens on its original (docs/web.md § Files).
            label: t(parse && failedWithOriginal(parse) ? 'files.openOriginal' : 'files.open'),
            icon: one.kind === 'folder' ? ('folder-open' as const) : ('file-text' as const),
            shortcut: label(apple ? 'mod+down' : 'enter'),
            // A parse opens only once every page has succeeded (docs/web.md § Files).
            disabled: !!parse && isPending(parse),
          },
          // A file kept as it is: its bytes, saved (docs/web.md § Files).
          ...(parse?.kind === 'file'
            ? [{ key: 'download', label: t('files.download'), icon: 'download' as const }]
            : []),
          // A document's text, saved: `.md`, or a `.zip` with its pictures (docs/web.md § Files).
          ...(parse && (parse.kind === 'markdown' || parse.status === 'succeeded')
            ? [{ key: 'downloadMarkdown', label: t('files.downloadMarkdown'), icon: 'download' as const }]
            : []),
          // With no page missing (its format check failed), the retry is of the whole document;
          // the original, kept, is the reader's to save all the same.
          ...(parse?.status === 'failed'
            ? [
                {
                  key: 'retry',
                  label: t(parse.failed_pages ? 'files.retryFailed' : 'files.retryWhole'),
                  icon: 'rotate-ccw' as const,
                },
                ...(failedWithOriginal(parse)
                  ? [{ key: 'downloadOriginal', label: t('files.downloadOriginal'), icon: 'download' as const }]
                  : []),
              ]
            : []),
          // A failed re-convert is retried or let go; a new one replaces it as well.
          ...(parse?.status === 'succeeded' && parse.reconvert?.status === 'failed'
            ? [
                {
                  key: 'retryReconvert',
                  label: t(parse.reconvert.failed_pages ? 'files.retryFailed' : 'files.retryWhole'),
                  icon: 'rotate-ccw' as const,
                },
                { key: 'dismissReconvert', label: t('files.dismissReconvert'), icon: 'x' as const },
              ]
            : []),
          ...(parse?.status === 'succeeded' && !isReconverting(parse)
            ? [{ key: 'reconvert', label: t('files.reconvert'), icon: 'refresh' as const }]
            : []),
          { key: 'rename', label: t('files.rename'), icon: 'edit' as const, shortcut: label(apple ? 'enter' : 'f2') },
          // A PDF or an image kept as a file becomes a document from here (docs/web.md § Files).
          ...(parse && convertible(parse)
            ? [{ key: 'convert', label: t('files.convert'), icon: 'scan-text' as const, separated: true }]
            : []),
        ]
      : []),
    { key: 'copy', label: t('files.copy'), icon: 'copy', separated: !!one, shortcut: label('mod+c') },
    { key: 'duplicate', label: t('files.duplicate'), icon: 'copy-plus', shortcut: label('mod+d') },
    {
      key: 'trash',
      label: t('files.moveToTrash'),
      icon: 'trash',
      danger: true,
      separated: true,
      shortcut: label(apple ? 'mod+backspace' : 'delete'),
    },
  ]
})

/** The menu's accessible name is what it acts on — the only place that is ever said. */
const menuLabel = computed(() => {
  const on = menu.value?.on
  if (!on) {
    return ''
  }
  if (on === 'list') {
    return t('files.menuFor', { name: view.value === 'trash' ? t('files.tabTrash') : folderName(currentFolder.value) })
  }
  const items = selection.value
  return items.length === 1
    ? t('files.menuFor', { name: items[0]!.name })
    : t('files.menuForItems', { n: items.length }, items.length)
})

function runMenu(action: string) {
  const items = selection.value
  switch (action) {
    case 'open':
      return items[0] && openEntry(items[0].key)
    // The retry dialog straight away, without the viewer a failed parse opens on.
    case 'retry': {
      const document = selectedDocument.value
      if (document) {
        retrying.value = document
      }
      return
    }
    case 'rename':
      return items[0] && startRename(items[0].key)
    case 'download':
      return items[0] && downloadFile(documentFileUrl(items[0].id, true))
    case 'downloadOriginal':
      return items[0] && downloadFile(documentOriginalUrl(items[0].id, true))
    case 'downloadMarkdown':
      return items[0] && downloadFile(documentExportUrl(items[0].id))
    case 'convert': {
      const document = selectedDocument.value
      if (document) {
        convertingView.value = null
        converting.value = document
      }
      return
    }
    case 'reconvert':
    case 'retryReconvert':
    case 'dismissReconvert': {
      const document = selectedDocument.value
      if (!document) {
        return
      }
      if (action === 'reconvert') {
        reconverting.value = document
      } else if (action === 'retryReconvert') {
        retrying.value = reconvertRetry(document)
      } else {
        return run(() => dismissReconvert(document.id))
      }
      return
    }
    case 'copy':
      return copySelection()
    case 'duplicate':
      return duplicateSelection()
    case 'trash':
      return trashItems(items)
    case 'upload':
      return pickFiles(currentFolder.value)
    case 'newDocument':
      return createEntry('file')
    case 'newFolder':
      return createEntry('folder')
    case 'paste':
      return pasteHere()
    case 'moveHere':
      return moveHere()
    case 'putBack':
      return putBackSelection()
    case 'deleteNow':
      return askDelete()
    case 'empty':
      return askEmpty()
  }
}

// --- dragging --------------------------------------------------------------

/**
 * Drag state, and the one rule that keeps it honest: `dragover` decides everything.
 *
 * It fires continuously on exactly one innermost element and bubbles to the window, so the
 * handler nearest the pointer claims the event and the window clears whatever went
 * unclaimed (lib/dnd.ts). `dragleave` is deliberately not used anywhere here — it fires for
 * every child element a pointer crosses, so a row made of an icon and a name unlights
 * itself halfway across, and browsers disagree about what `relatedTarget` holds on a drag.
 */

/** The rows a drag inside the page carries: the selection when it started. Read only while
 *  the drag carries `ROWS_DRAG_TYPE`, so a drag from elsewhere never finds stale rows here. */
let draggedRows: Entry[] = []
/** The folder a drag is over — the one drawn as the target — or the Trash's tab. */
const dropTarget = ref<FolderId | 'trash' | undefined>(undefined)
/** A drag carrying files is somewhere over the window. */
const fileDrag = ref(false)
/** …and it is over the list, so the overlay names where a drop would land. */
const fileOverList = ref(false)
/** Rows from another folder are over the list, which they would move into. */
const rowsOverList = ref(false)

/** How long the page waits for the next drag event before assuming the drag is gone. */
const DRAG_IDLE_MS = 700
let dragWatchdog: ReturnType<typeof setTimeout> | undefined

/**
 * How long an unlit frame has to last before the target really goes out.
 *
 * A pointer crossing the rule between two rows lands one `dragover` on the table that holds
 * them, and the browser dispatches the odd frame on a parent during a fast move. Both are
 * single events between two that claim the same row, and unlighting on them makes the target
 * blink all the way down the list. So the clear is scheduled, and the next claim cancels it.
 */
const TARGET_CLEAR_MS = 80
let clearTargetTimer: ReturnType<typeof setTimeout> | undefined
let springTimer: ReturnType<typeof setTimeout> | undefined

/** The rows this drag carries, when it is a drag of this page's rows. */
function rowsOf(event: DragEvent): Entry[] {
  return carries(event.dataTransfer, ROWS_DRAG_TYPE) ? draggedRows : []
}

/** ⌥ as it drops copies, as in Finder — Ctrl off Apple platforms, as in Explorer. */
function copyDrop(event: DragEvent): boolean {
  return apple ? event.altKey : event.ctrlKey
}

/**
 * Whether these rows can land in `target`. A copy may land beside its original; a move may
 * not, and no folder goes into its own subtree either way. Takes the rows rather than reading
 * them from state, because the drop handler has to ask *after* it has let go of the drag.
 */
function canDropInto(items: Entry[], target: FolderId, copy: boolean): boolean {
  if (!items.length) {
    return false
  }
  return items.every((item) => {
    if (item.kind === 'folder' && target !== null && subtreeIds(folders.value, item.id).has(target)) {
      return false
    }
    return copy || liveRow(item)?.parent !== target
  })
}

function startDrag(event: DragEvent, key: string) {
  if (!selected.value.has(key)) {
    selectOnly(key)
  }
  draggedRows = selection.value
  if (event.dataTransfer) {
    // Firefox starts no drag at all unless a payload is set; the names are what a drop
    // outside the page gets.
    event.dataTransfer.setData('text/plain', draggedRows.map((item) => item.name).join('\n'))
    event.dataTransfer.setData(ROWS_DRAG_TYPE, '')
    event.dataTransfer.effectAllowed = 'copyMove'
  }
}

function holdTarget() {
  clearTimeout(clearTargetTimer)
  clearTargetTimer = undefined
}

function releaseTarget() {
  if (clearTargetTimer !== undefined || dropTarget.value === undefined) {
    return
  }
  clearTargetTimer = setTimeout(() => {
    dropTarget.value = undefined
    clearTargetTimer = undefined
  }, TARGET_CLEAR_MS)
}

/**
 * Folders spring open: a drag resting on a folder row or a crumb opens that folder under it,
 * so a drag goes down any number of levels (docs/web.md § Files, *Moving*). Leaving the
 * target — another target, or none — starts the wait again.
 */
watch(dropTarget, (target) => {
  clearTimeout(springTimer)
  if (target === undefined || target === 'trash' || target === currentFolder.value) {
    return
  }
  springTimer = setTimeout(() => {
    if (dropTarget.value === target) {
      dropTarget.value = undefined
      openFolder(target)
    }
  }, SPRING_MS)
})

/** Everything a finished or abandoned drag leaves behind. */
function endDrag() {
  clearTimeout(dragWatchdog)
  dragWatchdog = undefined
  clearTimeout(springTimer)
  holdTarget()
  draggedRows = []
  dropTarget.value = undefined
  fileDrag.value = false
  fileOverList.value = false
  rowsOverList.value = false
}

/**
 * A drag from the desktop ends with no event this page can rely on — it can be carried out
 * of the window, and `dragend` fires on the source, which is another application. So the
 * flags a drag sets expire on their own if drag events stop arriving. `draggedRows` is not
 * touched: a drag of the page's rows does get its `dragend`, and dropping it after a trip
 * outside the window has to still work.
 */
function dragGoneIdle() {
  fileDrag.value = false
  fileOverList.value = false
  rowsOverList.value = false
  holdTarget()
  dropTarget.value = undefined
}

function onWindowDragOver(event: DragEvent) {
  const claim = dragClaim(event)
  const files = carriesFiles(event.dataTransfer)

  fileDrag.value = files
  fileOverList.value = files && claim === 'list'
  rowsOverList.value = !files && claim === 'list'
  if (claim === 'target') {
    holdTarget()
  } else {
    releaseTarget()
  }
  if (claim === undefined && files) {
    // Nothing on this page wants it. Swallowing it anyway is the point: a file dropped on
    // a page that ignores it becomes a navigation, and the browser would replace the app
    // with the PDF — in the middle of an upload, with a queue still in memory.
    event.preventDefault()
    setDropEffect(event, 'none')
  }

  clearTimeout(dragWatchdog)
  dragWatchdog = setTimeout(dragGoneIdle, DRAG_IDLE_MS)
}

function onWindowDrop(event: DragEvent) {
  // Preventing the default on `dragover` alone is not enough; the drop itself navigates.
  if (!event.defaultPrevented && carriesFiles(event.dataTransfer)) {
    event.preventDefault()
  }
  endDrag()
}

onMounted(() => {
  window.addEventListener('dragover', onWindowDragOver)
  window.addEventListener('drop', onWindowDrop)
  // The row that started the drag can be replaced by a poll, or left behind by a folder
  // springing open, while the drag is in the air; its own `dragend` then never arrives.
  window.addEventListener('dragend', endDrag)
})

onBeforeUnmount(() => {
  window.removeEventListener('dragover', onWindowDragOver)
  window.removeEventListener('drop', onWindowDrop)
  window.removeEventListener('dragend', endDrag)
  clearTimeout(dragWatchdog)
  clearTimeout(clearTargetTimer)
  clearTimeout(springTimer)
})

/** Rows dropped on a folder: moved into it, or copied with the copy key held. */
function dropRows(items: Entry[], target: FolderId, copy: boolean) {
  if (!canDropInto(items, target, copy)) {
    return
  }
  void (copy ? copyInto(items, target) : moveInto(items, target))
}

/**
 * A drop on a folder row or a breadcrumb. Files are not theirs to take: the overlay names
 * the open folder while a file drag is up, and a row quietly landing them somewhere else
 * would make the page lie about where a document went. Letting the event through puts them
 * where the overlay said.
 */
function onTargetDrop(target: FolderId, event: DragEvent) {
  if (carriesFiles(event.dataTransfer)) {
    return
  }
  event.preventDefault()
  event.stopPropagation()
  const items = rowsOf(event)
  const copy = copyDrop(event)
  endDrag()
  dropRows(items, target, copy)
}

function onTargetDragOver(event: DragEvent, target: FolderId) {
  const copy = copyDrop(event)
  if (carriesFiles(event.dataTransfer) || !canDropInto(rowsOf(event), target, copy)) {
    return
  }
  event.preventDefault()
  claimDrag(event, 'target')
  setDropEffect(event, copy ? 'copy' : 'move')
  holdTarget()
  dropTarget.value = target
}

/** The Trash's tab takes the page's rows: a drop there moves them to the Trash. */
function onTrashTabDragOver(event: DragEvent) {
  if (view.value !== 'files' || !rowsOf(event).length) {
    return
  }
  event.preventDefault()
  claimDrag(event, 'target')
  setDropEffect(event, 'move')
  holdTarget()
  dropTarget.value = 'trash'
}

function onTrashTabDrop(event: DragEvent) {
  const items = rowsOf(event)
  if (view.value !== 'files' || !items.length) {
    return
  }
  event.preventDefault()
  endDrag()
  void trashItems(items)
}

/** The list itself: where files from the desktop land, and rows a folder sprang open for. */
function onListDragOver(event: DragEvent) {
  if (view.value !== 'files') {
    return
  }
  if (carriesFiles(event.dataTransfer)) {
    event.preventDefault()
    claimDrag(event, 'list')
    setDropEffect(event, 'copy')
    return
  }
  const copy = copyDrop(event)
  if (dragClaim(event) || !canDropInto(rowsOf(event), currentFolder.value, copy)) {
    return
  }
  event.preventDefault()
  claimDrag(event, 'list')
  setDropEffect(event, copy ? 'copy' : 'move')
}

function onListDrop(event: DragEvent) {
  const files = droppedFiles(event)
  const items = rowsOf(event)
  const copy = copyDrop(event)
  endDrag()
  if (view.value !== 'files') {
    return
  }
  if (files.length) {
    addToQueue(files, currentFolder.value)
    return
  }
  dropRows(items, currentFolder.value, copy)
}

/** What every selectable row carries, in either tab: its selection, its gestures. */
function entryAttrs(key: string): Record<string, unknown> {
  const isSelected = selected.value.has(key)
  return {
    id: rowId(key),
    'aria-selected': isSelected ? 'true' : 'false',
    onClick: (event: MouseEvent) => onRowClick(event, key),
    onDblclick: (event: MouseEvent) => onRowDblclick(event, key),
    onContextmenu: (event: MouseEvent) => {
      event.preventDefault()
      // The list under the row is a target too; the innermost thing under the pointer wins.
      event.stopPropagation()
      openRowMenu(key, { x: event.clientX, y: event.clientY })
    },
    ...press.on((at) => openRowMenu(key, at)),
  }
}

function rowAttrs(row: Row): Record<string, unknown> {
  if (row.kind === 'upload') {
    // A file still going up has nothing to act on. The gesture falls through to the list,
    // whose menu is the right one for it anyway.
    return {}
  }
  const editing = renaming.value?.key === row.key
  const base: Record<string, unknown> = {
    ...entryAttrs(row.key),
    // A field being typed in is not a handle: its text is selected by dragging.
    draggable: editing ? 'false' : 'true',
    onDragstart: (event: DragEvent) => startDrag(event, row.key),
    onDragend: endDrag,
  }
  const lit = { selected: selected.value.has(row.key), editing }
  if (row.kind === 'file') {
    return { ...base, class: { ...lit, file: true, revealed: revealed.value.has(row.key) } }
  }
  return {
    ...base,
    class: { ...lit, folder: true, revealed: revealed.value.has(row.key), 'drop-target': dropTarget.value === row.folder.id },
    onDragover: (event: DragEvent) => onTargetDragOver(event, row.folder.id),
    onDrop: (event: DragEvent) => onTargetDrop(row.folder.id, event),
  }
}

function trashRowAttrs(row: TrashRow): Record<string, unknown> {
  return { ...entryAttrs(row.key), class: { selected: selected.value.has(row.key) } }
}

/** The row the keys are on, for the list's `aria-activedescendant`. */
const activeRow = computed(() =>
  cursor.value !== null && entryKeys.value.includes(cursor.value) ? rowId(cursor.value) : undefined,
)

// A reload onto a new build would drop files still waiting to upload, a name being typed,
// a reader's place or what the Agent card holds — so it waits for all four to be over
// (docs/web.md § Rules).
useBuildHold(
  () =>
    queue.value.length > 0 || renaming.value !== null || openDocument.value !== null || !!agentCard.value?.holds,
)
</script>

<template>
  <div ref="region" class="library" @pointerdown.capture="onPointerDown">
    <input
      ref="fileInput"
      class="sr-only"
      type="file"
      multiple
      @change="onPicked"
    >
    <!-- Under the Agent card's phone sheet the list is out of reach: neither Tab nor a screen
         reader goes into what the sheet covers. -->
    <UiScreen class="list-screen" :inert="!!agentCard?.sheet">
      <template #toolbar-start>
        <UiSegmented glass role="tablist" :aria-label="t('files.tabs')">
          <button
            id="files-tab-files"
            type="button"
            role="tab"
            class="segment"
            :class="{ active: view === 'files' }"
            :aria-selected="view === 'files'"
            aria-controls="files-panel"
            :tabindex="view === 'files' ? 0 : -1"
            @click="showView('files')"
            @keydown="onTabKeydown"
          >
            {{ t('files.tabFiles') }}
          </button>
          <!-- Also a drop target: rows dragged here go to the Trash. -->
          <button
            id="files-tab-trash"
            type="button"
            role="tab"
            class="segment"
            :class="{ active: view === 'trash', target: dropTarget === 'trash' }"
            :aria-selected="view === 'trash'"
            aria-controls="files-panel"
            :tabindex="view === 'trash' ? 0 : -1"
            @click="showView('trash')"
            @keydown="onTabKeydown"
            @dragover="onTrashTabDragOver"
            @drop="onTrashTabDrop"
          >
            {{ t('files.tabTrash') }}
            <span v-if="trashTotal" class="tab-count">{{ trashTotal }}</span>
          </button>
        </UiSegmented>
      </template>

      <!-- The list menu's commonest items, one press away (docs/web.md § Files). -->
      <template #toolbar>
        <template v-if="view === 'files'">
          <UiCapsule class="toolbar-actions" :label="t('files.actions')">
            <UiButton
              variant="ghost"
              icon-only
              :label="t('files.newDocument')"
              :disabled="busy"
              @click="createEntry('file')"
            >
              <template #icon><UiIcon name="file-plus" /></template>
            </UiButton>
            <UiButton
              variant="ghost"
              icon-only
              :label="t('files.newFolder')"
              :disabled="busy"
              @click="createEntry('folder')"
            >
              <template #icon><UiIcon name="folder-plus" /></template>
            </UiButton>
            <UiButton
              variant="ghost"
              icon-only
              :label="t('common.refresh')"
              :loading="pending"
              @click="refresh"
            >
              <template #icon><UiIcon name="refresh" /></template>
            </UiButton>
            <!-- The Agent card's toggle, after a thin rule (docs/web.md § The Files page's
                 Agent card). -->
            <span class="capsule-rule" aria-hidden="true" />
            <UiButton
              ref="agentToggle"
              variant="ghost"
              icon-only
              :label="t('viewer.agentLabel')"
              :aria-pressed="agentOpen ? 'true' : 'false'"
              @click="agentOpen = !agentOpen"
            >
              <template #icon><UiIcon name="message-circle" /></template>
            </UiButton>
          </UiCapsule>
          <UiButton class="upload" variant="primary" size="lg" icon-only :label="t('files.upload')" @click="pickFiles(currentFolder)">
            <template #icon><UiIcon name="upload" /></template>
          </UiButton>
          <!-- Drawn instead of the two above where they do not fit beside the tabs. -->
          <UiCapsule class="toolbar-more" :label="t('files.actions')">
            <UiButton
              ref="toolbarMoreButton"
              variant="ghost"
              icon-only
              :label="t('viewer.more')"
              aria-haspopup="menu"
              :aria-expanded="toolbarMore ? 'true' : 'false'"
              @click="toggleToolbarMore"
            >
              <template #icon><UiIcon name="ellipsis" /></template>
            </UiButton>
          </UiCapsule>
          <UiContextMenu
            v-if="toolbarMore"
            :at="toolbarMore"
            :items="toolbarMoreItems"
            :label="t('viewer.more')"
            :focus-first="toolbarMoreFromKey"
            @select="onToolbarMoreSelect"
            @close="closeToolbarMore"
          />
        </template>
        <UiButton v-else variant="danger" size="lg" :disabled="!trashTotal || busy" @click="askEmpty">
          {{ t('files.emptyTrash') }}
        </UiButton>
      </template>

      <!-- The open folder's breadcrumb is the screen's large title. Each crumb is also a drop
           target: dropping a row on the folder you came from is how a file manager moves
           something back up a level. -->
      <template #title>
        <UiPageHeader :title="view === 'trash' ? t('files.tabTrash') : undefined">
          <template v-if="view === 'files'" #title>
            <span class="crumbs">
              <template v-for="(crumb, index) in crumbPath" :key="crumb.id ?? 'root'">
                <UiIcon v-if="index" class="crumb-sep" name="chevron-right" />
                <button
                  type="button"
                  class="crumb"
                  :class="{ current: index === crumbPath.length - 1, target: dropTarget === crumb.id }"
                  :aria-current="index === crumbPath.length - 1 ? 'page' : undefined"
                  @click="openCrumb(crumb.id)"
                  @dragover="onTargetDragOver($event, crumb.id)"
                  @drop="onTargetDrop(crumb.id, $event)"
                >
                  {{ crumb.name }}
                </button>
              </template>
            </span>
          </template>
          <span v-if="data" class="tabular">
            {{
              view === 'files'
                ? selection.length > 1
                  ? t('files.selectedCount', { selected: selection.length, n: rows.length })
                  : t('files.itemCount', { n: rows.length }, rows.length)
                : selection.length > 1
                  ? t('files.selectedCount', { selected: selection.length, n: trashTotal })
                  : t('files.itemCount', { n: trashTotal }, trashTotal)
            }}
          </span>
          <!-- A fact the list cannot show: the worker deletes an item for good once it has
               been in the Trash this long (docs/workspace.md § The Trash). Nothing is said
               where the Trash is never emptied (0), nor over an empty Trash. -->
          <span v-if="data && view === 'trash' && trashTotal && trashRetentionDays">
            {{ t('files.trashRetention', { n: trashRetentionDays }, trashRetentionDays) }}
          </span>
        </UiPageHeader>
      </template>

      <!-- The whole data region is a drop target for files from the desktop; the overlay
           says which folder they would land in, and nothing else.

           It is also the open folder's own menu and the selection's keyboard home — which
           is why it takes a tab stop: this is where a keyboard reaches the list's menu. -->
      <div
        id="files-panel"
        ref="listEl"
        class="contents"
        :class="{ 'rows-target': rowsOverList, 'keyboard-focus': keyboardFocus }"
        role="tabpanel"
        :aria-labelledby="`files-tab-${view}`"
        tabindex="0"
        :aria-activedescendant="activeRow"
        v-bind="press.on((at) => openListMenu(at))"
        @click="onListClick"
        @dragover="onListDragOver"
        @drop.prevent="onListDrop"
        @contextmenu.prevent="openListMenu({ x: $event.clientX, y: $event.clientY })"
        @keydown="onListKeydown"
      >
        <UiPanel>
          <UiBanner v-if="errorMessage" class="state" tone="error">{{ errorMessage }}</UiBanner>
          <UiBanner v-if="mutationError" class="state" tone="error">
            {{ mutationError }}
            <template #actions>
              <UiButton variant="ghost" size="xs" @click="mutationError = null">
                {{ t('common.close') }}
              </UiButton>
            </template>
          </UiBanner>
          <UiBanner v-if="storageFull" class="state" tone="error">
            {{ t('files.storageFull') }}
            <template #actions>
              <UiButton variant="ghost" size="xs" :to="localePath('/pricing')">
                {{ t('credits.seePlans') }}
              </UiButton>
              <UiButton variant="ghost" size="xs" @click="storageFull = false">
                {{ t('common.close') }}
              </UiButton>
            </template>
          </UiBanner>

          <!-- The two deletes nothing can undo ask here, not in a dialog: nothing else on
               the page is held up while the question stands. -->
          <UiBanner v-if="view === 'trash' && confirming" class="state" tone="error">
            {{ confirmText }}
            <template #actions>
              <UiButton ref="confirmCancel" variant="ghost" size="xs" :disabled="busy" @click="cancelConfirm">
                {{ t('common.cancel') }}
              </UiButton>
              <UiButton variant="danger" size="xs" :loading="busy" @click="confirmDelete">
                {{ t('files.deleteForGood') }}
              </UiButton>
            </template>
          </UiBanner>

          <UiSkeleton v-if="!data && !errorMessage" class="state" :rows="6" />

          <template v-else-if="data && view === 'files'">
            <UiEmptyState
              v-if="!rows.length"
              :title="currentFolder === null ? t('files.empty') : t('files.emptyFolder')"
            />

            <UiDataTable
              v-else
              class="files-table"
              role="grid"
              aria-multiselectable="true"
              :columns="columns"
              :rows="rows"
              :row-key="(row) => row.key"
              :row-attrs="rowAttrs"
              :caption="t('files.headTitle')"
            >
              <template #cell-name="{ row }">
                <span
                  v-if="row.kind === 'upload'"
                  class="entry pendingup"
                  :title="row.upload.name"
                >
                  <UiIcon :name="uploadGlyph(row.upload)" />
                  <span class="entry-name">{{ row.upload.name }}</span>
                  <span
                    class="entry-state"
                    role="img"
                    :title="t(row.upload.state === 'uploading' ? 'files.uploading' : 'files.waiting')"
                    :aria-label="t(row.upload.state === 'uploading' ? 'files.uploading' : 'files.waiting')"
                  >
                    <UiSpinner />
                  </span>
                </span>

                <span
                  v-else
                  class="entry"
                  :class="{ failed: row.kind === 'file' && row.document.status === 'failed' }"
                  :title="row.kind === 'folder' ? row.folder.name : row.document.name"
                >
                  <UiIcon
                    :class="{ 'folder-glyph': row.kind === 'folder' }"
                    :name="row.kind === 'folder' ? 'folder' : documentGlyph(row.document)"
                  />
                  <UiTextInput
                    v-if="renaming?.key === row.key"
                    ref="renameField"
                    v-model="renaming.value"
                    class="rename"
                    :aria-label="t('files.nameLabel')"
                    :maxlength="row.kind === 'folder' ? FOLDER_NAME_MAX : DOCUMENT_NAME_MAX"
                    :readonly="renaming.busy"
                    @keydown="onRenameKeydown"
                    @blur="onRenameBlur"
                    @click.stop
                    @dblclick.stop
                    @contextmenu.stop
                  />
                  <span v-else class="entry-name">
                    {{ row.kind === 'folder' ? row.folder.name : row.document.name }}
                  </span>
                  <!-- Only a document that is not simply ready says anything: what is in
                       flight, or what failed. -->
                  <span
                    v-if="rowStates.get(row.key)?.progress"
                    class="entry-progress"
                    role="progressbar"
                    aria-valuemin="0"
                    :aria-valuemax="rowStates.get(row.key)!.progress!.total"
                    :aria-valuenow="rowStates.get(row.key)!.progress!.done"
                    :title="rowStates.get(row.key)!.label"
                    :aria-label="rowStates.get(row.key)!.label"
                  >
                    <span class="track">
                      <span
                        class="fill"
                        :style="{
                          width: `${(rowStates.get(row.key)!.progress!.done / rowStates.get(row.key)!.progress!.total) * 100}%`,
                        }"
                      />
                    </span>
                    <span class="count" aria-hidden="true">{{
                      t('files.progressShort', rowStates.get(row.key)!.progress!)
                    }}</span>
                  </span>
                  <span
                    v-else-if="rowStates.has(row.key)"
                    class="entry-state"
                    :class="{ failed: rowStates.get(row.key)!.failed }"
                    role="img"
                    :title="rowStates.get(row.key)!.label"
                    :aria-label="rowStates.get(row.key)!.label"
                  >
                    <UiIcon v-if="rowStates.get(row.key)!.failed" name="circle-alert" />
                    <UiSpinner v-else />
                  </span>
                </span>
              </template>

              <!-- What a row is, in words: a document by what it was converted from, a file by
                   its type (docs/web.md § Files, *Four columns*). A row still going up says
                   nothing yet: what it lands as is the server's to decide. -->
              <template #cell-kind="{ row }">
                <span class="muted">
                  <template v-if="row.kind === 'folder'">{{ t('files.kinds.folder') }}</template>
                  <template v-else-if="row.kind === 'file'">{{ kindLabel(row.document) }}</template>
                </span>
              </template>

              <template #cell-size="{ row }">
                <span class="muted">
                  <template v-if="row.kind === 'file' && typeof row.document.storage_bytes === 'number'">
                    {{ formatBytes(row.document.storage_bytes, locale) }}
                  </template>
                  <template v-else-if="row.kind === 'upload'">
                    {{ formatBytes(row.upload.size, locale) }}
                  </template>
                </span>
              </template>

              <template #cell-added="{ row }">
                <span class="muted">
                  <template v-if="row.kind === 'folder'">
                    {{ formatShortDateTime(row.folder.created_at, locale) }}
                  </template>
                  <template v-else-if="row.kind === 'file'">
                    {{ formatShortDateTime(row.document.created_at, locale) }}
                  </template>
                </span>
              </template>
            </UiDataTable>
          </template>

          <template v-else-if="data">
            <UiEmptyState v-if="!trashRows.length" :title="t('files.trashEmpty')" />

            <UiDataTable
              v-else
              class="trash-table"
              role="grid"
              aria-multiselectable="true"
              :columns="trashColumns"
              :rows="trashRows"
              :row-key="(row) => row.key"
              :row-attrs="trashRowAttrs"
              :caption="t('files.trashRegion')"
            >
              <template #cell-name="{ row }">
                <span class="entry" :title="row.kind === 'folder' ? row.folder.name : row.document.name">
                  <UiIcon
                    :class="{ 'folder-glyph': row.kind === 'folder' }"
                    :name="row.kind === 'folder' ? 'folder' : documentGlyph(row.document)"
                  />
                  <span class="entry-name">{{ row.kind === 'folder' ? row.folder.name : row.document.name }}</span>
                </span>
              </template>

              <template #cell-origin="{ row }">
                <span
                  class="entry origin"
                  :title="originPath(row.kind === 'folder' ? row.folder.origin : row.document.origin)"
                >
                  <UiIcon name="folder" />
                  <span class="entry-name">
                    {{ originName(row.kind === 'folder' ? row.folder.origin : row.document.origin) }}
                  </span>
                </span>
              </template>

              <template #cell-size="{ row }">
                <span class="muted">
                  <template v-if="row.kind === 'folder'">
                    {{ t('files.itemCount', { n: row.folder.items }, row.folder.items) }}
                  </template>
                  <template v-else-if="typeof row.document.storage_bytes === 'number'">
                    {{ formatBytes(row.document.storage_bytes, locale) }}
                  </template>
                </span>
              </template>

              <template #cell-trashed="{ row }">
                <span class="muted">{{ formatShortDateTime(trashedAt(row), locale) }}</span>
              </template>
            </UiDataTable>
          </template>
        </UiPanel>

        <!-- Where the files would land. A destination, not an instruction. -->
        <div v-if="fileOverList" class="dropzone">
          <div class="dropzone-mark">
            <UiIcon name="folder-open" />
            <span>{{ crumbPath[crumbPath.length - 1]!.name }}</span>
          </div>
        </div>

        <PaneFoot :hint="false" :back="null" :note="note" @undo="stepHistory('undo')" @hold="holdNote" />
        <p class="sr-only" role="status" aria-live="polite">{{ liveText }}</p>
      </div>
    </UiScreen>

    <!-- The agent about the whole library, beside the list (docs/web.md § The Files page's
         Agent card). Under a viewer it is inert: the viewer's own card is the one in use. -->
    <FilesAgent
      ref="agentCard"
      v-model:open="agentOpen"
      :library="agentPlace"
      :undo-library="undoAgentStep"
      :covered="openDocument !== null"
      @close="closeAgent"
      @library="onAgentLibrary"
      @filed="refresh()"
      @open-files="openFromAgent"
      @rows-dropped="onAgentRows"
    />

    <UiContextMenu
      v-if="menu"
      :at="menu.at"
      :items="menuItems"
      :label="menuLabel"
      :focus-first="menu.fromKey"
      @select="runMenu"
      @close="menu = null"
    />

    <RetryDialog
      v-if="retrying"
      :key="retrying.id"
      :document="retrying"
      @retried="onRetried"
      @refused="creditsRefusal = $event; retrying = null"
      @close="retrying = null"
    />

    <ReconvertDialog
      v-if="reconverting"
      :key="reconverting.id"
      :document="reconverting"
      @started="onReconvertStarted"
      @close="reconverting = null"
    />

    <ConvertDialog
      v-if="converting"
      :key="converting.id"
      :document="converting"
      :view="convertingView"
      @converted="onConverted"
      @refused="creditsRefusal = $event; converting = null"
      @close="converting = null"
    />

    <CreditsDialog
      v-if="creditsRefusal"
      :refusal="creditsRefusal"
      action="parse"
      @close="creditsRefusal = null"
    />

    <!-- A file that is neither a PDF nor an image opens in its own viewer: the file itself,
         no result to read (docs/web.md § Files). A PDF or an image opens in the result
         viewer whether it is converted or not — on its original alone until it is. A
         document's is keyed per document, and per parse: reopening on another file, or a
         re-convert taken in, resets scroll and page state and reads the copy again. Only a
         finished parse opens, so `pending` is its one read of the result. -->
    <FileViewer
      v-if="openDocument && openDocument.kind === 'file' && !originalKind(openDocument)"
      :key="openDocument.id"
      :document="openDocument"
      :facts="openFileFacts"
      @close="openDocument = null"
      @rename="renameOpen"
      @duplicate="duplicateOpen"
      @show="showOpenInFiles"
      @trash="trashOpen"
    />
    <LazyResultViewer
      v-else-if="openDocument"
      :key="`${openDocument.id}:${openDocument.job_id}:${openDocument.status === 'failed' ? 'failed' : 'parsed'}`"
      :title="openDocument.name"
      :result="results.get(openDocument.id) ?? null"
      :pending="!results.has(openDocument.id) && loadingResults.has(openDocument.id)"
      :error-message="resultErrors.get(openDocument.id) ?? null"
      :figure-base="openDocument.kind === 'markdown' ? null : documentFiguresBase(openDocument.id)"
      :image-base="documentImagesBase(openDocument.id)"
      :document-id="openConverted ? openDocument.id : null"
      :markdown-document="openDocument.kind === 'markdown'"
      :initial-block="linkedBlock?.id === openDocument.id ? linkedBlock.anchor : null"
      :reconvert-note="reconvertNote"
      :initial-view="initialView(openDocument, defaultView)"
      :original="openOriginal"
      :convertible="convertible(openDocument)"
      :facts="openFileFacts"
      :failure="openFailure"
      @view="recordView(openDocument, $event)"
      @convert="convertOpen"
      @retry="retrying = openDocument"
      @filed="refresh()"
      @rename="renameOpen"
      @duplicate="duplicateOpen"
      @show="showOpenInFiles"
      @trash="trashOpen"
      @close="openDocument = null"
    />
  </div>
</template>

<style scoped>
/* The page's one box and the region the keys belong to: the list's screen, then the Agent
   card beside it when it is open. */
.library {
  position: relative;
  display: flex;
  min-width: 0;
  min-height: 0;
}

.list-screen {
  flex: 1 1 auto;
  container: files-screen / inline-size;
}

/* --- Toolbar -------------------------------------------------------------- */

/* The Trash's count, a step quieter than its name. */
.tab-count {
  color: var(--muted);
  font-weight: var(--weight-normal);
  font-variant-numeric: tabular-nums;
}

/* Lit only while rows are dragged over it — a drop target, so the accent, as a crumb's. */
.segmented .segment.target {
  background: var(--accent);
  color: var(--accent-fg);
}

.segmented .segment.target .tab-count {
  color: inherit;
}

/* The drop surface: it has to be the box the panel fills, so the overlay can cover exactly
   the list and nothing else. It is also the list's menu target and a tab stop. */
.contents {
  position: relative;
  display: grid;
  grid-template-rows: minmax(0, 1fr);
  min-width: 0;
  min-height: 0;
  border-radius: var(--radius-lg);
  container: files-list / inline-size;
}

/* Its ring is the keyboard's, set by `keyboardFocus` rather than `:focus-visible`, which a key
   pressed after a click turns on (docs/web.md § Files), and drawn inside its edge. With the
   ring off, the selected rows' accent fill says the list holds focus. */
.contents:focus {
  outline: none;
}

.contents.keyboard-focus:focus {
  outline: 2px solid var(--accent);
  outline-offset: -2px;
}

/* Rows from another folder over the list they would move into: its edge, as a drop target's. */
.contents.rows-target {
  box-shadow: inset 0 0 0 2px var(--accent);
}

.state {
  margin-top: var(--space-4);
}

/* --- Breadcrumb ----------------------------------------------------------- */

/* The large title, made of the places you can go back to: the open folder in the ink, the
   ones above it muted, each a button and a drop target. */
.crumbs {
  display: flex;
  align-items: center;
  gap: var(--space-1);
  min-width: 0;
  overflow: hidden;
}

.crumb {
  min-width: 0;
  max-width: 22ch;
  padding: 0;
  border: none;
  background: none;
  color: var(--muted);
  font: inherit;
  letter-spacing: inherit;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  cursor: pointer;
  transition: color var(--duration-fast) var(--ease);
}

.crumb:hover {
  color: var(--ink);
}

.crumb.current {
  flex-shrink: 0;
  max-width: 100%;
  color: var(--ink);
  cursor: default;
}

/* Lit only while a drag is over it. Underlined rather than boxed: a crumb is a word in a
   heading, and a box around one word would jump the line. */
.crumb.target {
  color: var(--accent);
  box-shadow: inset 0 -2px 0 var(--accent);
}

.crumb-sep {
  width: 20px;
  height: 20px;
  flex-shrink: 0;
  color: var(--faint);
}

/* --- Rows ----------------------------------------------------------------- */

/* Not `cell-block`: that is `UiDataTable`'s ellipsis helper for a cell whose content is one
   block, and its `display: block` would flatten this row of icon-and-name. The clipping it
   provides is done here instead, on the name itself. */
.entry {
  display: flex;
  align-items: center;
  gap: 10px;
  max-width: 100%;
  min-width: 0;
  color: var(--ink);
  /* No intrinsic width of its own: a long name would otherwise widen its column past the list,
     which never scrolls sideways (*A narrow list drops columns*, below). */
  contain: inline-size;
}

.entry.pendingup,
.entry.origin {
  color: var(--muted);
}

.entry :deep(svg) {
  width: 18px;
  height: 18px;
  flex-shrink: 0;
  color: var(--muted);
}

/* Folders in the system blue, as Finder colours them. */
.entry :deep(svg.folder-glyph) {
  color: var(--accent);
}

.entry-name {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.entry.failed .entry-name {
  color: var(--danger);
}

/* The name as a field in its row, at the row's own height so naming does not move the list:
   the field is 8px taller than the row's 20px line, and the margins give those 8px back. */
.entry .rename {
  height: calc(var(--control-height-xs) + 2px);
  max-width: 40ch;
  margin-block: -4px;
  padding: 0 var(--space-2);
}

/* The one glyph after a name that is not simply ready: smaller than the file's own, so it
   reads as a mark on the name rather than a second file. */
.entry-state {
  display: inline-flex;
  flex-shrink: 0;
}

.entry .entry-state :deep(svg) {
  width: 14px;
  height: 14px;
}

.entry .entry-state.failed :deep(svg) {
  color: var(--danger);
}

/* A counted parse's progress in place of the spinner: a short accent bar and its count, kept
   to the name cell so the narrow list's column rules still hold. */
.entry-progress {
  display: inline-flex;
  flex-shrink: 0;
  align-items: center;
  gap: var(--space-2);
  color: var(--muted);
  font-size: var(--text-xs);
  font-variant-numeric: tabular-nums;
}

.entry-progress .track {
  width: 56px;
  height: 4px;
  border-radius: var(--radius-full);
  background: var(--fill);
  overflow: hidden;
}

.entry-progress .fill {
  display: block;
  height: 100%;
  min-width: 2px;
  border-radius: inherit;
  background: var(--accent);
  transition: width var(--duration-slow) var(--ease);
}

.muted {
  color: var(--muted);
}

/* A row is held, not selected as text: a long press that starts a text selection cannot
   become a menu, and on iOS it raises the callout instead. Same reason a file manager's rows
   do not select their text either. */
.contents :deep(tbody tr) {
  user-select: none;
  -webkit-touch-callout: none;
  cursor: default;
}

/* The selected rows, as Finder draws them: the accent with white text while the list holds
   focus, where the keys go; a neutral fill once focus is elsewhere — a dialog, the toolbar —
   so the selection never vanishes (docs/web.md § Files). */
.contents :deep(tr.selected) td {
  background: var(--rail-active);
}

.contents:focus-within :deep(tr.selected) td {
  background: var(--accent);
}

.contents:focus-within :deep(tr.selected td),
.contents:focus-within :deep(tr.selected td *:not(input)) {
  color: var(--accent-fg);
}

/* The row `?document=` pointed at, or one the Agent changed: lit on arrival, then fading back
   to an ordinary row. */
.contents :deep(tr.file) td,
.contents :deep(tr.folder) td {
  transition: background var(--duration-slow) var(--ease);
}

.contents :deep(tr.revealed) td {
  background: var(--accent-tint);
}

/* A folder row lit up as a drop target. Inset, so accepting a drop does not move the row. */
.contents :deep(tr.drop-target) td {
  background: var(--accent-tint);
  box-shadow:
    inset 0 2px 0 var(--accent),
    inset 0 -2px 0 var(--accent);
}

/* --- Dropping files from the desktop -------------------------------------- */

.dropzone {
  position: absolute;
  inset: 0;
  z-index: 10;
  display: grid;
  place-items: center;
  /* Transparent to the pointer: the drop is handled by the region under it, and a solid
     overlay would swallow the `dragover` that keeps the drag alive. */
  pointer-events: none;
  border: 2px dashed var(--accent);
  border-radius: var(--radius-xl);
  background: var(--paper);
}

.dropzone-mark {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: var(--space-3);
  color: var(--ink);
  font-size: var(--display-xs);
  font-weight: var(--weight-semibold);
}

.dropzone-mark :deep(svg) {
  width: 36px;
  height: 36px;
  color: var(--accent);
}

/* The screen's own width decides, not the window's: the Agent card beside the list narrows
   the screen as much as a small window does. Too narrow, the capsule and Upload fold into one
   More button beside the tabs. */
.list-screen .toolbar-more {
  display: none;
}

@container files-screen (max-width: 470px) {
  .list-screen .toolbar-actions,
  .btn.upload {
    display: none;
  }

  .list-screen .toolbar-more {
    display: inline-flex;
  }
}

/* The list never scrolls sideways. The name takes whatever the other columns leave and is cut
   with an ellipsis (its full text is the row's tooltip); as the list narrows, the columns that
   matter least go first — Kind, then Size in Files; Size, then Original location in the Trash — and
   the date last (docs/web.md § Files, *A narrow list drops columns*). */
.contents :deep(.table) {
  --table-min: 0px;
}

@container files-list (max-width: 640px) {
  .files-table :deep(.column-kind) {
    display: none;
  }
}

@container files-list (max-width: 440px) {
  .files-table :deep(.column-size) {
    display: none;
  }
}

@container files-list (max-width: 700px) {
  .trash-table :deep(.column-size) {
    display: none;
  }
}

@container files-list (max-width: 590px) {
  .trash-table :deep(.column-origin) {
    display: none;
  }
}

/* A bar's count goes before the name gets short: the bar and its tooltip still say it. */
@container files-list (max-width: 440px) {
  .entry-progress .count {
    display: none;
  }
}

/* Narrower still, the name is all a row has room for. */
@container files-list (max-width: 340px) {
  .files-table :deep(.column-added),
  .trash-table :deep(.column-trashed) {
    display: none;
  }

  /* The hidden date is still the row's last cell, so the name takes the row's both ends. */
  .contents :deep(.table td.column-name) {
    border-radius: var(--radius-md);
  }
}

@media (max-width: 900px) {
  /* The content region scrolls as a whole below the breakpoint, so the list must not be a
     bounded grid row inside it. */
  .library,
  .contents {
    display: block;
  }
}
</style>
