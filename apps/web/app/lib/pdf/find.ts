/**
 * Find in the original (docs/pdf-viewer.md § Stage 2: find and the jump to the original, *Find*):
 * a page's text as one folded string with the way back to its text items, a query's hits in it,
 * and the steps from hit to hit across pages. Pure: the viewer reads the text from pdf.js and
 * makes the ranges over the text layers.
 */

/** The members of a pdf.js text item this reads. */
export interface FindTextItem {
  str: string
  hasEOL: boolean
}

/** Where the folded characters of one item came from in its own text: the cluster each was
 *  folded from, as its start and its end. */
interface FoldMap {
  from: number[]
  to: number[]
}

export interface PageText {
  /** The page's folded text: what a folded query is searched in. */
  text: string
  /** Where each item's folded text starts in `text`. */
  starts: Uint32Array
  /** Each item's own length, which a place in it never passes. */
  lengths: Uint32Array
  /** The items whose folded text is not their own text character for character. */
  maps: Map<number, FoldMap>
}

/** A place in a text item: the item's index among the page's items, and an offset into its text. */
export interface ItemPoint {
  item: number
  offset: number
}

/** A hit by its page (from 0) and its index among that page's hits. */
export interface HitRef {
  page: number
  hit: number
}

/** A page's hits as their starts in its folded text; a page not read yet has none. */
export type PageHits = readonly (readonly number[] | undefined)[]

/** Words of printable ASCII one space apart: folding only lowers them, so they need no map. */
const PLAIN = /^[\x21-\x7e]+(?: [\x21-\x7e]+)*$/

/** A run of whitespace, or a character with the combining marks on it, which fold together. */
const CLUSTERS = /\s+|[^\s\p{M}]\p{M}*|\p{M}+/gu

function isSpace(cluster: string): boolean {
  return /^\s/.test(cluster)
}

/** NFKC, then lower case: `ﬁ` is `fi`, a full-width letter its half-width one, `e` with a
 *  combining accent the one character `é`. */
function foldCluster(cluster: string): string {
  return cluster.normalize('NFKC').toLowerCase()
}

/** A query as it is searched: folded as the text is, a run of whitespace one space. Empty when
 *  it holds nothing but whitespace. */
export function foldQuery(query: string): string {
  let folded = ''
  for (const [cluster] of query.matchAll(CLUSTERS)) {
    folded += isSpace(cluster) ? ' ' : foldCluster(cluster)
  }
  return folded.trim() ? folded : ''
}

/**
 * A page's items as one folded text. A line end is one space, and a run of whitespace is one
 * space wherever it lies, across items too, so a phrase is found whether its words share a line
 * or not. The text never starts with a space.
 */
export function pageText(items: readonly FindTextItem[]): PageText {
  const starts = new Uint32Array(items.length)
  const lengths = new Uint32Array(items.length)
  const maps = new Map<number, FoldMap>()
  let text = ''
  /** The text so far ends in a space, or is empty: a space here would be a second one. */
  let spaced = true
  items.forEach((item, index) => {
    starts[index] = text.length
    lengths[index] = item.str.length
    if (PLAIN.test(item.str)) {
      text += item.str.toLowerCase()
      spaced = false
    } else {
      const map: FoldMap = { from: [], to: [] }
      let folded = ''
      for (const match of item.str.matchAll(CLUSTERS)) {
        const cluster = match[0]
        const out = isSpace(cluster) ? (spaced ? '' : ' ') : foldCluster(cluster)
        if (out === '') {
          continue
        }
        for (let unit = 0; unit < out.length; unit++) {
          map.from.push(match.index)
          map.to.push(match.index + cluster.length)
        }
        folded += out
        spaced = out.endsWith(' ')
      }
      text += folded
      if (folded !== item.str) {
        maps.set(index, map)
      }
    }
    if (item.hasEOL && !spaced) {
      text += ' '
      spaced = true
    }
  })
  return { text, starts, lengths, maps }
}

/** Where a folded query is found in a page, first to last, no hit overlapping another. */
export function findInPage(page: PageText, needle: string): number[] {
  const found: number[] = []
  if (!needle) {
    return found
  }
  for (let at = page.text.indexOf(needle); at !== -1; at = page.text.indexOf(needle, at + needle.length)) {
    found.push(at)
  }
  return found
}

/** The item holding the folded character at `at`: the last one that starts at or before it. */
function itemAt(page: PageText, at: number): number {
  let low = 0
  let high = page.starts.length - 1
  while (low < high) {
    const middle = (low + high + 1) >> 1
    if (page.starts[middle]! <= at) {
      low = middle
    } else {
      high = middle - 1
    }
  }
  return low
}

/**
 * The place in the page's items of the folded character at `at`: where it starts, or with
 * `edge: 'end'` where it ends. A character folded from a cluster takes the whole cluster, so a
 * hit on the `i` of `ﬁ` covers the ligature. The space a line end stands for is the end of its
 * item; where that item has no text, and so no place in the text layer (pdf.js ends a line with
 * one), the space starts at the next item with text and ends at the last one before it.
 */
export function itemPoint(page: PageText, at: number, edge: 'start' | 'end'): ItemPoint {
  const item = itemAt(page, at)
  const length = page.lengths[item]!
  if (length === 0) {
    if (edge === 'start') {
      for (let next = item + 1; next < page.lengths.length; next++) {
        if (page.lengths[next]! > 0) {
          return { item: next, offset: 0 }
        }
      }
    }
    for (let previous = item - 1; previous >= 0; previous--) {
      if (page.lengths[previous]! > 0) {
        return { item: previous, offset: page.lengths[previous]! }
      }
    }
    return { item, offset: 0 }
  }
  const local = at - page.starts[item]!
  const map = page.maps.get(item)
  const offset = map ? (map[edge === 'start' ? 'from' : 'to'][local] ?? length) : local + (edge === 'start' ? 0 : 1)
  return { item, offset: Math.min(offset, length) }
}

export function countHits(hits: PageHits): number {
  let total = 0
  for (const page of hits) {
    total += page?.length ?? 0
  }
  return total
}

/** A hit's number among the document's hits, from 1, in page order. */
export function hitNumber(hits: PageHits, ref: HitRef): number {
  let before = 0
  for (let page = 0; page < ref.page; page++) {
    before += hits[page]?.length ?? 0
  }
  return before + ref.hit + 1
}

/**
 * The first hit at or after a place, which a new query starts on, or null: on `page` from the
 * folded offset `at`, else on a later page. A query typed further keeps the hit it was on while
 * that still matches, since it starts where it did.
 */
export function firstHitFrom(hits: PageHits, page: number, at = 0): HitRef | null {
  const first = Math.max(0, page)
  const own = hits[first]?.findIndex((start) => start >= at) ?? -1
  if (own !== -1) {
    return { page: first, hit: own }
  }
  for (let index = first + 1; index < hits.length; index++) {
    if (hits[index]?.length) {
      return { page: index, hit: 0 }
    }
  }
  return null
}

/** The hit after `from` (or before it, with -1), going round from the last to the first. */
export function stepHit(hits: PageHits, from: HitRef, delta: 1 | -1): HitRef {
  const own = hits[from.page]?.length ?? 0
  const next = from.hit + delta
  if (next >= 0 && next < own) {
    return { page: from.page, hit: next }
  }
  for (let step = 1; step <= hits.length; step++) {
    const page = (((from.page + delta * step) % hits.length) + hits.length) % hits.length
    const count = hits[page]?.length ?? 0
    if (count > 0) {
      return { page, hit: delta === 1 ? 0 : count - 1 }
    }
  }
  return from
}
