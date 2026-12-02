import { describe, expect, it } from 'vitest'
import { IDENTITY, type Mat6 } from '../scene/matrix.ts'
import { composeList, mipChain, patternTexture, type Texture } from './compose.ts'
import { ListBuilder } from './encode.ts'
import { gradientParams, stopColour } from './gradient.ts'
import {
  Comp, DATA_ROW_BYTES, Filter, LAYER_SLOT, Mode, NO_SLOT, Op, PAINT_TYPE_SHIFT, PaintType, type DrawList,
} from './protocol.ts'

const T = NO_SLOT
const L = (k: number) => LAYER_SLOT + k
const frame = (word: number) => [Op.Frame, word, 0, 0, 0, 0, 0, 0]
const draw = (first: number, count: number, slot = NO_SLOT, filter = 0, mask = NO_SLOT, mode = 0, backdrop = NO_SLOT) =>
  [Op.Draw, first, count, slot, filter, mask, mode, backdrop]
const copy = (from: number, to: number, x: number, y: number, w: number, h: number, dx = 0, dy = 0) =>
  [Op.Copy, from, to, x, y, w, h, dx | dy << 16]
const IMAGE = PaintType.Image << PAINT_TYPE_SHIFT

/**
 * A draw list written out by hand: instances as 6 words, commands as words, layers as sizes; the paints and the mesh
 * are what `builder` holds, and the coverage bytes are `alphaBytes`.
 */
function list(width: number, height: number, instances: number[][], commands: number[][],
  { layers = [], builder = new ListBuilder(), alphaBytes = [] }: { layers?: number[]; builder?: ListBuilder; alphaBytes?: number[] } = {},
): DrawList {
  const alphas = new Uint8Array(DATA_ROW_BYTES)
  alphas.set(alphaBytes)
  return { ...builder.finish(Uint32Array.from(commands.flat()), Uint32Array.from(layers), width, height),
    instances: Uint32Array.from(instances.flat()), alphas }
}

/** One 4-px instance row covering x0..x0 + width at y, filled (no alpha column). */
const filled = (x0: number, width: number, payload: number, paint = 0, comp = 0, y = 0) =>
  [x0 | y << 16, width, 0, payload, paint, comp]
/** The same row at coverage bytes from column `column`, which `alphaBytes` holds four a pixel. */
const covered = (x0: number, width: number, payload: number, column: number, paint = 0, comp = 0) =>
  [x0, width | width << 16, column, payload, paint, comp]

function pixel(rgba: Uint8Array, width: number, x: number, y: number): number[] {
  return Array.from(rgba.subarray(4 * (y * width + x), 4 * (y * width + x) + 4))
}

describe('the CPU compositor', () => {
  it('rounds once per store, as the GPU blends into an 8-bit target', () => {
    // Premultiplied r g b a = 150, 0, 0, 200, at coverage 100/255, over white:
    // r = floor(255 * (100/255 * 150/255 + 1 * (1 - 100/255 * 200/255)) + 0.5) = floor(235.39 + 0.5) = 235,
    // g = b = floor(176.57 + 0.5) = 177. Rounding the source first, then the blend, would give r = 236.
    const colour = 150 | 200 << 24
    const once = composeList(list(4, 4, [covered(0, 4, colour, 0)], [frame(T), draw(0, 1)], { alphaBytes: new Array(16).fill(100) }), [])
    expect(pixel(once, 4, 0, 0)).toEqual([235, 177, 177, 255])
    // The same colour again in a filled gap: r = floor(150 + 235 * 55/255 + 0.5) = 201, g = floor(177 * 55/255 + 0.5) = 38.
    const twice = composeList(list(4, 4, [covered(0, 4, colour, 0), filled(0, 4, colour)], [frame(T), draw(0, 2)],
      { alphaBytes: new Array(16).fill(100) }), [])
    expect(pixel(twice, 4, 0, 0)).toEqual([201, 38, 38, 255])
    // Outside every instance the target stays white.
    expect(pixel(composeList(list(8, 4, [filled(0, 4, colour)], [frame(T), draw(0, 1)]), []), 8, 4, 0)).toEqual([255, 255, 255, 255])
  })

  it('builds the mip chain to 1 x 1 with max(1, size >> level), each 2 x 2 average rounded', () => {
    expect(mipChain(patternTexture(13, 6, 1)).map(({ width, height }) => [width, height])).toEqual([[13, 6], [6, 3], [3, 1], [1, 1]])
    expect(mipChain(patternTexture(1, 5, 2)).map(({ width, height }) => [width, height])).toEqual([[1, 5], [1, 2], [1, 1]])
    const square: Texture = { width: 2, height: 2, data: Uint8Array.of(10, 1, 0, 255, 20, 2, 0, 255, 30, 3, 0, 255, 41, 4, 0, 255) }
    // (10 + 20 + 30 + 41) / 4 = 25.25 and (1 + 2 + 3 + 4) / 4 = 2.5, rounded to nearest.
    expect(Array.from(mipChain(square)[1]!.data)).toEqual([25, 3, 0, 255])
  })

  it('samples bilinearly at a texel centre exactly that texel, and the level a paint names', () => {
    const chain = mipChain(patternTexture(4, 4, 3))
    // u = px / 4 and v = py / 4: each pixel centre is a texel centre.
    const uv: Mat6 = [0.25, 0, 0, 0.25, 0, 0]
    const drawn = (filter: number, lod: number) => {
      const builder = new ListBuilder()
      const paint = IMAGE | builder.imagePaint(uv, 255, lod)
      return composeList(list(4, 4, [filled(0, 4, 0, paint)], [frame(T), draw(0, 1, 0, filter)], { builder }), [chain])
    }
    const linear = drawn(Filter.Linear, 0)
    expect(linear).toEqual(drawn(Filter.Nearest, 0))
    for (let i = 0; i < 16; i += 1) {
      const texel = chain[0]!.data.subarray(4 * i, 4 * i + 4)
      for (let channel = 0; channel < 3; channel += 1) {
        expect(linear[4 * i + channel]).toBe(Math.floor(255 * (texel[channel]! / 255 + 1 - texel[3]! / 255) + 0.5))
      }
    }
    // Level 1 is 2 x 2: the top left four pixels all show its first texel.
    const level = chain[1]!.data
    const one = drawn(Filter.Nearest, 1)
    for (const i of [0, 1, 4, 5]) {
      expect(one[4 * i]).toBe(Math.floor(255 * (level[0]! / 255 + 1 - level[3]! / 255) + 0.5))
    }
  })

  it('clamps nearest sampling to the edge texels, and scales images by opacity and masks by their colour', () => {
    const texture: Texture = { width: 2, height: 1, data: Uint8Array.of(255, 0, 0, 255, 0, 0, 128, 128) }
    const one = (uv: Mat6, z: number, type: number, width = 4) => {
      const builder = new ListBuilder()
      const paint = (type << PAINT_TYPE_SHIFT | builder.imagePaint(uv, z, 0)) >>> 0
      return composeList(list(width, 4, [filled(0, width, 0, paint)], [frame(T), draw(0, 1, 0, Filter.Nearest)], { builder }), [[texture]])
    }
    // u = (px - 2) / 4: pixels 0 and 1 lie left of the image, 6 and 7 right of it.
    const edges = one([0.25, 0, 0, 0, -0.5, 0.5], 255, PaintType.Image, 8)
    expect(Array.from({ length: 8 }, (_, x) => edges[4 * x])).toEqual([255, 255, 255, 255, 127, 127, 127, 127])
    expect(edges[4 * 7 + 2]).toBe(255)
    // Opacity 102/255 = 0.4 on the opaque red texel: g = floor(255 * (1 - 0.4) + 0.5) = 153.
    expect(pixel(one([0, 0, 0, 0, 0.25, 0.5], 102, PaintType.Image), 4, 0, 0)).toEqual([255, 153, 153, 255])
    // A mask paints its colour (premultiplied 0, 0, 200, 200) times the texel's alpha, 128/255 here:
    // r = floor(255 * (1 - 200/255 * 128/255) + 0.5) = floor(154.6 + 0.5) = 155, b = floor(255 * (200/255 * 128/255) + 154.6 + 0.5) = 255.
    expect(pixel(one([0, 0, 0, 0, 0.75, 0.5], 0xc8c8_0000, PaintType.Mask), 4, 0, 0)).toEqual([155, 155, 255, 255])
  })

  it('skips the Draws of a slot without a texture', () => {
    const builder = new ListBuilder()
    const paint = IMAGE | builder.imagePaint([0, 0, 0, 0, 0.5, 0.5], 255, 0)
    const drawn = composeList(list(4, 4, [filled(0, 4, 0, paint), filled(0, 4, 0xff00_00ff)], [frame(T), draw(0, 1, 0), draw(1, 1)],
      { builder }), [null])
    expect(pixel(drawn, 4, 0, 0)).toEqual([255, 0, 0, 255])
  })

  // The W3C compositing formulas (Compositing and Blending Level 1 § 10) worked by hand for one pixel: an opaque
  // backdrop Cb = (204, 102, 51) / 255 = (0.8, 0.4, 0.2) and a source of alpha 0.6, premultiplied (51, 102, 153, 153),
  // so Cs = (1/3, 2/3, 1). With an opaque backdrop the composite is 0.6 B(Cb, Cs) + 0.4 Cb, and at coverage c the frame
  // takes Cb (1 - c) + c composite, rounded once.
  const MODES: [string, number[], number[]][] = [
    // B = Cs.
    ['normal', [133, 143, 173], [168, 122, 112]],
    // Cb Cs = (0.2667, 0.2667, 0.2).
    ['multiply', [122, 82, 51], [163, 92, 51]],
    // Cb + Cs - Cb Cs = (0.8667, 0.8, 1).
    ['screen', [214, 163, 173], [209, 133, 112]],
    // HardLight(Cs, Cb): (1 - 2 (1 - 0.8)(1 - 1/3)... ) = (0.7333, 0.5333, 0.4).
    ['overlay', [194, 122, 82], [199, 112, 66]],
    // min = (1/3, 0.4, 0.2).
    ['darken', [133, 102, 51], [168, 102, 51]],
    // max = (0.8, 2/3, 1).
    ['lighten', [204, 143, 173], [204, 122, 112]],
    // min(1, Cb / (1 - Cs)) = (1, 1, 1): Cs = 1 gives 1.
    ['color-dodge', [235, 194, 173], [219, 148, 112]],
    // 1 - min(1, (1 - Cb) / Cs) = (0.4, 0.1, 0.2).
    ['color-burn', [143, 56, 51], [173, 79, 51]],
    // Cs ≤ 0.5: 2 Cb Cs, else Screen(Cb, 2 Cs - 1) = (0.5333, 0.6, 1).
    ['hard-light', [163, 133, 173], [184, 117, 112]],
    // Cs ≤ 0.5: Cb - (1 - 2 Cs) Cb (1 - Cb); else Cb + (2 Cs - 1)(D(Cb) - Cb), D = sqrt(Cb) for g, the polynomial for b
    // (Cb ≤ 0.25) = (0.7467, 0.4775, 0.448).
    ['soft-light', [196, 114, 89], [200, 108, 70]],
    // |Cb - Cs| = (0.4667, 0.2667, 0.8).
    ['difference', [153, 82, 143], [178, 92, 97]],
    // Cb + Cs - 2 Cb Cs = (0.6, 0.5333, 0.8).
    ['exclusion', [173, 122, 143], [189, 112, 97]],
    // SetLum(SetSat(Cs, Sat(Cb) = 0.6), Lum(Cb) = 0.458) = (0.255, 0.555, 0.855).
    ['hue', [121, 126, 151], [162, 114, 101]],
    // SetLum(SetSat(Cb, Sat(Cs) = 2/3), Lum(Cb)) = (0.8336, 0.3891, 0.1669).
    ['saturation', [209, 100, 46], [207, 101, 48]],
    // SetLum(Cs, Lum(Cb)) = (0.228, 0.5613, 0.8947).
    ['color', [116, 127, 157], [160, 114, 104]],
    // SetLum(Cb, Lum(Cs) = 0.7) = (0.9053, 0.5053, 0.3053).
    ['luminosity', [220, 118, 67], [212, 110, 59]],
  ]
  for (const [mode, [name, full, half]] of MODES.entries()) {
    it(`blends ${name} as the W3C formulas, at full coverage and at 128/255, rounding only the result`, () => {
      for (const [coverage, expected] of [[255, full], [128, half]] as const) {
        const builder = new ListBuilder()
        const comp = 1 + builder.comp(0, 0, mode, 0, 0, 0, 1, -1, -1)
        const source = 51 | 102 << 8 | 153 << 16 | 153 << 24
        const instances = [filled(0, 4, 0xff33_66cc), coverage === 255 ? filled(0, 4, source, 0, comp) : covered(0, 4, source, 0, 0, comp)]
        // Normal is the source-over pipeline, as the walk draws it; the others read a copy of the frame under them.
        const commands = mode === 0 ? [frame(T), draw(0, 1), draw(1, 1)]
          : [frame(T), draw(0, 1), copy(T, L(0), 0, 0, 4, 4), frame(T), draw(1, 1, NO_SLOT, 0, NO_SLOT, mode, L(0))]
        const drawn = composeList(list(4, 4, instances, commands, { layers: [4, 4], builder, alphaBytes: new Array(16).fill(coverage) }), [])
        expect(pixel(drawn, 4, 1, 2), `${name} at ${coverage}`).toEqual([...expected, 255])
      }
    })
  }

  it('takes soft-light’s polynomial D below Cb = 0.25, where it parts from sqrt', () => {
    // Cb = 13/255 under opaque white: B = D(Cb) = ((16 Cb - 12) Cb + 4) Cb = 0.1749, 45 (sqrt(Cb) would give 58).
    const builder = new ListBuilder()
    const comp = 1 + builder.comp(0, 0, 9, 0, 0, 0, 1, -1, -1)
    const commands = [frame(T), draw(0, 1), copy(T, L(0), 0, 0, 4, 4), frame(T), draw(1, 1, NO_SLOT, 0, NO_SLOT, 9, L(0))]
    const drawn = composeList(list(4, 4, [filled(0, 4, 0xff0d_0d0d), filled(0, 4, 0xffff_ffff, 0, comp)], commands,
      { layers: [4, 4], builder }), [])
    expect(pixel(drawn, 4, 1, 2)).toEqual([45, 45, 45, 255])
  })

  it('takes a knockout element’s shape out by its paint’s own alpha, then restores the backdrop under that shape', () => {
    // One RGBA texel of alpha 128, drawn at opacity 153 and coverage 200: k = 128/255 · 200/255, without the opacity.
    const texel: Texture = { width: 1, height: 1, data: Uint8Array.of(100, 50, 0, 128) }
    const k = (128 / 255) * (200 / 255)
    const builder = new ListBuilder()
    const paint = IMAGE | builder.imagePaint([0, 0, 0, 0, 0.5, 0.5], 153, 0)
    const backdrop = 30 | 60 << 8 | 90 << 16 | 120 << 24
    const instances = [covered(0, 4, 0, 0, paint), filled(0, 4, backdrop)]
    const options = { layers: [4, 4], builder, alphaBytes: new Array(16).fill(200) }
    const erased = composeList(list(4, 4, instances, [frame(L(0)), draw(1, 1), frame(T), draw(0, 1, 0, 0, NO_SLOT, Mode.Erase)],
      options), [[texel]])
    // d (1 - k) on the white target, every channel alike.
    const d = Math.floor(255 * (1 - k) + 0.5)
    expect(pixel(erased, 4, 0, 0)).toEqual([d, d, d, d])
    const restored = composeList(list(4, 4, instances, [frame(L(0)), draw(1, 1), frame(T), draw(0, 1, 0, 0, NO_SLOT, Mode.Erase),
      draw(0, 1, 0, 0, NO_SLOT, Mode.Restore, L(0))], options), [[texel]])
    // + k B (1 - d.a).
    expect(pixel(restored, 4, 0, 0)).toEqual([30, 60, 90, 120].map((b) => Math.floor(255 * (d / 255 + k * (b / 255) * (1 - d / 255)) + 0.5)))
  })

  it('takes a gradient element’s shape from the gradient’s alpha at each pixel', () => {
    const builder = new ListBuilder()
    // Opaque red at t = 0 to transparent at t = 1, t = x / 4 across the row, at opacity 128.
    const paint = PaintType.LinearGradient << PAINT_TYPE_SHIFT
      | builder.gradientPaint([0.25, 0, 0, 0, 0, 0], 128, 0, 0, 1, 0, [{ t: 0, rgba: 0xff00_00ff }, { t: 1, rgba: 0 }])
    const erased = composeList(list(4, 4, [filled(0, 4, 0, paint)], [frame(T), draw(0, 1, NO_SLOT, 0, NO_SLOT, Mode.Erase)], { builder }), [])
    for (let x = 0; x < 4; x += 1) {
      const t = 0.25 * (x + 0.5) + 0.00001
      const d = Math.floor(255 * (1 - (1 - t)) + 0.5)
      expect(pixel(erased, 4, x, 1), String(x)).toEqual([d, d, d, d])
    }
  })

  /** Opaque black over white under comp `comp`, mask layer 0 holding one premultiplied colour `q` over its 4 × 4. */
  function masked(q: number, compOf: (builder: ListBuilder) => number, width = 4): Uint8Array {
    const builder = new ListBuilder()
    const comp = 1 + compOf(builder)
    const instances = [filled(0, 4, q), ...Array.from({ length: width / 4 }, (_, i) => filled(4 * i, 4, 0xff00_0000, 0, comp))]
    return composeList(list(width, 4, instances, [frame(L(0)), draw(0, 1), frame(T), draw(1, width / 4, NO_SLOT, 0, L(0))],
      { layers: [4, 4], builder }), [])
  }

  it('reads a luminosity mask as pdf.js does: the 8-bit composite over BC, then (0.3 r + 0.59 g + 0.11 b + 0.5) | 0', () => {
    // q = (123, 61, 41, 187) over BC (51, 153, 230) is (137, 102, 102) in 8 bits, whose luminosity is 112.5 exactly: 113.
    // From the unrounded composite it would round to 112.
    const drawn = masked(123 | 61 << 8 | 41 << 16 | 187 << 24, (b) => b.comp(Comp.LuminosityMask, 0, 0, 0x33_99e6, 0, 0, 1, -1, -1))
    expect(pixel(drawn, 4, 2, 1)).toEqual([255 - 113, 255 - 113, 255 - 113, 255])
  })

  it('maps a mask through its table’s R byte, and gives a pixel outside the mask’s layer its out-of-box value', () => {
    // R inverts; G, B and A are the identity.
    const transfers = new Uint8Array(1024)
    for (let i = 0; i < 256; i += 1) {
      transfers.set([255 - i], i)
      transfers.set([i], 256 + i)
      transfers.set([i], 512 + i)
      transfers.set([i], 768 + i)
    }
    const drawn = masked(187 << 24, (b) => b.comp(Comp.AlphaMask, 77, 0, 0, 0, 0, 1, -1, b.table(transfers, 0)), 8)
    // Alpha 187 through R: 68 of coverage; the A byte would leave it 187.
    expect(pixel(drawn, 8, 1, 1)).toEqual([187, 187, 187, 255])
    // x 4..7 lie past the 4 × 4 mask: oob 77.
    expect(pixel(drawn, 8, 5, 1)).toEqual([178, 178, 178, 255])
  })

  /** A 1 × 1 image texel (premultiplied 40, 100, 20, 128) at opacity 255 over white, under a comp of `kind` with the transfer table below. */
  function transferred(kind: number): Uint8Array {
    const transfers = new Uint8Array(1024)
    for (let i = 0; i < 256; i += 1) {
      transfers[i] = 255 - i
      transfers[256 + i] = i >> 1
      transfers[512 + i] = Math.min(255, 2 * i)
      transfers[768 + i] = i
    }
    const builder = new ListBuilder()
    const paint = IMAGE | builder.imagePaint([0, 0, 0, 0, 0.5, 0.5], 255, 0)
    const comp = 1 + builder.comp(kind, 0, 0, 0, 0, 0, 1, builder.table(transfers, 0), -1)
    return composeList(list(4, 4, [filled(0, 4, 0, paint, comp)], [frame(T), draw(0, 1, 0)], { builder }),
      [[{ width: 1, height: 1, data: Uint8Array.of(40, 100, 20, 128) }]])
  }
  const a = 128 / 255
  const over = (mapped: number[]) => [...mapped.map((m) => Math.floor(255 * ((m / 255) * a + (1 - a)) + 0.5)), 255]

  it('maps a textured paint’s unpremultiplied colour through its transfer table, indexed at round(255 c / a)', () => {
    // 40 / 128 · 255 = 79.7 -> 80 -> R 175; 100 / 128 · 255 = 199.2 -> 199 -> G 99; 20 / 128 · 255 = 39.8 -> 40 -> B 80.
    expect(pixel(transferred(0), 4, 0, 0)).toEqual(over([175, 99, 80]))
  })

  it('makes a gray group’s paint Rec. 709 luma of its premultiplied colour first, then maps it', () => {
    const luma = 0.2126 * (40 / 255) + 0.7152 * (100 / 255) + 0.0722 * (20 / 255)
    const index = Math.round(Math.min(luma / a, 1) * 255)
    expect(pixel(transferred(Comp.GrayPaint), 4, 0, 0)).toEqual(over([255 - index, index >> 1, Math.min(255, 2 * index)]))
  })

  it('indexes a transfer table at a tie as WGSL round does, to the even index', () => {
    // Premultiplied (1, 0, 0, 6): 255 · 1/6 = 42.5 exactly, in f32 as here. R is 0 at 42 and 255 at 43.
    const transfers = new Uint8Array(1024)
    transfers[43] = 255
    const builder = new ListBuilder()
    const paint = IMAGE | builder.imagePaint([0, 0, 0, 0, 0.5, 0.5], 255, 0)
    const comp = 1 + builder.comp(0, 0, 0, 0, 0, 0, 1, builder.table(transfers, 0), -1)
    const drawn = composeList(list(4, 4, [filled(0, 4, 0, paint, comp)], [frame(T), draw(0, 1, 0)], { builder }),
      [[{ width: 1, height: 1, data: Uint8Array.of(1, 0, 0, 6) }]])
    // Black at alpha 6/255 over white: floor(255 (1 - 6/255) + 0.5) = 249. Index 43 would leave r at 255.
    expect(pixel(drawn, 4, 0, 0)).toEqual([249, 249, 249, 255])
  })

  it('makes a gray mask group’s texel Rec. 709 luma before the luminosity', () => {
    // Opaque (200, 100, 50): luma 117.65 -> 118 in each channel, whose luminosity is 118. Ungrayed it would be
    // 0.3 · 200 + 0.59 · 100 + 0.11 · 50 + 0.5 = 125.
    const drawn = masked(200 | 100 << 8 | 50 << 16 | 255 << 24, (b) => b.comp(Comp.LuminosityMask | Comp.GrayMask, 0, 0, 0, 0, 0, 1, -1, -1))
    expect(pixel(drawn, 4, 2, 1)).toEqual([255 - 118, 255 - 118, 255 - 118, 255])
  })

  it('leaves a blended Draw’s pixel of no coverage as the pass drew it, not as the backdrop copy holds it', () => {
    // The copy holds blue; the pass then draws red, and a multiply Draw whose first px column has no coverage.
    const builder = new ListBuilder()
    const comp = 1 + builder.comp(0, 0, 1, 0, 0, 0, 1, -1, -1)
    const instances = [filled(0, 4, 0xffff_0000), filled(0, 4, 0xff00_00ff), covered(0, 4, 0xff80_8080, 0, 0, comp)]
    const commands = [frame(T), draw(0, 1), copy(T, L(0), 0, 0, 4, 4), frame(T), draw(1, 1), draw(2, 1, NO_SLOT, 0, NO_SLOT, 1, L(0))]
    const drawn = composeList(list(4, 4, instances, commands, { layers: [4, 4], builder, alphaBytes: [0, 0, 0, 0, ...new Array(12).fill(255)] }), [])
    expect(pixel(drawn, 4, 0, 0)).toEqual([255, 0, 0, 255])
    // Covered: blue times gray 128/255.
    expect(pixel(drawn, 4, 1, 0)).toEqual([0, 0, 128, 255])
  })

  it('dodges a backdrop channel of 0 to 0, whatever the source', () => {
    // Opaque white over opaque (0, 102, 51): B = 0 where Cb = 0, else min(1, Cb / (1 - Cs)) = 1.
    const builder = new ListBuilder()
    const comp = 1 + builder.comp(0, 0, 6, 0, 0, 0, 1, -1, -1)
    const commands = [frame(T), draw(0, 1), copy(T, L(0), 0, 0, 4, 4), frame(T), draw(1, 1, NO_SLOT, 0, NO_SLOT, 6, L(0))]
    const drawn = composeList(list(4, 4, [filled(0, 4, 0xff33_6600), filled(0, 4, 0xffff_ffff, 0, comp)], commands,
      { layers: [4, 4], builder }), [])
    expect(pixel(drawn, 4, 1, 2)).toEqual([0, 255, 255, 255])
  })

  it('clears the target to white and a layer to transparent at their first pass, but not a layer a copy wrote first', () => {
    const builder = new ListBuilder()
    const paint = (offset: number) => IMAGE | builder.imagePaint([0.25, 0, 0, 0.25, -offset / 4, 0], 255, 0)
    const layer0 = paint(0)
    const layer1 = paint(4)
    const instances = [filled(0, 4, 0xff00_00ff), filled(0, 4, 0, layer0), filled(4, 4, 0, layer1)]
    // Layer 0 is framed and never drawn into; layer 1 takes a copy of the target's red, then a pass that draws nothing.
    const drawn = composeList(list(8, 4, instances, [frame(T), draw(0, 1), copy(T, L(1), 0, 0, 4, 4), frame(L(0)), frame(L(1)),
      frame(T), draw(1, 1, L(0)), draw(2, 1, L(1))], { layers: [4, 4, 4, 4], builder }), [])
    expect(pixel(drawn, 8, 1, 1)).toEqual([255, 0, 0, 255])
    expect(pixel(drawn, 8, 5, 1)).toEqual([255, 0, 0, 255])
    // The target alone is white.
    expect(Array.from(composeList(list(2, 2, [], [frame(T)]), []))).toEqual(new Array(16).fill(255))
  })

  it('wraps the texel index on both axes under the repeat filter, nearest and bilinear', () => {
    const texture: Texture = { width: 2, height: 2, data: Uint8Array.of(255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255) }
    const drawn = (uv: Mat6, filter: number) => {
      const builder = new ListBuilder()
      const paint = IMAGE | builder.imagePaint(uv, 255, 0)
      return composeList(list(8, 8, [filled(0, 8, 0, paint), filled(0, 8, 0, paint, 0, 4)], [frame(T), draw(0, 2, 0, filter)],
        { builder }), [[texture]])
    }
    // u = (px + 0.5) / 2 - 1: texel column px mod 2, below 0 and past 1 alike; rows the same.
    const nearest = drawn([0.5, 0, 0, 0.5, -1, -1], Filter.Repeat)
    for (let y = 0; y < 8; y += 1) {
      for (let x = 0; x < 8; x += 1) {
        expect(pixel(nearest, 8, x, y), `${x}, ${y}`).toEqual(Array.from(texture.data.subarray(4 * (2 * (y % 2) + x % 2), 4 * (2 * (y % 2) + x % 2) + 4)))
      }
    }
    // Half a texel off: every pixel is the mean of all four texels, at the edges too, where both neighbours wrap.
    const linear = drawn([0.5, 0, 0, 0.5, -0.75, -0.75], Filter.Linear | Filter.Repeat)
    for (let i = 0; i < 64; i += 1) {
      expect(Array.from(linear.subarray(4 * i, 4 * i + 4)), String(i)).toEqual([128, 128, 128, 255])
    }
  })

  it('evaluates a gradient at each pixel centre, padded at both ends, and leaves an invalid radial region untouched', () => {
    const stops = [{ t: 0.25, rgba: 0xff00_00ff }, { t: 0.75, rgba: 0x80ff_0000 }]
    const builder = new ListBuilder()
    const linear = PaintType.LinearGradient << PAINT_TYPE_SHIFT | builder.gradientPaint([0.125, 0, 0, 0, 0, 0], 255, 0, 0, 1, 0, stops)
    // Equal radii of 1 along y = 6: the rows whose centres lie more than 1 from it are outside the strip.
    const strip = gradientParams('radial', [0, 6], [8, 6], 1, 1, IDENTITY)!
    const radial = PaintType.RadialGradient << PAINT_TYPE_SHIFT
      | builder.gradientPaint(strip.m, 255, strip.kind, strip.param, strip.scale, strip.bias, stops)
    const drawn = composeList(list(8, 8, [filled(0, 8, 0, linear), filled(0, 8, 0, radial, 0, 4)], [frame(T), draw(0, 2)], { builder }), [])
    for (let x = 0; x < 8; x += 1) {
      const c = stopColour(stops, 0.125 * (x + 0.5) + 0.00001)
      expect(pixel(drawn, 8, x, 1), String(x)).toEqual([...[0, 1, 2].map((k) => Math.floor(255 * (c[k]! + 1 - c[3]!) + 0.5)), 255])
    }
    expect(pixel(drawn, 8, 0, 1)).toEqual([255, 0, 0, 255])
    expect(pixel(drawn, 8, 7, 1)).toEqual([127, 127, 255, 255])
    expect(pixel(drawn, 8, 3, 4)).toEqual([255, 255, 255, 255])
    expect(pixel(drawn, 8, 3, 7)).toEqual([255, 255, 255, 255])
    expect(pixel(drawn, 8, 3, 5)).not.toEqual([255, 255, 255, 255])
  })

  /**
   * Meshes into 8 × 8 layers, each drawn onto the target side by side, nearest at a whole-pixel offset; `meshes` are
   * vertex lists of [x, y, rgb] per layer.
   */
  function meshes(layers: [number, number, number][][]): Uint8Array {
    const builder = new ListBuilder()
    const commands: number[][] = []
    const instances: number[][] = []
    for (const [k, vertices] of layers.entries()) {
      const first = builder.vertices(vertices.flatMap(([x, y]) => [x, y]), vertices.flatMap(([, , rgb]) => [rgb >>> 16, (rgb >>> 8) & 0xff,
        rgb & 0xff, 0]), vertices.length)
      commands.push(frame(L(k)), [Op.Mesh, first, vertices.length, 0, 0, 0, 0, 0])
      const paint = IMAGE | builder.imagePaint([1 / 8, 0, 0, 1 / 8, -k, 0], 255, 0)
      instances.push(filled(8 * k, 8, 0, paint), filled(8 * k, 8, 0, paint, 0, 4))
    }
    commands.push(frame(T), ...layers.map((_, k) => draw(2 * k, 2, L(k))))
    return composeList(list(8 * layers.length, 8, instances, commands, { layers: layers.flatMap(() => [8, 8]), builder }), [])
  }

  it('rounds a mesh’s interpolated colour to the nearest level', () => {
    // r runs 0 at x = 0 to 10 at x = 8 along the top edge: 10 · 0.5/8 = 0.625 at the first centre, 1.875 at the second.
    const drawn = meshes([[[0, 0, 0], [8, 0, 0x0a0000], [0, 8, 0]]])
    expect(pixel(drawn, 8, 0, 0)).toEqual([1, 0, 0, 255])
    expect(pixel(drawn, 8, 1, 0)).toEqual([2, 0, 0, 255])
    expect(pixel(drawn, 8, 2, 0)).toEqual([3, 0, 0, 255])
  })

  it('covers each pixel of two triangles that share an edge exactly once, by the top-left rule, the background drawn first', () => {
    const RED = 0xff0000
    const BLUE = 0x0000ff
    const GRAY = 0x808080
    const background: [number, number, number][] = [[0, 0, GRAY], [8, 0, GRAY], [8, 8, GRAY], [0, 0, GRAY], [8, 8, GRAY], [0, 8, GRAY]]
    // A square on whole px whose diagonal passes through the pixel centres (x + 0.5, x + 0.5).
    const a: [number, number, number][] = [[1, 1, RED], [7, 1, RED], [7, 7, RED]]
    const b: [number, number, number][] = [[1, 1, BLUE], [7, 7, BLUE], [1, 7, BLUE]]
    const drawn = meshes([a, b, [...background, ...a, ...b]])
    for (let y = 0; y < 8; y += 1) {
      for (let x = 0; x < 8; x += 1) {
        const red = pixel(drawn, 24, x, y).join() === '255,0,0,255'
        const blue = pixel(drawn, 24, 8 + x, y).join() === '0,0,255,255'
        const inside = x >= 1 && x < 7 && y >= 1 && y < 7
        expect(red !== blue, `${x}, ${y}`).toBe(inside)
        if (!inside) {
          expect(pixel(drawn, 24, x, y)).toEqual([255, 255, 255, 255])
        }
        expect(pixel(drawn, 24, 16 + x, y)).toEqual(inside ? red ? [255, 0, 0, 255] : [0, 0, 255, 255] : [128, 128, 128, 255])
      }
    }
    // The diagonal is the red triangle's left edge, which owns its centres.
    for (let x = 1; x < 7; x += 1) {
      expect(pixel(drawn, 24, 16 + x, x), String(x)).toEqual([255, 0, 0, 255])
    }
    // A shared horizontal edge on the centres' row y = 4.5: each centre on it belongs to one triangle.
    const top: [number, number, number][] = [[4, 1, RED], [8, 4.5, RED], [0, 4.5, RED]]
    const bottom: [number, number, number][] = [[0, 4.5, BLUE], [8, 4.5, BLUE], [4, 8, BLUE]]
    const halves = meshes([top, bottom])
    for (let x = 1; x < 7; x += 1) {
      const red = pixel(halves, 16, x, 4).join() === '255,0,0,255'
      const blue = pixel(halves, 16, 8 + x, 4).join() === '0,0,255,255'
      expect(red !== blue, String(x)).toBe(true)
      // It is the blue triangle's top edge.
      expect(blue, String(x)).toBe(true)
    }
  })
})
