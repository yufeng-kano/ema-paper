/** The raster worker's glyph outlines for one document (docs/pdf-viewer.md § Threads), and the packing that sends them. */
import { GlyphFlag, type PageScene } from '../scene/scene.ts'
import type { GlyphsRequest } from './protocol.ts'

/**
 * How many bytes of outlines the renderer posts before it may have the worker forget them all, with every scene,
 * and forget what it sent (`forgetsOutlines`; docs/pdf-viewer.md § Stage 7: the memory budget and the default).
 * pdf.js keeps every outline in commonObjs, so the readings that follow send theirs again.
 */
export const OUTLINE_BYTES = 32 * 1024 * 1024

/**
 * Whether every outline is forgotten before `request` is posted. `sent` has each posted outline's bytes, `sentBytes`
 * their sum, and `live` the ids each reading that would have to read again uses, this request's reading among them.
 * True when the bound would be passed and those readings' outlines are at most half of what would be held: so the
 * pages that read again cannot meet the bound at once, and pages too heavy for it never drop each other in turn.
 */
export function forgetsOutlines(sent: ReadonlyMap<string, number>, sentBytes: number, request: GlyphsRequest,
  live: readonly (readonly string[])[], bound = OUTLINE_BYTES): boolean {
  const held = sentBytes + request.paths.byteLength
  if (held <= bound) {
    return false
  }
  // The request's outlines are new, so no id of `live` counts them twice.
  let needed = request.paths.byteLength
  const seen = new Set<string>()
  for (const ids of live) {
    for (const id of ids) {
      if (!seen.has(id)) {
        seen.add(id)
        needed += sent.get(id) ?? 0
      }
    }
  }
  return 2 * needed <= held
}

/**
 * Every outline the worker was sent for its document, in one Float32Array, by slot. It never shrinks: at the bound
 * the worker starts a new store.
 */
export class GlyphStore {
  /** DrawOPS entries, grown by doubling from 16,384. */
  data = new Float32Array(16_384)
  /** Entries of `data` in use. */
  used = 0
  /** By slot: the outline's first entry in `data`, and its entry count (always > 0). */
  readonly starts: number[] = []
  readonly lengths: number[] = []
  readonly #slots = new Map<string, number>()

  /**
   * Appends a `glyphs` request's outlines. Throws, adding nothing, when offsets[0] is not 0, when an offset
   * does not increase, when the last is not paths.length, or when an id is already held.
   */
  add(ids: readonly string[], offsets: Uint32Array, paths: Float32Array): void {
    if (offsets[0] !== 0 || offsets[ids.length] !== paths.length) {
      throw new Error(`glyph store: offsets that do not start at 0 and end at ${paths.length}`)
    }
    const fresh = new Set<string>()
    for (let k = 0; k < ids.length; k++) {
      if (offsets[k + 1]! <= offsets[k]!) throw new Error(`glyph store: offset ${k + 1} does not increase`)
      const id = ids[k]!
      if (this.#slots.has(id) || fresh.has(id)) throw new Error('glyph store: an outline it already holds')
      fresh.add(id)
    }
    let size = this.data.length
    while (this.used + paths.length > size) size *= 2
    if (size !== this.data.length) {
      const data = new Float32Array(size)
      data.set(this.data.subarray(0, this.used))
      this.data = data
    }
    this.data.set(paths, this.used)
    for (let k = 0; k < ids.length; k++) {
      this.#slots.set(ids[k]!, this.starts.length)
      this.starts.push(this.used + offsets[k]!)
      this.lengths.push(offsets[k + 1]! - offsets[k]!)
    }
    this.used += paths.length
  }

  /** -1 when the id is not held. */
  slot(id: string): number {
    return this.#slots.get(id) ?? -1
  }
}

/**
 * Per scene glyph: its outline's slot, or -1 when it has none to draw. That is a glyph of a font that is not
 * 'outline', a NotInFont glyph, code 0 (an empty fontChar), and an id the store lacks (pdf.js has an empty
 * outline for it, or none). The id is `${font.loadedName}_path_${String.fromCodePoint(code)}`.
 */
export function glyphSlots(scene: PageScene, store: GlyphStore): Int32Array {
  const { font, code, flags } = scene.glyphs
  const slots = new Int32Array(code.length).fill(-1)
  for (let g = 0; g < code.length; g++) {
    const record = scene.fonts[font[g]!]!
    if (record.kind !== 'outline' || (flags[g]! & GlyphFlag.NotInFont) !== 0 || code[g] === 0) continue
    slots[g] = store.slot(`${record.loadedName}_path_${String.fromCodePoint(code[g]!)}`)
  }
  return slots
}

/**
 * The request carrying the outlines of `ids` that are not in `sent`, each once, in the order given, widened to
 * Float32 (exact from pdf.js's Float16). An id whose outline is null or empty is left out. Null when nothing is left.
 * `sent` is only read: the caller adds the ids once the post has returned.
 */
export function packGlyphs(ids: Iterable<string>, outline: (id: string) => ArrayLike<number> | null,
  sent: { has(id: string): boolean }): GlyphsRequest | null {
  const chosen: string[] = []
  const outlines: ArrayLike<number>[] = []
  const seen = new Set<string>()
  let total = 0
  for (const id of ids) {
    if (sent.has(id) || seen.has(id)) continue
    seen.add(id)
    const path = outline(id)
    // pdf.js sends an empty glyph a zero-length outline (W 20835-20840): it draws nothing, and the store's offsets must increase.
    if (path === null || path.length === 0) continue
    chosen.push(id)
    outlines.push(path)
    total += path.length
  }
  if (chosen.length === 0) {
    return null
  }
  const offsets = new Uint32Array(chosen.length + 1)
  const paths = new Float32Array(total)
  for (let k = 0; k < outlines.length; k++) {
    paths.set(outlines[k]!, offsets[k])
    offsets[k + 1] = offsets[k]! + outlines[k]!.length
  }
  return { type: 'glyphs', ids: chosen, offsets, paths }
}
