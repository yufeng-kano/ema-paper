<script setup lang="ts">
/**
 * Find in the rendered document (docs/web.md § Result viewer).
 *
 * The bar itself is `ViewerFindBar`, which the original's find draws too; this is the search
 * over the rendered document.
 *
 * Hits are painted with the **CSS Custom Highlight API**: ranges handed to the browser to
 * colour, with the DOM left exactly as it was. Wrapping hits in `<mark>` would cut the
 * `data-src` / `data-tex` sources that copy-as-markdown reads back out of the elements that
 * carry them, so a search would quietly change what Ctrl+C returns. A browser without the
 * API still steps and scrolls through the hits — it just does not colour them.
 *
 * The search runs over the document's text as one string with an offset map back into its
 * text nodes, not node by node, so a phrase that runs through a bold word is one hit rather
 * than none. KaTeX subtrees are skipped: a typeset formula is a tree of per-glyph spans plus
 * a hidden MathML twin, which yields fragments and doubles every hit. So are the viewer's own
 * controls drawn among the blocks (`data-chrome`: handles, chevrons, fold notes, markers) and
 * the blocks an open editor holds, whose text the editor shows — but not the blocks a
 * collapsed section hides (`.folded`): a hit there counts like any other, and becoming the
 * current one asks the viewer to open its section (docs/web.md § Result viewer).
 */
import { clearFind, paintFind } from '~/lib/find-highlight'

const props = defineProps<{
  /** The scrolling document pane — what is searched, and what is scrolled to a hit. */
  scroller: HTMLElement | null
}>()

const emit = defineEmits<{
  close: []
  /** The current hit is in a block a collapsed section hides, by its `data-block`. */
  expand: [block: string]
}>()

const { t } = useI18n()

const query = ref('')
const bar = ref<{ focus(): void } | null>(null)
/** Ranges into the live document. `shallowRef` because a Range is a DOM object: making its
 *  internals reactive would be work on every keystroke that buys nothing. */
const hits = shallowRef<Range[]>([])
const current = ref(0)

/**
 * Re-runs the search. `reset` sends the cursor back to the first hit — what a new query
 * wants; a re-scan under a still-growing partial result keeps the reader where they were.
 */
function scan(reset: boolean): void {
  const root = props.scroller
  const needle = query.value
  if (!root || !needle) {
    hits.value = []
    current.value = 0
    paint()
    return
  }

  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode: (node) =>
      node.parentElement?.closest('.katex, [data-chrome], [hidden]:not(.folded)')
        ? NodeFilter.FILTER_REJECT
        : NodeFilter.FILTER_ACCEPT,
  })

  // Empty text nodes are dropped rather than recorded: they would give two parts the same
  // start offset, and the cursor below would then map a hit into a node with no room for it.
  const parts: { node: Text; start: number }[] = []
  let text = ''
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const value = node.nodeValue ?? ''
    if (!value) {
      continue
    }
    parts.push({ node: node as Text, start: text.length })
    text += value
  }

  // Case-insensitive, but only when lowercasing preserves length: in a few scripts it does
  // not (`İ` becomes two characters), and one shifted offset would highlight the wrong words
  // for the rest of the document. Where it would shift, the search stays case-sensitive.
  const lowered = text.toLowerCase()
  const loweredNeedle = needle.toLowerCase()
  const insensitive = lowered.length === text.length && loweredNeedle.length === needle.length
  const haystack = insensitive ? lowered : text
  const target = insensitive ? loweredNeedle : needle

  const found: Range[] = []
  // Parts and matches are both in document order, so this cursor only moves forward and the
  // whole scan stays linear in the length of the document.
  let part = 0
  let at = haystack.indexOf(target)
  while (at !== -1 && parts.length) {
    const end = at + target.length
    while (part + 1 < parts.length && parts[part + 1]!.start <= at) {
      part += 1
    }
    let last = part
    while (last + 1 < parts.length && parts[last + 1]!.start < end) {
      last += 1
    }
    const range = document.createRange()
    range.setStart(parts[part]!.node, at - parts[part]!.start)
    range.setEnd(parts[last]!.node, end - parts[last]!.start)
    found.push(range)
    at = haystack.indexOf(target, end)
  }

  hits.value = found
  current.value = reset || !found.length ? 0 : Math.min(current.value, found.length - 1)
  paint()
  void reveal()
}

function paint(): void {
  paintFind(hits.value, hits.value[current.value] ?? null)
}

/** How much of the pane counts as "already on screen" — a hit against the very top edge is
 *  technically visible and practically missed. */
const MARGIN = 48

async function reveal(): Promise<void> {
  const box = props.scroller
  const range = hits.value[current.value]
  if (!box || !range) {
    return
  }
  // A hit a fold hides is opened first, so stepping never lands on text the reader cannot see.
  const folded = range.startContainer.parentElement?.closest<HTMLElement>('.block.folded')
  if (folded?.dataset.block) {
    emit('expand', folded.dataset.block)
    await nextTick()
  }
  const rect = range.getBoundingClientRect()
  const view = box.getBoundingClientRect()
  if (!rect.height && !rect.width) {
    return
  }
  // Already comfortably in view: typing the next letter of a query must not yank the page
  // around under the reader.
  if (rect.top >= view.top + MARGIN && rect.bottom <= view.bottom - MARGIN) {
    return
  }
  // A third down the pane, not at its top: a hit needs the lines above it to be read.
  box.scrollTop += rect.top - view.top - box.clientHeight / 3
}

function step(delta: number): void {
  if (!hits.value.length) {
    return
  }
  current.value = (current.value + delta + hits.value.length) % hits.value.length
  paint()
  void reveal()
}

const count = computed(() => {
  if (!query.value) {
    return ''
  }
  if (!hits.value.length) {
    return t('viewer.findNone')
  }
  return t('viewer.findCount', { index: current.value + 1, total: hits.value.length })
})

/**
 * A partial result re-renders the document under this bar every poll (docs/api.md § Partial
 * results), and a range into a replaced node is dead — it stops painting and stops scrolling
 * anywhere. Re-scanning on mutation is what keeps the count honest while a parse is running.
 * Painting cannot re-trigger this: the highlight API colours ranges without touching the DOM.
 * A mutation that only draws or takes away the viewer's controls — a handle under a moving
 * pointer, and the placeholder comment Vue leaves where it was — changes no text and rescans
 * nothing.
 */
let observer: MutationObserver | null = null
let pending: ReturnType<typeof setTimeout> | null = null

function inChrome(node: Node): boolean {
  return Boolean((node instanceof Element ? node : node.parentElement)?.closest('[data-chrome]'))
}

function changesText(record: MutationRecord): boolean {
  if (inChrome(record.target)) {
    return false
  }
  if (record.type !== 'childList') {
    return true
  }
  return [...record.addedNodes, ...record.removedNodes].some(
    (node) => node.nodeType !== Node.COMMENT_NODE && !(node instanceof Element && node.hasAttribute('data-chrome')),
  )
}

function observe(root: HTMLElement | null): void {
  observer?.disconnect()
  observer = null
  if (!root) {
    return
  }
  observer = new MutationObserver((records) => {
    if (!records.some(changesText)) {
      return
    }
    if (pending) {
      clearTimeout(pending)
    }
    pending = setTimeout(() => scan(false), 150)
  })
  observer.observe(root, { childList: true, subtree: true, characterData: true })
}

watch(query, () => scan(true))
watch(
  () => props.scroller,
  (root) => {
    observe(root)
    scan(true)
  },
)

onMounted(() => observe(props.scroller))

onBeforeUnmount(() => {
  observer?.disconnect()
  if (pending) {
    clearTimeout(pending)
  }
  clearFind()
})

defineExpose({ focus: () => bar.value?.focus() })
</script>

<template>
  <ViewerFindBar
    ref="bar"
    v-model="query"
    :placeholder="t('viewer.findPlaceholder')"
    :label="t('viewer.find')"
    :count="count"
    :can-step="hits.length > 0"
    @step="step"
    @close="emit('close')"
  />
</template>
