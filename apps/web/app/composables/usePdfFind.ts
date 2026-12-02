import type { Ref, ShallowRef } from 'vue'
import { clearFind, paintFind } from '~/lib/find-highlight'
import {
  countHits,
  findInPage,
  firstHitFrom,
  foldQuery,
  hitNumber,
  itemPoint,
  pageText,
  stepHit,
  type HitRef,
  type PageText,
} from '~/lib/pdf/find'
import type { PdfDocumentHandle } from '~/lib/pdf/pdfjs'

/** How near the pane's edge a hit may be and still count as in view: one against the very edge
 *  is technically visible and practically missed. The Markdown view's find uses the same. */
const MARGIN = 48

export interface PdfFindOptions {
  handle: ShallowRef<PdfDocumentHandle | null>
  pane: Ref<HTMLElement | null>
  /** The current page, from 0: where a new query starts. */
  currentPage(): number
  /** The built text layers by page index (`usePdfPages.textLayers`). */
  textLayers(): Map<number, readonly HTMLElement[]>
  /** Scrolls a point of a page, in fractions from its top left, to a third down the pane. */
  scrollToPoint(page: number, x: number, y: number): void
  /** Find is about to scroll the pane itself: a scroll the viewer still owes no longer applies. */
  claimScroll(): void
}

/**
 * Find in the Original view of a PDF (docs/pdf-viewer.md § Stage 2: find and the jump to the
 * original, *Find*): the reading of every page's text the first time the bar opens, the hits of
 * the query in it, the ranges over the text layers the pages hold now, and the scroll to the
 * current hit. The bar is the viewer's to draw.
 */
export function usePdfFind(options: PdfFindOptions) {
  const { t } = useI18n()

  const open = ref(false)
  const query = ref('')
  const needle = computed(() => foldQuery(query.value))
  /** Each page's hits, by page index; a page not read yet has none. */
  const hits = shallowRef<(number[] | undefined)[]>([])
  const current = shallowRef<HitRef | null>(null)
  /** Every page's text has been read. */
  const done = ref(false)
  /** Some page read so far has text. */
  const hasText = ref(false)

  /** The document whose text is read or being read. */
  let reading: PdfDocumentHandle | null = null
  let texts: (PageText | undefined)[] = []
  /** Each page's text items as where they start on the page: x and y in turn, fractions of the
   *  page from its top left. */
  let points: (Float32Array | undefined)[] = []
  /** The page a query started from, for a first hit that is not read yet. */
  let anchor = 0
  /** The current hit's range, while its page holds a text layer. */
  let currentRange: Range | null = null
  /** The current hit was scrolled to by its item's place: it is placed exactly once its page's
   *  text layer is built. */
  let approximate = false

  /** Reads every page's text in page order, with the options the text layer's own stream is
   *  read with, so the items are the layer's. */
  async function read(file: PdfDocumentHandle) {
    for (let index = 0; index < file.numPages; index++) {
      const strs: { str: string; hasEOL: boolean }[] = []
      const place: number[] = []
      try {
        const { page } = await file.getPageInfo(index + 1)
        const content = await page.getTextContent({ includeMarkedContent: true, disableNormalization: true })
        const viewport = page.getViewport({ scale: 1 })
        for (const item of content.items) {
          if ('str' in item) {
            strs.push(item)
            const [x, y] = viewport.convertToViewportPoint(item.transform[4], item.transform[5]) as [number, number]
            place.push(x / viewport.width, y / viewport.height)
          }
        }
      } catch {
        // A page whose text cannot be read has none to find. The others still do.
      }
      if (reading !== file) {
        return
      }
      const text = pageText(strs)
      texts[index] = text
      points[index] = Float32Array.from(place)
      hasText.value ||= text.text !== ''
      if (needle.value) {
        hits.value[index] = findInPage(text, needle.value)
        triggerRef(hits)
        if (!current.value && index >= anchor && hits.value[index]!.length > 0) {
          current.value = { page: index, hit: 0 }
          paint()
          reveal()
        } else if (hits.value[index]!.length > 0) {
          paint()
        }
      }
    }
    done.value = true
    if (needle.value && !current.value) {
      // Nothing from the page the query started on: round to the document's first hit.
      current.value = firstHitFrom(hits.value, 0)
      paint()
      reveal()
    }
  }

  /**
   * A new query: its hits in the pages read so far, and the first at or after where the reader
   * is. That is the hit they are on, while there is one, so a query typed further stays on its
   * hit for as long as it matches; otherwise the current page.
   */
  function search() {
    const on = current.value
    const at = on ? (hits.value[on.page]?.[on.hit] ?? 0) : 0
    anchor = on ? on.page : options.currentPage()
    hits.value = texts.map((page) => (page && needle.value ? findInPage(page, needle.value) : undefined))
    current.value = needle.value
      ? (firstHitFrom(hits.value, anchor, at) ?? (done.value ? firstHitFrom(hits.value, 0) : null))
      : null
    paint()
    reveal()
  }

  /** A hit's range over its page's text layer, or null when the layer has no element for it. */
  function hitRange(page: PageText, divs: readonly HTMLElement[], at: number): Range | null {
    const start = itemPoint(page, at, 'start')
    const end = itemPoint(page, at + needle.value.length - 1, 'end')
    const first = divs[start.item]?.firstChild
    const last = divs[end.item]?.firstChild
    if (!(first instanceof Text) || !(last instanceof Text)) {
      return null
    }
    const range = document.createRange()
    range.setStart(first, Math.min(start.offset, first.length))
    range.setEnd(last, Math.min(end.offset, last.length))
    return range
  }

  /** Makes the ranges again over the text layers the pages hold now, and hands them to the
   *  browser to colour. */
  function paint() {
    const ranges: Range[] = []
    currentRange = null
    if (open.value && needle.value) {
      for (const [index, divs] of options.textLayers()) {
        const page = texts[index]
        if (!page) {
          continue
        }
        hits.value[index]?.forEach((at, hit) => {
          const range = hitRange(page, divs, at)
          if (!range) {
            return
          }
          ranges.push(range)
          if (current.value?.page === index && current.value.hit === hit) {
            currentRange = range
          }
        })
      }
    }
    paintFind(ranges, currentRange)
  }

  /** Brings the current hit into the pane, the zoom as it is. */
  function reveal() {
    const hit = current.value
    const el = options.pane.value
    if (!hit || !el) {
      return
    }
    const rect = currentRange?.getBoundingClientRect()
    if (rect && (rect.width || rect.height)) {
      approximate = false
      const view = el.getBoundingClientRect()
      const down = rect.top < view.top + MARGIN || rect.bottom > view.bottom - MARGIN
      const across = rect.left < view.left + MARGIN || rect.right > view.right - MARGIN
      // Already comfortably in view: typing the next letter of a query must not move the page.
      if (down || across) {
        options.claimScroll()
      }
      if (down) {
        // A third down the pane, not at its top: a hit needs the lines above it to be read.
        el.scrollTop += rect.top - view.top - el.clientHeight / 3
      }
      if (across) {
        el.scrollLeft += rect.left - view.left - (el.clientWidth - rect.width) / 2
      }
      return
    }
    // Its page holds no text layer yet: the hit's text item says where on the page it is.
    const at = hits.value[hit.page]?.[hit.hit]
    const page = texts[hit.page]
    const place = points[hit.page]
    if (at === undefined || !page || !place) {
      return
    }
    const { item } = itemPoint(page, at, 'start')
    approximate = true
    options.scrollToPoint(hit.page, place[item * 2]!, place[item * 2 + 1]!)
  }

  function step(delta: 1 | -1) {
    if (!current.value) {
      return
    }
    current.value = stepHit(hits.value, current.value, delta)
    paint()
    reveal()
  }

  /** A page's text layer was built, or a page's layers were dropped. */
  function layersChanged() {
    if (!open.value) {
      return
    }
    paint()
    if (approximate && currentRange) {
      reveal()
    }
  }

  function show() {
    open.value = true
    const file = options.handle.value
    if (file && reading !== file) {
      reading = file
      void read(file)
    }
  }

  function close() {
    open.value = false
    query.value = ''
    approximate = false
  }

  /** Another document, or none: what was read of the last one goes. */
  function reset() {
    close()
    reading = null
    texts = []
    points = []
    hits.value = []
    current.value = null
    done.value = false
    hasText.value = false
    clearFind()
  }

  watch(needle, search)
  watch(open, paint)

  const count = computed(() => {
    if (done.value && !hasText.value) {
      return t('viewer.pdf.find.noText')
    }
    if (!needle.value) {
      return ''
    }
    if (current.value) {
      return t('viewer.findCount', { index: hitNumber(hits.value, current.value), total: countHits(hits.value) })
    }
    return done.value ? t('viewer.findNone') : t('viewer.pdf.find.reading')
  })

  const canStep = computed(() => current.value !== null)

  onBeforeUnmount(reset)

  return { open, query, count, canStep, show, close, step, layersChanged, reset }
}
