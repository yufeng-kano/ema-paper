import { describe, expect, it } from 'vitest'
import { GlyphFlag, SceneBuilder, type FontRecord } from '../scene/scene.ts'
import { forgetsOutlines, GlyphStore, glyphSlots, packGlyphs } from './glyphs.ts'

function font(loadedName: string, kind: FontRecord['kind']): FontRecord {
  return { loadedName, kind, css: null, vertical: false, remeasure: false, fontMatrix: [0.001, 0, 0, 0.001, 0, 0], bbox: null, procs: {} }
}

/** `count` outlines of `size` entries each, outline k holding k·1000 + its entry index. */
function outlines(count: number, size: number, first = 0) {
  const ids = Array.from({ length: count }, (_, k) => `f_path_${first + k}`)
  const offsets = Uint32Array.from({ length: count + 1 }, (_, k) => k * size)
  const paths = Float32Array.from({ length: count * size }, (_, i) => (first + Math.floor(i / size)) * 1000 + (i % size))
  return { ids, offsets, paths }
}

describe('the glyph store', () => {
  it('gives back each outline it was given, by slot', () => {
    const store = new GlyphStore()
    store.add(['a', 'b'], Uint32Array.of(0, 3, 8), Float32Array.of(1, 2, 3, 4, 5, 6, 7, 8))
    expect([store.slot('a'), store.slot('b'), store.slot('c')]).toEqual([0, 1, -1])
    expect(store.starts).toEqual([0, 3])
    expect(store.lengths).toEqual([3, 5])
    expect(store.used).toBe(8)
    const b = store.slot('b')
    expect(Array.from(store.data.subarray(store.starts[b], store.starts[b]! + store.lengths[b]!))).toEqual([4, 5, 6, 7, 8])
  })

  it('keeps the earlier outlines while it grows past its first size, and past each doubling after', () => {
    const store = new GlyphStore()
    const first = outlines(10, 1000)
    store.add(first.ids, first.offsets, first.paths)
    const second = outlines(10, 1000, 10)
    store.add(second.ids, second.offsets, second.paths)
    expect(store.used).toBe(20_000)
    expect(store.data.length).toBeGreaterThanOrEqual(20_000)
    // Three more past 65,536 entries: each copy that grows the store must carry everything held, not its first size.
    for (const start of [20, 40, 60]) {
      const more = outlines(20, 1000, start)
      store.add(more.ids, more.offsets, more.paths)
    }
    expect(store.used).toBe(80_000)
    expect(store.data.length).toBeGreaterThan(65_536)
    for (let k = 0; k < 80; k++) {
      const slot = store.slot(`f_path_${k}`)
      expect(slot).toBe(k)
      expect(store.lengths[slot]).toBe(1000)
      expect(store.data[store.starts[slot]!]).toBe(k * 1000)
      expect(store.data[store.starts[slot]! + 999]).toBe(k * 1000 + 999)
    }
  })

  it('refuses, adding nothing, a repeated id or offsets that do not frame the paths in order', () => {
    const store = new GlyphStore()
    store.add(['a'], Uint32Array.of(0, 2), Float32Array.of(1, 2))
    const bad: [string[], Uint32Array, Float32Array][] = [
      [['b', 'a'], Uint32Array.of(0, 1, 2), Float32Array.of(9, 9)],
      [['b', 'b'], Uint32Array.of(0, 1, 2), Float32Array.of(9, 9)],
      [['b', 'c'], Uint32Array.of(0, 1, 1), Float32Array.of(9)],
      [['b', 'c'], Uint32Array.of(0, 2, 1), Float32Array.of(9, 9)],
      [['b'], Uint32Array.of(1, 2), Float32Array.of(9, 9)],
      [['b'], Uint32Array.of(0, 1), Float32Array.of(9, 9)],
      [['b'], Uint32Array.of(0, 3), Float32Array.of(9, 9)],
    ]
    for (const [i, [ids, offsets, paths]] of bad.entries()) {
      expect(() => store.add(ids, offsets, paths), `case ${i}`).toThrow()
      expect([store.used, store.starts.length, store.slot('b'), store.slot('c')], `case ${i}`).toEqual([2, 1, -1, -1])
      expect(Array.from(store.data.subarray(0, 2)), `case ${i}`).toEqual([1, 2])
    }
  })
})

describe('a scene’s glyph slots', () => {
  it('name an outline by its font and its character, above U+FFFF too, and nothing for a glyph with none to draw', () => {
    const b = new SceneBuilder(0, 'stamp', { width: 100, height: 100, transform: [1, 0, 0, -1, 0, 100] })
    const outline = b.font(font('g_d0_f1', 'outline'))
    const missing = b.font(font('g_d0_f2', 'missing'))
    const type3 = b.font(font('g_d0_f3', 'type3'))
    const invalid = b.font(font('g_d0_f4', 'invalid'))
    const at = { x: 0, y: 0, width: 500, unicode: -1 }
    const glyph = (f: number, code: number, flags = 0) => b.glyph({ font: f, code, flags, ...at })
    const astral = 0x1d400
    const ids = [
      glyph(outline, 65),
      glyph(outline, astral),
      glyph(missing, 65),
      glyph(type3, 65),
      glyph(invalid, 65),
      glyph(outline, 65, GlyphFlag.NotInFont),
      glyph(outline, 0),
      glyph(outline, 66),
      glyph(outline, 65, GlyphFlag.Accent),
    ]
    const scene = b.finish()
    const store = new GlyphStore()
    // Every id the scene could name is held, so a -1 comes from the glyph and not from the store.
    store.add(['g_d0_f1_path_A', `g_d0_f1_path_${String.fromCodePoint(astral)}`, 'g_d0_f2_path_A', 'g_d0_f3_path_A',
      'g_d0_f4_path_A', 'g_d0_f1_path_\u0000'], Uint32Array.of(0, 1, 2, 3, 4, 5, 6), new Float32Array(6))
    const slots = glyphSlots(scene, store)
    expect(slots).toHaveLength(ids.length)
    expect(Array.from(slots)).toEqual([0, 1, -1, -1, -1, -1, -1, -1, 0])
  })
})

describe('the packing of new outlines', () => {
  it('sends each new, non-empty outline once, in order, and leaves the sent set alone', () => {
    const source = new Map<string, ArrayLike<number> | null>([
      ['a', [1, 2, 3]], ['b', [4]], ['c', [5, 6]], ['empty', []], ['none', null],
    ])
    const sent = new Set(['b'])
    const request = packGlyphs(['c', 'b', 'empty', 'a', 'none', 'c', 'never'], (id) => source.get(id) ?? null, sent)
    expect(request).not.toBeNull()
    expect(request!.type).toBe('glyphs')
    expect(request!.ids).toEqual(['c', 'a'])
    expect(Array.from(request!.offsets)).toEqual([0, 2, 5])
    expect(Array.from(request!.paths)).toEqual([5, 6, 1, 2, 3])
    expect([...sent]).toEqual(['b'])
  })

  it('widens half floats exactly', () => {
    // Values a Float16Array holds exactly: the step at 1 is 2^-10, a subnormal, the largest finite and a negative.
    const half = [1 + 2 ** -10, 0.0009765625, 2 ** -24, 65504, -3.5]
    // Node 22 has Float16Array only behind a flag; without it the values still have to come through exactly.
    const Half = (globalThis as { Float16Array?: { from(values: number[]): ArrayLike<number> } }).Float16Array
    const source = Half?.from(half) ?? half
    const request = packGlyphs(['h'], () => source, new Set())
    expect(request!.paths).toBeInstanceOf(Float32Array)
    expect(Array.from(request!.paths)).toEqual(half)
  })

  it('is null when nothing is new', () => {
    expect(packGlyphs(['a', 'b'], () => [1], new Set(['a', 'b']))).toBeNull()
    expect(packGlyphs(['a'], () => [], new Set())).toBeNull()
    expect(packGlyphs([], () => [1], new Set())).toBeNull()
  })

  it('makes a request the store takes whole', () => {
    const store = new GlyphStore()
    const request = packGlyphs(['x', 'y'], (id) => (id === 'x' ? [1, 2] : [3]), new Set())!
    store.add(request.ids, request.offsets, request.paths)
    expect(Array.from(store.data.subarray(store.starts[store.slot('y')], store.used))).toEqual([3])
  })
})

describe('forgetting every outline', () => {
  const sent = new Map([['a', 40], ['b', 30], ['c', 20]])
  const request = (bytes: number) => ({ type: 'glyphs' as const, ids: ['n'], offsets: Uint32Array.of(0, bytes / 4), paths: new Float32Array(bytes / 4) })

  it('does not happen while what is held stays within the bound', () => {
    expect(forgetsOutlines(sent, 90, request(8), [['n']], 100)).toBe(false)
    expect(forgetsOutlines(sent, 90, request(12), [['n']], 100)).toBe(true)
  })

  it('counts what the readings that would read again use, each outline once', () => {
    // 90 + 12 held; the live readings use a (40) twice and the new 12: 52 is over half of 102.
    expect(forgetsOutlines(sent, 90, request(12), [['n', 'a'], ['a']], 100)).toBe(false)
    // b and c (50) with the new 12 are 62, over half too; c alone with it is 32, under.
    expect(forgetsOutlines(sent, 90, request(12), [['n', 'c'], ['b', 'unsent']], 100)).toBe(false)
    expect(forgetsOutlines(sent, 90, request(12), [['n', 'c'], ['c', 'unsent']], 100)).toBe(true)
  })

  it('never happens twice in a row for pages too heavy for the bound', () => {
    // Two pages of 60 and 70 under a bound of 100: the second is posted without a forget, and so is each again.
    const first = new Map([['p', 60]])
    expect(forgetsOutlines(first, 60, request(72), [['n'], ['p']], 100)).toBe(false)
  })
})
