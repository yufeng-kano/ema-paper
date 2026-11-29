import { describe, expect, it } from 'vitest'
import type { PageScene } from '../scene/scene.ts'
import { Lines } from './buffers.ts'
import { ClipCache, intersectStrips, PASS, type StripRun } from './clip.ts'
import { composeList } from './compose.ts'
import { ListBuilder } from './encode.ts'
import { NO_SLOT } from './protocol.ts'
import { Stream } from './stream.ts'
import { renderStrips, SENTINEL_X, Strips } from './strips.ts'
import { makeTiles, sortTiles, Tiles } from './tiles.ts'

const WIDTH = 64
const HEIGHT = 48

function random(seed: number): () => number {
  let state = seed >>> 0
  return () => {
    state = (state + 0x6d2b_79f5) >>> 0
    let t = state
    t = Math.imul(t ^ (t >>> 15), t | 1)
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
    return ((t ^ (t >>> 14)) >>> 0) / 4_294_967_296
  }
}

const tiles = new Tiles()

/** The strips of closed polygons, appended to `store`. */
function rasterise(polygons: readonly (readonly number[])[], evenOdd: boolean, store: Strips): StripRun {
  const lines = new Lines()
  for (const points of polygons) {
    for (let i = 0; i < points.length; i += 2) {
      const j = (i + 2) % points.length
      lines.push(points[i]!, points[i + 1]!, points[j]!, points[j + 1]!)
    }
  }
  makeTiles(lines, WIDTH, HEIGHT, tiles)
  sortTiles(tiles)
  const start = store.count
  renderStrips(tiles, lines, evenOdd, store)
  return { store, start, end: store.count }
}

/** A run's coverage per pixel, drawn in opaque black over white. */
function coverage(run: StripRun): Uint8Array {
  const builder = new ListBuilder()
  const stream = new Stream(WIDTH, HEIGHT)
  const added = builder.strips(run.store, run.start, run.end, 0xff00_0000, 0, 0, WIDTH, HEIGHT)
  if (added !== null) {
    stream.draw(added.first, added.count, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, added.box, false)
  }
  const { commands, layers } = stream.finish()
  const rgba = composeList(builder.finish(commands, layers, WIDTH, HEIGHT), [])
  const out = new Uint8Array(WIDTH * HEIGHT)
  for (let i = 0; i < out.length; i += 1) {
    out[i] = 255 - rgba[4 * i]!
  }
  return out
}

/** A seeded polygon around and across the target's edges, sometimes with a rectangle on the tile grid. */
function seededPolygons(next: () => number): number[][] {
  const point = () => [next() * 120 - 40, next() * 90 - 25]
  const polygon = point()
  const vertices = 3 + Math.floor(next() * 5)
  for (let v = 0; v < vertices; v += 1) {
    polygon.push(...point())
  }
  const polygons = [polygon]
  if (next() < 0.3) {
    const x = 4 * Math.floor(next() * 16)
    const y = 4 * Math.floor(next() * 12)
    polygons.push([x, y, x + 16, y, x + 16, y + 12, x, y + 12])
  }
  return polygons
}

const rectangle = (x0: number, y0: number, x1: number, y1: number) => [[x0, y0, x1, y0, x1, y1, x0, y1]]

describe('the strip intersection', () => {
  it('multiplies the coverage of 600 seeded pairs exactly as (a * b + 255) >> 8', () => {
    const next = random(7_031_964)
    let differences = 0
    let met = 0
    for (let trial = 0; trial < 600; trial += 1) {
      const a = rasterise(seededPolygons(next), next() < 0.5, new Strips())
      const b = rasterise(seededPolygons(next), next() < 0.5, new Strips())
      const out = new Strips()
      intersectStrips(a, b, out)
      met += out.count > 0 ? 1 : 0
      const got = coverage({ store: out, start: 0, end: out.count })
      const coverageA = coverage(a)
      const coverageB = coverage(b)
      for (let i = 0; i < got.length; i += 1) {
        if (got[i] !== (coverageA[i]! * coverageB[i]! + 255) >> 8) {
          differences += 1
        }
      }
    }
    expect(differences).toBe(0)
    // Most pairs meet (559 of 600 with this seed), so the product is tested, not the empty case.
    expect(met).toBeGreaterThan(500)
  })

  it('ends what it appends with Vello\'s sentinel, at the lower of the two runs\' last rows', () => {
    // clip.rs 430-432 and 551-556: x 0xffff, y the smaller last strip row of the two times the tile height, and
    // the coverage bytes' end. Here they meet only in rows 1 and 2, above that row.
    const a = rasterise([...rectangle(2, 2, 10, 10), ...rectangle(30, 30, 40, 40)], false, new Strips())
    const b = rasterise(rectangle(6, 6, 20, 20), false, new Strips())
    const out = new Strips()
    intersectStrips(a, b, out)
    const rowOf = (run: StripRun, index: number) => (run.store.data[2 * index]! >>> 16) >> 2
    const endRow = Math.min(rowOf(a, a.end - 1), rowOf(b, b.end - 1))
    const appended = { store: out, start: 0, end: out.count }
    expect(rowOf(appended, out.count - 2)).toBeLessThan(endRow)
    expect([out.data[2 * (out.count - 1)]! & 0xffff, out.data[2 * (out.count - 1)]! >>> 16, out.data[2 * out.count - 1]])
      .toEqual([SENTINEL_X, 4 * endRow, out.alphaCount])
  })

  it('appends nothing, not even a sentinel, when the two do not meet', () => {
    const out = new Strips()
    // Apart in rows, and in the same rows apart in columns.
    intersectStrips(rasterise(rectangle(2, 2, 10, 10), false, new Strips()), rasterise(rectangle(30, 30, 40, 40), false, new Strips()), out)
    intersectStrips(rasterise(rectangle(2, 2, 10, 10), false, new Strips()), rasterise(rectangle(30, 2, 40, 10), false, new Strips()), out)
    intersectStrips(rasterise(rectangle(2, 2, 10, 10), false, new Strips()), { store: new Strips(), start: 0, end: 0 }, out)
    expect(out.count).toBe(0)
    expect(out.alphaCount).toBe(0)
  })

  it('can write into the store of the run it reads, past its capacity', () => {
    const store = new Strips()
    const a = rasterise(rectangle(-20, -20, 100, 100), false, store)
    const b = rasterise([[3.5, 1.25, 60.75, 9.5, 20.25, 46.5]], false, store)
    const separate = new Strips()
    intersectStrips(a, b, separate)
    // Full to the last strip, so that the intersection's first push moves the store's arrays.
    while (2 * (store.count + 1) <= store.data.length) {
      store.push(0, 0, store.alphaCount, false)
    }
    const capacity = store.data.length
    const start = store.count
    intersectStrips(a, b, store)
    expect(store.data.length).toBeGreaterThan(capacity)
    expect(coverage({ store, start, end: store.count })).toEqual(coverage({ store: separate, start: 0, end: separate.count }))
  })
})

describe('the clip cache', () => {
  /**
   * Clip nodes 0 (a rectangle), 1 (0 ∩ a triangle), 2 (1 ∩ a rectangle beside it: nothing), 3 (2 ∩ anything), 4 (a
   * root that does not clip), 5 (4 ∩ a rectangle) and 6 (a root that clips everything) with 7 under it.
   */
  const shapes = [rectangle(4, 4, 40, 40), [[0, 0, 60, 20, 10, 46]], rectangle(44, 0, 60, 48), rectangle(0, 0, 64, 48),
    null, rectangle(20, 10, 50, 30), [], rectangle(0, 0, 64, 48)]
  const scene = { clips: { parent: Int32Array.of(-1, 0, 1, 2, -1, 4, -1, 6) } } as unknown as PageScene

  /** A raster over `shapes` that records the nodes it was asked for: PASS for a null shape, null for an empty one. */
  function recording(asked: number[]) {
    return (node: number, out: Strips): StripRun | null => {
      asked.push(node)
      const shape = shapes[node]
      if (shape === null) {
        return PASS
      }
      const run = rasterise(shape!, false, out)
      return run.end > run.start ? run : null
    }
  }
  const own = (node: number) => coverage(rasterise(shapes[node]!, false, new Strips()))
  const product = (a: Uint8Array, b: Uint8Array) => a.map((value, i) => (value * b[i]! + 255) >> 8)

  it('builds each chain once, parent ∩ own, and gives null when it clips everything', () => {
    const asked: number[] = []
    const cache = new ClipCache(scene, recording(asked))
    const one = cache.get(1)
    expect(one).toBeTruthy()
    expect(coverage(one!)).toEqual(product(own(1), own(0)))
    expect(cache.get(1)).toBe(one)
    expect(cache.get(0)).toBeTruthy()
    expect(asked).toEqual([0, 1])

    expect(cache.get(2)).toBeNull()
    // Under a chain that clips everything, the own path is never rasterised.
    expect(cache.get(3)).toBeNull()
    expect(asked).toEqual([0, 1, 2])
    expect(cache.get(6)).toBeNull()
    expect(cache.get(7)).toBeNull()
    expect(asked).toEqual([0, 1, 2, 6])

    cache.clear()
    cache.get(1)
    expect(asked).toEqual([0, 1, 2, 6, 0, 1])
  })

  it('gives a node that does not clip its parent’s chain, or no clip at a root, and asks for it once', () => {
    const asked: number[] = []
    const cache = new ClipCache(scene, recording(asked))
    expect(cache.get(4)).toBeUndefined()
    expect(cache.get(4)).toBeUndefined()
    expect(asked).toEqual([4])
    const five = cache.get(5)
    expect(coverage(five!)).toEqual(own(5))
    expect(asked).toEqual([4, 5])

    // Under a clipping parent, a node that does not clip is the parent's chain itself.
    const parents = { clips: { parent: Int32Array.of(-1, -1, -1, -1, 0) } } as unknown as PageScene
    const under = new ClipCache(parents, recording([]))
    expect(under.get(4)).toBe(under.get(0))
  })

  it('cuts every root node by its base, answers the base for node -1, and forgets everything on reset', () => {
    expect(new ClipCache(scene, recording([])).get(-1)).toBeUndefined()

    const base = rasterise(rectangle(0, 0, 32, 24), false, new Strips())
    const asked: number[] = []
    const cache = new ClipCache(scene, recording(asked))
    cache.reset(recording(asked), base)
    expect(cache.get(-1)).toBe(base)
    expect(coverage(cache.get(0)!)).toEqual(product(coverage(base), own(0)))
    expect(cache.get(4)).toBe(base)
    expect(coverage(cache.get(5)!)).toEqual(product(coverage(base), own(5)))

    // A base that clips everything: no root is ever rasterised.
    const nothing: number[] = []
    cache.reset(recording(nothing), null)
    expect(cache.get(0)).toBeNull()
    expect(cache.get(-1)).toBeNull()
    expect(nothing).toEqual([])

    // A new base: every run is built again against it.
    const other = rasterise(rectangle(16, 0, 64, 48), false, new Strips())
    const again: number[] = []
    cache.reset(recording(again), other)
    expect(coverage(cache.get(0)!)).toEqual(product(coverage(other), own(0)))
    expect(again).toEqual([0])
  })
})
