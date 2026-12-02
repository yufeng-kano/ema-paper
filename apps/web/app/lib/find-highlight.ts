/**
 * The two highlights find paints its hits with (docs/web.md § Result viewer, *Find and copy*;
 * docs/pdf-viewer.md § Stage 2: find and the jump to the original, *Find*): ranges handed to the
 * browser to colour through the CSS Custom Highlight API, the DOM left exactly as it was. One
 * wash for every hit and one solid for the hit the reader is on. The Markdown view's find and
 * the original's share them, and only one of the two is ever open.
 */

const ALL = 'sightread-find'
const ONE = 'sightread-find-current'

/** A `Highlight` is a set of ranges, and `CSS.highlights` the registry they are named in.
 *  Typed here rather than relied on from `lib.dom`, which is also the capability check: a
 *  browser without the API paints nothing, and find still steps and scrolls. */
type Registry = { set: (name: string, ranges: Set<Range>) => void; delete: (name: string) => void }
type HighlightCtor = new () => Set<Range>

function registry(): Registry | null {
  return (globalThis.CSS as unknown as { highlights?: Registry } | undefined)?.highlights ?? null
}

/** Paints `hits`, and `current` (one of them, or null) as the one the reader is on. */
export function paintFind(hits: readonly Range[], current: Range | null): void {
  const highlights = registry()
  const Highlight = (globalThis as unknown as { Highlight?: HighlightCtor }).Highlight
  if (!highlights || !Highlight) {
    return
  }
  highlights.delete(ALL)
  highlights.delete(ONE)
  if (!hits.length) {
    return
  }
  const rest = new Highlight()
  const one = new Highlight()
  for (const range of hits) {
    ;(range === current ? one : rest).add(range)
  }
  highlights.set(ALL, rest)
  highlights.set(ONE, one)
}

export function clearFind(): void {
  const highlights = registry()
  highlights?.delete(ALL)
  highlights?.delete(ONE)
}
