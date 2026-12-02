import { describe, expect, it } from 'vitest'
import type { Box4 } from '../scene/matrix.ts'
import { Lines } from './buffers.ts'
import { composeList } from './compose.ts'
import { ListBuilder, premulRgba8 } from './encode.ts'
import {
  commandsError, Filter, INSTANCE_WORDS, LAYER_FACTOR, LAYER_SLOT, MAX_PASSES, Mode, NO_SLOT, Op, PAINT_TYPE_SHIFT,
  PaintType, type DrawList,
} from './protocol.ts'
import { Stream } from './stream.ts'
import { renderStrips, Strips } from './strips.ts'
import { makeTiles, sortTiles, Tiles } from './tiles.ts'

const T = NO_SLOT
const L = (k: number) => LAYER_SLOT + k
const frame = (word: number) => [Op.Frame, word, 0, 0, 0, 0, 0, 0]
const draw = (first: number, count: number, slot = NO_SLOT, filter = 0, mask = NO_SLOT, mode = 0, backdrop = NO_SLOT) =>
  [Op.Draw, first, count, slot, filter, mask, mode, backdrop]
const copy = (from: number, to: number, x: number, y: number, w: number, h: number, dx = 0, dy = 0) =>
  [Op.Copy, from, to, x, y, w, h, dx | dy << 16]
const BOX: Box4 = [0, 0, 8, 8]

/** The Stream's commands and layers as plain arrays. */
function finished(stream: Stream): { commands: number[]; layers: number[] } {
  const { commands, layers } = stream.finish()
  return { commands: Array.from(commands), layers: Array.from(layers) }
}

describe('the command stream', () => {
  it('writes a stage 5 stream: one Frame of the target and the Draws joined as runs were', () => {
    const stream = new Stream(64, 48)
    stream.draw(0, 2, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    stream.draw(2, 3, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    stream.draw(5, 1, 0, Filter.Linear, NO_SLOT, 0, NO_SLOT, BOX)
    stream.draw(6, 1, 0, Filter.Linear, NO_SLOT, 0, NO_SLOT, BOX)
    stream.draw(7, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    expect(finished(stream)).toEqual({ commands: [...frame(T), ...draw(0, 5), ...draw(5, 2, 0, 1), ...draw(7, 1)], layers: [] })
    expect(stream.passes).toBe(1)
    // An empty stream still clears the target.
    expect(finished(new Stream(8, 8)).commands).toEqual(frame(T))
  })

  it('emits a layer at its close, before the parent’s pending Draws, without flushing the parent at open', () => {
    const stream = new Stream(64, 48)
    stream.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    expect(stream.open(16, 12, null)).toBe(0)
    expect([stream.frame, stream.width, stream.height]).toEqual([L(0), 16, 12])
    stream.draw(1, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    stream.close()
    expect([stream.frame, stream.width, stream.height]).toEqual([T, 64, 48])
    stream.draw(2, 1, L(0), Filter.Nearest, NO_SLOT, 0, NO_SLOT, BOX)
    expect(finished(stream)).toEqual({ commands: [...frame(L(0)), ...draw(1, 1), ...frame(T), ...draw(0, 1), ...draw(2, 1, L(0))],
      layers: [16, 12] })
    expect([stream.passes, stream.layers, stream.layerBytes, stream.copies]).toEqual([2, 1, 4 * 16 * 12, 0])
  })

  it('flushes the parent before an init copy, so the copy reads what the parent drew', () => {
    const stream = new Stream(64, 48)
    stream.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    stream.open(8, 6, [4, 3])
    stream.draw(1, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    stream.close()
    stream.draw(2, 1, L(0), 0, NO_SLOT, 0, NO_SLOT, BOX)
    expect(finished(stream).commands).toEqual([...frame(T), ...draw(0, 1), ...copy(T, L(0), 4, 3, 8, 6), ...frame(L(0)),
      ...draw(1, 1), ...frame(T), ...draw(2, 1, L(0))])
    expect(stream.copies).toBe(1)
  })

  it('copies a knockout backdrop out after a flush, into a layer no Frame names', () => {
    const stream = new Stream(64, 48)
    stream.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    expect(stream.copyOut(2, 3, 10, 12)).toBe(0)
    // Still the target's frame.
    expect(stream.frame).toBe(T)
    expect(finished(stream)).toEqual({ commands: [...frame(T), ...draw(0, 1), ...copy(T, L(0), 2, 3, 10, 12)], layers: [10, 12] })
    expect([stream.copies, stream.passes]).toEqual([1, 1])
  })

  /** A stream whose target has emitted a pass: a Draw at A, then a blend over it. */
  function withBlend(): Stream {
    const stream = new Stream(64, 48)
    stream.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, [0, 0, 8, 8])
    expect(stream.blend(1, 1, NO_SLOT, 0, NO_SLOT, 1, [4, 4, 12, 12])).toBe(true)
    return stream
  }
  const head = [...frame(T), ...draw(0, 1), ...copy(T, L(0), 4, 4, 8, 8, 4, 4)]

  it('lets blends whose boxes do not touch share one pass and one backdrop, an edge in common included', () => {
    const apart = withBlend()
    apart.blend(2, 1, NO_SLOT, 0, NO_SLOT, 2, [20, 4, 28, 12])
    expect(finished(apart)).toEqual({ commands: [...head, ...copy(T, L(0), 20, 4, 8, 8, 20, 4), ...frame(T),
      ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)), ...draw(2, 1, NO_SLOT, 0, NO_SLOT, 2, L(0))], layers: [28, 12] })
    const edge = withBlend()
    edge.blend(2, 1, NO_SLOT, 0, NO_SLOT, 2, [12, 4, 20, 12])
    expect(finished(edge).commands).toEqual([...head, ...copy(T, L(0), 12, 4, 8, 8, 12, 4), ...frame(T),
      ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)), ...draw(2, 1, NO_SLOT, 0, NO_SLOT, 2, L(0))])
    expect(edge.passes).toBe(2)
  })

  it('flushes between blends that overlap, and before a blend over a pending source-over Draw', () => {
    const overlap = withBlend()
    overlap.blend(2, 1, NO_SLOT, 0, NO_SLOT, 2, [11, 4, 19, 12])
    expect(finished(overlap).commands).toEqual([...head, ...frame(T), ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)),
      ...copy(T, L(0), 11, 4, 8, 8, 11, 4), ...frame(T), ...draw(2, 1, NO_SLOT, 0, NO_SLOT, 2, L(0))])
    const over = withBlend()
    over.draw(2, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, [30, 0, 40, 8])
    over.blend(3, 1, NO_SLOT, 0, NO_SLOT, 3, [36, 4, 44, 12])
    expect(finished(over).commands).toEqual([...head, ...frame(T), ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)), ...draw(2, 1),
      ...copy(T, L(0), 36, 4, 8, 8, 36, 4), ...frame(T), ...draw(3, 1, NO_SLOT, 0, NO_SLOT, 3, L(0))])
  })

  it('clears a frame before its first blend copies from it', () => {
    // The target is white only once its first pass has cleared it; a copy before that would read nothing.
    const stream = new Stream(64, 48)
    stream.blend(0, 1, NO_SLOT, 0, NO_SLOT, 1, [4, 4, 12, 12])
    expect(finished(stream).commands).toEqual([...frame(T), ...copy(T, L(0), 4, 4, 8, 8, 4, 4), ...frame(T),
      ...draw(0, 1, NO_SLOT, 0, NO_SLOT, 1, L(0))])
  })

  it('grows a frame’s backdrop to cover each blend, cut to the frame, patching its size and charging the growth', () => {
    const stream = withBlend()
    expect(stream.layerBytes).toBe(4 * 12 * 12)
    // Its box reaches past the frame's right edge, into the last tile: the copy stops at the edge.
    stream.blend(2, 1, NO_SLOT, 0, NO_SLOT, 2, [56, 20, 68, 28])
    expect(stream.layerBytes).toBe(4 * 64 * 28)
    const { commands, layers } = stream.finish()
    expect(Array.from(layers)).toEqual([64, 28])
    expect(Array.from(commands.subarray(24, 32))).toEqual(copy(T, L(0), 56, 20, 8, 8, 56, 20))
    const list: DrawList = { width: 64, height: 48, instances: new Uint32Array(3 * INSTANCE_WORDS), alphas: new Uint8Array(65_536),
      paints: new Uint32Array(16_384), commands, layers, mesh: new Uint32Array(0) }
    expect(commandsError(list)).toBeNull()
  })

  it('fits up to LAYER_FACTOR times the target’s bytes and MAX_PASSES, counting the open frames', () => {
    const stream = new Stream(10, 10)
    const cap = LAYER_FACTOR * 4 * 10 * 10
    expect([stream.fits(cap, 0), stream.fits(cap + 1, 0)]).toEqual([true, false])
    expect([stream.fits(0, MAX_PASSES - 1), stream.fits(0, MAX_PASSES)]).toEqual([true, false])
    stream.open(10, 10, null)
    expect([stream.fits(cap - 400, 0), stream.fits(cap - 399, 0)]).toEqual([true, false])
    // The target and the open layer each owe a pass.
    expect(stream.passes).toBe(2)
    expect([stream.fits(0, MAX_PASSES - 2), stream.fits(0, MAX_PASSES - 1)]).toEqual([true, false])
  })

  it('appends nothing for a blend whose backdrop growth does not fit', () => {
    const stream = new Stream(10, 10)
    stream.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    for (let i = 0; i < LAYER_FACTOR; i += 1) {
      stream.copyOut(0, 0, 10, 10)
    }
    expect(stream.blend(1, 1, NO_SLOT, 0, NO_SLOT, 1, [0, 0, 1, 1])).toBe(false)
    expect([stream.layers, stream.copies, stream.layerBytes]).toEqual([LAYER_FACTOR, LAYER_FACTOR, LAYER_FACTOR * 400])
    expect(finished(stream).commands).toEqual([...frame(T), ...draw(0, 1),
      ...Array.from({ length: LAYER_FACTOR }, (_, k) => copy(T, L(k), 0, 0, 10, 10)).flat()])
  })

  it('appends nothing for a blend whose flush does not fit, and still takes one that needs none', () => {
    const stream = new Stream(64, 64)
    // Each copyOut after a Draw flushes one pass: MAX_PASSES - 1 of them, and the target's own owed pass.
    for (let i = 0; i < MAX_PASSES - 1; i += 1) {
      stream.draw(i, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, [0, 0, 4, 4])
      stream.copyOut(0, 0, 1, 1)
    }
    stream.draw(MAX_PASSES, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, [0, 0, 4, 4])
    expect(stream.passes).toBe(MAX_PASSES)
    const copies = stream.copies
    expect(stream.blend(MAX_PASSES + 1, 1, NO_SLOT, 0, NO_SLOT, 1, [0, 0, 4, 4])).toBe(false)
    expect(stream.copies).toBe(copies)
    expect(stream.blend(MAX_PASSES + 2, 1, NO_SLOT, 0, NO_SLOT, 1, [8, 0, 12, 4])).toBe(true)
    const { commands } = stream.finish()
    expect(commands.filter((_, i) => i % 8 === 0 && commands[i] === Op.Frame).length).toBe(MAX_PASSES)
    expect(commands.filter((_, i) => i % 8 === 1 && commands[i - 1] === Op.Draw && commands[i] === MAX_PASSES + 1).length).toBe(0)
  })

  it('answers for a knockout element’s blends before any is drawn: the backdrop over all their boxes, a flush each', () => {
    const stream = new Stream(10, 10)
    for (let i = 0; i < LAYER_FACTOR - 1; i += 1) {
      stream.copyOut(0, 0, 10, 10)
    }
    // 400 bytes are left: a backdrop over (0, 0)..(10, 10) fits, and 11 px tall is cut to the frame's 10.
    expect(stream.canBlend([[0, 0, 4, 4], [6, 6, 10, 11]])).toBe(true)
    stream.copyOut(0, 0, 1, 1)
    expect(stream.canBlend([[0, 0, 4, 4], [6, 6, 10, 10]])).toBe(false)
    expect(stream.canBlend([[0, 0, 4, 4], [6, 6, 9, 11]])).toBe(true)
    // Asking changes nothing.
    expect([stream.layers, stream.layerBytes]).toEqual([LAYER_FACTOR, (LAYER_FACTOR - 1) * 400 + 4])
    const passes = new Stream(64, 64)
    for (let i = 0; i < MAX_PASSES - 3; i += 1) {
      passes.draw(i, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, [0, 0, 4, 4])
      passes.copyOut(0, 0, 1, 1)
    }
    // The target owes one pass: two blends, a flush each, are the last two; a third is one too many.
    expect(passes.passes).toBe(MAX_PASSES - 2)
    expect(passes.canBlend([[0, 0, 4, 4], [0, 0, 4, 4]])).toBe(true)
    expect(passes.canBlend([[0, 0, 4, 4], [0, 0, 4, 4], [0, 0, 4, 4]])).toBe(false)
  })

  it('joins source-over Draws, never blended or knockout ones, and never across instances or frames', () => {
    const blended = (second: Box4) => {
      const stream = withBlend()
      stream.blend(2, 3, NO_SLOT, 0, NO_SLOT, 1, second)
      return finished(stream).commands.slice(head.length)
    }
    // Apart: one pass and two Draws, contiguous and with equal words though they are.
    expect(blended([20, 4, 28, 12])).toEqual([...copy(T, L(0), 20, 4, 8, 8, 20, 4), ...frame(T),
      ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)), ...draw(2, 3, NO_SLOT, 0, NO_SLOT, 1, L(0))])
    // Overlapping: the second reads the first's result, so its copy waits for the first's pass.
    expect(blended([8, 4, 16, 12])).toEqual([...frame(T), ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 1, L(0)),
      ...copy(T, L(0), 8, 4, 8, 8, 8, 4), ...frame(T), ...draw(2, 3, NO_SLOT, 0, NO_SLOT, 1, L(0))])

    const gap = new Stream(64, 48)
    gap.draw(0, 2, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    gap.draw(3, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    expect(finished(gap).commands).toEqual([...frame(T), ...draw(0, 2), ...draw(3, 1)])
    const frames = new Stream(64, 48)
    frames.draw(0, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    frames.open(8, 8, null)
    frames.draw(1, 1, NO_SLOT, 0, NO_SLOT, 0, NO_SLOT, BOX)
    frames.close()
    expect(finished(frames).commands).toEqual([...frame(L(0)), ...draw(1, 1), ...frame(T), ...draw(0, 1)])
    const knockout = new Stream(64, 48)
    knockout.draw(0, 1, NO_SLOT, 0, NO_SLOT, Mode.Erase, NO_SLOT, BOX)
    knockout.draw(1, 1, NO_SLOT, 0, NO_SLOT, Mode.Erase, NO_SLOT, BOX)
    expect(finished(knockout).commands).toEqual([...frame(T), ...draw(0, 1, NO_SLOT, 0, NO_SLOT, 16),
      ...draw(1, 1, NO_SLOT, 0, NO_SLOT, 16)])
  })

  it('draws a mesh into a layer only, and refuses to finish or close the target with a frame open', () => {
    const stream = new Stream(64, 48)
    expect(() => stream.mesh(0, 3)).toThrow(/layer/)
    expect(() => stream.close()).toThrow(/target/)
    stream.open(8, 8, null)
    stream.mesh(0, 6)
    expect(() => stream.finish()).toThrow(/open/)
    stream.close()
    expect(finished(stream).commands).toEqual([...frame(L(0)), Op.Mesh, 0, 6, 0, 0, 0, 0, 0, ...frame(T)])
  })
})

describe('the command stream’s deferred passes', () => {
  const W = 40
  const H = 32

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

  /**
   * One seeded program, written twice over the same instances: by Stream, and naively, each operation flushed at once
   * in program order (a Frame before every Draw, a blend's Copy just before its Draw).
   */
  function program(seed: number): { stream: DrawList; naive: DrawList } {
    const next = random(seed)
    const int = (n: number) => Math.floor(next() * n)
    const builder = new ListBuilder()
    const stream = new Stream(W, H)
    const lines = new Lines()
    const tiles = new Tiles()
    // The naive stream: its commands, its layers, and its open frames with their backdrops (one frame-sized layer each).
    const out: number[] = [...frame(T)]
    const layers: number[] = []
    const frames: { word: number; width: number; height: number; backdrop: number }[] = [{ word: T, width: W, height: H, backdrop: -1 }]
    const naiveLayer = (w: number, h: number) => {
      layers.push(w, h)
      return layers.length / 2 - 1
    }

    /** A rectangle at fractional corners in the current frame, its instances added; null when none land in it. */
    const rect = (x0: number, y0: number, x1: number, y1: number, payload: number, paint: number, comp: number) => {
      lines.clear()
      lines.push(x0, y0, x1, y0)
      lines.push(x1, y0, x1, y1)
      lines.push(x1, y1, x0, y1)
      lines.push(x0, y1, x0, y0)
      makeTiles(lines, stream.width, stream.height, tiles)
      sortTiles(tiles)
      const strips = new Strips()
      renderStrips(tiles, lines, false, strips)
      return builder.strips(strips, 0, strips.count, payload, paint, comp, stream.width, stream.height)
    }
    /** One Draw in the current frame, in source-over or a random blend mode; Erase and Restore when it is a knockout element. */
    const paint = (x0: number, y0: number, x1: number, y1: number, payload: number, paintWord: number, slot: number,
      naiveSlot: number, knockout: { stream: number; naive: number } | null) => {
      const mode = next() < 0.4 ? 1 + int(15) : 0
      const comp = mode === 0 ? 0 : 1 + builder.comp(0, 0, mode, 0, 0, 0, 1, -1, -1)
      const added = rect(x0, y0, x1, y1, payload, paintWord, comp)
      if (added === null) {
        return
      }
      const { first, count, box } = added
      const top = frames.at(-1)!
      if (knockout !== null) {
        stream.draw(first, count, slot, 0, NO_SLOT, Mode.Erase, NO_SLOT, box)
        out.push(...frame(top.word), ...draw(first, count, naiveSlot, 0, NO_SLOT, Mode.Erase))
        if (knockout.stream !== NO_SLOT) {
          stream.draw(first, count, slot, 0, NO_SLOT, Mode.Restore, knockout.stream, box)
          out.push(...frame(top.word), ...draw(first, count, naiveSlot, 0, NO_SLOT, Mode.Restore, knockout.naive))
        }
      }
      if (mode === 0) {
        stream.draw(first, count, slot, 0, NO_SLOT, 0, NO_SLOT, box)
        out.push(...frame(top.word), ...draw(first, count, naiveSlot))
        return
      }
      // Past the layer bound the blend draws nothing, in either stream.
      if (!stream.blend(first, count, slot, 0, NO_SLOT, mode, box)) {
        return
      }
      if (top.backdrop < 0) {
        top.backdrop = naiveLayer(top.width, top.height)
      }
      const [bx0, by0] = box
      const bx1 = Math.min(box[2], top.width)
      const by1 = Math.min(box[3], top.height)
      out.push(...copy(top.word, L(top.backdrop), bx0, by0, bx1 - bx0, by1 - by0, bx0, by0), ...frame(top.word),
        ...draw(first, count, naiveSlot, 0, NO_SLOT, mode, L(top.backdrop)))
    }
    /** A solid rectangle, opaque or translucent, somewhere in (or past the edge of) the current frame. */
    const fill = (knockout: { stream: number; naive: number } | null) => {
      const x0 = next() * stream.width * 1.2 - 2
      const y0 = next() * stream.height * 1.2 - 2
      const colour = premulRgba8(int(0x100_0000), next() < 0.3 ? 1 : next())
      paint(x0, y0, x0 + 1 + next() * 20, y0 + 1 + next() * 16, colour, 0, NO_SLOT, NO_SLOT, knockout)
    }
    /** A layer in a whole-pixel box of the current frame, drawn into, then composited where it came from. */
    const group = (depth: number, knockout: { stream: number; naive: number } | null) => {
      const top = frames.at(-1)!
      const w = 1 + int(top.width)
      const h = 1 + int(top.height)
      const x = int(top.width - w + 1)
      const y = int(top.height - h + 1)
      const init = next() < 0.4
      // A knockout group: a non-isolated one first copies its backdrop out of the parent.
      const isKnockout = next() < 0.3
      let inner: { stream: number; naive: number } | null = null
      if (isKnockout) {
        inner = { stream: NO_SLOT, naive: NO_SLOT }
        if (next() < 0.6) {
          inner = { stream: L(stream.copyOut(x, y, w, h)), naive: L(naiveLayer(w, h)) }
          out.push(...copy(top.word, inner.naive, x, y, w, h))
        }
      }
      const k = stream.open(w, h, init ? [x, y] : null)
      const naive = naiveLayer(w, h)
      if (init) {
        out.push(...copy(top.word, L(naive), x, y, w, h))
      }
      frames.push({ word: L(naive), width: w, height: h, backdrop: -1 })
      for (let n = 1 + int(5); n > 0; n -= 1) {
        if (depth < 3 && next() < 0.25) {
          group(depth + 1, inner)
        } else {
          fill(inner)
        }
      }
      stream.close()
      frames.pop()
      const opacity = 128 + int(128)
      const uv = builder.imagePaint([1 / w, 0, 0, 1 / h, -x / w, -y / h], opacity, 0)
      paint(x, y, x + w, y + h, 0, (PaintType.Image << PAINT_TYPE_SHIFT | uv) >>> 0, L(k), L(naive), knockout)
    }

    for (let n = 2 + int(8); n > 0; n -= 1) {
      if (next() < 0.35) {
        group(0, null)
      } else {
        fill(null)
      }
    }
    const { commands, layers: streamLayers } = stream.finish()
    return {
      stream: builder.finish(commands, streamLayers, W, H),
      naive: builder.finish(Uint32Array.from(out), Uint32Array.from(layers), W, H),
    }
  }

  it('gives the naive stream’s picture, byte for byte, on 300 seeded programs', () => {
    let deferred = 0
    for (let seed = 1; seed <= 300; seed += 1) {
      const { stream, naive } = program(seed)
      expect(commandsError(stream), `seed ${seed}`).toBeNull()
      const a = composeList(stream, [])
      const b = composeList(naive, [])
      if (a.some((byte, i) => byte !== b[i])) {
        expect.fail(`seed ${seed}: the deferred stream's picture differs from the naive one`)
      }
      // The property is only worth its seeds if passes were deferred: fewer Frames than the naive stream's.
      deferred += stream.commands.length < naive.commands.length ? 1 : 0
    }
    expect(deferred).toBeGreaterThan(250)
  })
})
