import { describe, expect, it } from 'vitest'
import { dataRows, div255, ListBuilder, premulRgba8 } from './encode.ts'
import {
  DATA_ROW_BYTES, DATA_TEXTURE_WIDTH, INSTANCE_WORDS, MAX_DATA_ROWS, MESH_WORDS, PAINT_TYPE_SHIFT, PaintType,
} from './protocol.ts'
import { SENTINEL_X, Strips } from './strips.ts'

/** Strips from [x, y, tiles, fillGap] in order, each tile's 16 bytes counting up from `firstByte`, then the sentinel. */
function stripsOf(entries: [number, number, number, boolean][], firstByte = 1): Strips {
  const strips = new Strips()
  let byte = firstByte
  for (const [x, y, tiles, fillGap] of entries) {
    strips.push(x, y, strips.alphaCount, fillGap)
    const at = strips.reserveAlphas(16 * tiles)
    for (let i = 0; i < 16 * tiles; i += 1) {
      strips.alphas[at + i] = byte++ & 0xff
    }
  }
  strips.push(SENTINEL_X, entries.at(-1)![1], strips.alphaCount, false)
  return strips
}

function instancesOf(words: Uint32Array): number[][] {
  const out: number[][] = []
  for (let i = 0; i < words.length; i += INSTANCE_WORDS) {
    out.push(Array.from(words.subarray(i, i + INSTANCE_WORDS)))
  }
  return out
}

const NONE = new Uint32Array(0)

describe('the draw list builder', () => {
  it('makes one instance per alpha segment and per filled gap, writes the comp, and returns the range and its box', () => {
    // A strip of 2 tiles at x 8, then a filled gap to a strip of 1 tile at x 24, in the row at y 4.
    const strips = stripsOf([[8, 4, 2, false], [24, 4, 1, true]])
    const builder = new ListBuilder()
    expect(builder.strips(strips, 0, strips.count, 0x1122_3344, 0, 17, 64, 16)).toEqual({ first: 0, count: 3, box: [8, 4, 28, 8] })
    // A second call continues the instances: its range starts where the first ended.
    expect(builder.strips(strips, 0, 2, 0x55, 0, 0, 64, 16)).toEqual({ first: 3, count: 2, box: [8, 4, 24, 8] })
    expect(builder.strips(new Strips(), 0, 0, 0, 0, 0, 64, 16)).toBeNull()
    expect(instancesOf(builder.finish(NONE, NONE, 64, 16).instances)).toEqual([
      [8 | 4 << 16, 8 | 8 << 16, 0, 0x1122_3344, 0, 17],
      [16 | 4 << 16, 8, 0, 0x1122_3344, 0, 17],
      [24 | 4 << 16, 4 | 4 << 16, 8, 0x1122_3344, 0, 17],
      [8 | 4 << 16, 8 | 8 << 16, 12, 0x55, 0, 0],
      [16 | 4 << 16, 8, 0, 0x55, 0, 0],
    ])
  })

  it('clips each call to the frame size it is given, not to one size of its own', () => {
    const strips = stripsOf([[8, 4, 2, false], [24, 4, 1, true], [0, 16, 1, false]])
    const builder = new ListBuilder()
    // 18 px wide: 5 tile columns, the last one in part; 3 tile rows, so the row at y 16 is outside. The box stops at the frame.
    expect(builder.strips(strips, 0, strips.count, 0x1122_3344, 0, 0, 18, 12)!.box).toEqual([8, 4, 18, 8])
    // A 64 × 32 frame next: everything is inside it.
    expect(builder.strips(strips, 0, strips.count, 0x1122_3344, 0, 0, 64, 32)!.count).toBe(4)
    expect(instancesOf(builder.finish(NONE, NONE, 64, 32).instances).map((instance) => instance[0])).toEqual([
      8 | 4 << 16, 16 | 4 << 16, 8 | 4 << 16, 16 | 4 << 16, 24 | 4 << 16, 0 | 16 << 16,
    ])
  })

  it('boxes the px a run covers at all, not its tiles, and adds nothing for a run that covers none', () => {
    // Two tiles at x 8 in the row at y 4, covered only at px columns 10 to 13, rows 5 and 6.
    const strips = stripsOf([[8, 4, 2, false]])
    strips.alphas.fill(0, 0, 32)
    for (const column of [2, 3, 4, 5]) {
      strips.alphas[4 * column + 1] = 200
      strips.alphas[4 * column + 2] = 1
    }
    const builder = new ListBuilder()
    expect(builder.strips(strips, 0, strips.count, 0x55, 0, 0, 64, 16)).toEqual({ first: 0, count: 1, box: [10, 5, 14, 7] })
    // A filled gap is covered whole, to the frame's edge and no further.
    const gap = stripsOf([[8, 4, 1, false], [40, 4, 1, true]])
    gap.alphas.fill(0, 0, 32)
    expect(builder.strips(gap, 0, gap.count, 0x55, 0, 0, 30, 6)!.box).toEqual([12, 4, 30, 6])
    // No coverage at all: no instance and no alpha byte is kept.
    strips.alphas.fill(0, 0, 32)
    expect(builder.strips(strips, 0, strips.count, 0x55, 0, 0, 64, 16)).toBeNull()
    const list = builder.finish(NONE, NONE, 64, 16)
    expect(list.instances.length).toBe(3 * INSTANCE_WORDS)
  })

  it('gives an image and a mask paint each instance’s own position, a gradient 0 and a solid its colour', () => {
    const strips = stripsOf([[8, 4, 2, false], [24, 4, 1, true]])
    const payloads = (type: number) => {
      const builder = new ListBuilder()
      builder.strips(strips, 0, strips.count, 0x1122_3344, type << PAINT_TYPE_SHIFT | 6, 0, 64, 16)
      return instancesOf(builder.finish(NONE, NONE, 64, 16).instances).map((instance) => instance[3])
    }
    expect(payloads(PaintType.Image)).toEqual([8 | 4 << 16, 16 | 4 << 16, 24 | 4 << 16])
    expect(payloads(PaintType.Mask)).toEqual([8 | 4 << 16, 16 | 4 << 16, 24 | 4 << 16])
    expect(payloads(PaintType.LinearGradient)).toEqual([0, 0, 0])
    expect(payloads(PaintType.RadialGradient)).toEqual([0, 0, 0])
    expect(payloads(PaintType.Solid)).toEqual([0x1122_3344, 0x1122_3344, 0x1122_3344])
  })

  it('copies the coverage bytes so that the shader’s addressing finds each again', () => {
    const tiles = [3, 2, 2000, 2000, 200]
    const strips = stripsOf([[0, 0, 3, false], [20, 0, 2, false], [8, 8, 2000, false], [0, 12, 2000, false], [0, 16, 200, false]], 7)
    const builder = new ListBuilder()
    // The first strip alone first, so that the second copy of its bytes lands at other columns than its source.
    builder.strips(strips, 0, 2, 0, 0, 0, 8192, 20)
    builder.strips(strips, 0, strips.count, 0, 0, 0, 8192, 20)
    const { instances, alphas } = builder.finish(NONE, NONE, 8192, 20)
    // Over 4096 tiles of bytes: the second texture row is in use.
    expect(alphas.length).toBe(2 * DATA_ROW_BYTES)
    const texels = new Uint32Array(alphas.buffer)
    const source = tiles.map((_, i) => 16 * tiles.slice(0, i).reduce((sum, n) => sum + n, 0))
    for (const [n, strip] of [0, 0, 1, 2, 3, 4].entries()) {
      const column = instances[INSTANCE_WORDS * n + 2]!
      const dense = instances[INSTANCE_WORDS * n + 1]! >>> 16
      expect(dense).toBe(4 * tiles[strip]!)
      for (let c = 0; c < dense; c += 1) {
        for (let y = 0; y < 4; y += 1) {
          // The shader: texel (col + c) >> 2 at (texel & 4095, texel >> 12), channel (col + c) & 3, byte y.
          const index = column + c
          const texel = index >> 2
          const word = texels[4 * ((texel >> 12) * DATA_TEXTURE_WIDTH + (texel & 4095)) + (index & 3)]!
          expect((word >>> (8 * y)) & 0xff).toBe(strips.alphas[source[strip]! + 4 * c + y])
        }
      }
    }
  })

  it('lays out an image paint as two texels: the UV map’s f32 bits, then e, f, z and the level', () => {
    const builder = new ListBuilder()
    expect(builder.imagePaint([0.5, -0.25, 1 / 3, 2, -7.125, 0.1], 0x8040_20ff, 0)).toBe(0)
    expect(builder.imagePaint([1, 0, 0, 1, 0, 0], 200, 3)).toBe(2)
    const { paints } = builder.finish(NONE, NONE, 8, 8)
    const floats = new Float32Array(paints.buffer)
    expect(Array.from(floats.subarray(0, 6))).toEqual([0.5, -0.25, Math.fround(1 / 3), 2, -7.125, Math.fround(0.1)])
    expect(paints[6]).toBe(0x8040_20ff)
    expect(floats[7]).toBe(0)
    expect(paints[14]).toBe(200)
    expect(floats[15]).toBe(3)
  })

  it('lays out a gradient as four texels and its stops: offsets as f32 bits, colours r low, the count in texel 3', () => {
    const builder = new ListBuilder()
    builder.imagePaint([1, 0, 0, 1, 0, 0], 255, 0)
    const stops = [{ t: 0, rgba: 0xff00_00ff }, { t: 0.1, rgba: 0 }, { t: 1, rgba: 0xff33_2211 }]
    expect(builder.gradientPaint([0.25, 0.5, -1 / 3, 2, 10, -20], 128, 3 | 4, 0.7, -1, 0.3, stops)).toBe(2)
    // Two stops a texel: three stops take two texels, so the next record starts at 2 + 4 + 2.
    expect(builder.imagePaint([1, 0, 0, 1, 0, 0], 255, 0)).toBe(8)
    const { paints } = builder.finish(NONE, NONE, 8, 8)
    const floats = new Float32Array(paints.buffer)
    const at = 4 * 2
    expect(Array.from(floats.subarray(at, at + 6))).toEqual([0.25, 0.5, Math.fround(-1 / 3), 2, 10, -20])
    expect([paints[at + 6], paints[at + 7], paints[at + 8]]).toEqual([128, 6, 3 | 4])
    expect(Array.from(floats.subarray(at + 9, at + 12))).toEqual([Math.fround(0.7), -1, Math.fround(0.3)])
    expect(Array.from(paints.subarray(at + 12, at + 16))).toEqual([3, 0, 0, 0])
    expect([floats[24], paints[25], floats[26], paints[27], floats[28], paints[29]])
      .toEqual([0, 0xff00_00ff, Math.fround(0.1), 0, 1, 0xff33_2211])
    expect([paints[30], paints[31]]).toEqual([0, 0])
  })

  it('writes a transfer table as 64 texels, word i = R[i] | G[i] << 8 | B[i] << 16 | A[i] << 24, once per id', () => {
    // Two entries of scene.transfers: 1024 bytes each, R, G, B and A maps of 256.
    const transfers = new Uint8Array(2048)
    for (let i = 0; i < 256; i += 1) {
      transfers[1024 + i] = 255 - i
      transfers[1024 + 256 + i] = i >> 1
      transfers[1024 + 512 + i] = (3 * i) & 0xff
      transfers[1024 + 768 + i] = i
    }
    const builder = new ListBuilder()
    builder.imagePaint([1, 0, 0, 1, 0, 0], 255, 0)
    expect(builder.table(transfers, 1)).toBe(2)
    expect(builder.table(transfers, 0)).toBe(66)
    // The same id again is the same table, with nothing appended.
    expect(builder.table(transfers, 1)).toBe(2)
    expect(builder.imagePaint([1, 0, 0, 1, 0, 0], 255, 0)).toBe(130)
    const { paints } = builder.finish(NONE, NONE, 8, 8)
    for (const i of [0, 1, 100, 255]) {
      expect(paints[8 + i]).toBe(((255 - i) | (i >> 1) << 8 | ((3 * i) & 0xff) << 16 | i << 24) >>> 0)
      expect(paints[4 * 66 + i]).toBe(0)
    }
  })

  it('writes a comp pair: kind | oob << 8 | mode << 16, BC with r low, the origin and scale as f32, the tables plus one', () => {
    const builder = new ListBuilder()
    expect(builder.comp(2 | 4, 200, 9, 0x33_66e6, 10.5, -3.25, 0.5, 7, -1)).toBe(0)
    expect(builder.comp(1, 0, 0, 0, 0, 0, 1, -1, 130)).toBe(2)
    const { paints } = builder.finish(NONE, NONE, 8, 8)
    const floats = new Float32Array(paints.buffer)
    expect(paints[0]).toBe(6 | 200 << 8 | 9 << 16)
    // BC [0.2 0.4 0.9] as 0x3366e6: r 0x33 in the low byte, a 255 in the high one.
    expect(paints[1]).toBe(0xffe6_6633)
    expect([floats[2], floats[3], floats[4]]).toEqual([10.5, -3.25, 0.5])
    expect([paints[5], paints[6], paints[7]]).toEqual([8, 0, 0])
    expect([paints[13], paints[14], paints[15]]).toEqual([0, 131, 0])
  })

  it('writes mesh vertices as f32 x and y and rgba8 with a = 255, and returns the first index', () => {
    const builder = new ListBuilder()
    expect(builder.vertices([1.5, -2.25, 3 / 256, 4], [10, 20, 30, 0, 200, 100, 50, 7], 2)).toBe(0)
    expect(builder.vertices(new Float64Array([0.1, 0.2]), new Uint8Array([1, 2, 3, 4]), 1)).toBe(2)
    const { mesh } = builder.finish(NONE, NONE, 8, 8)
    expect(mesh.length).toBe(3 * MESH_WORDS)
    const floats = new Float32Array(mesh.buffer)
    expect([floats[0], floats[1], mesh[2]]).toEqual([1.5, -2.25, 0xff1e_140a])
    expect([floats[3], floats[4], mesh[5]]).toEqual([3 / 256, 4, 0xff32_64c8])
    expect([floats[6], floats[7], mesh[8]]).toEqual([Math.fround(0.1), Math.fround(0.2), 0xff03_0201])
  })

  it('pads both data textures to whole rows, at least one, and passes the stream’s arrays and the size through', () => {
    const builder = new ListBuilder()
    const commands = Uint32Array.of(1, 0xffff_ffff, 0, 0, 0, 0, 0, 0)
    const layers = Uint32Array.of(3, 4)
    const first = builder.finish(commands, layers, 8, 9)
    expect(first.alphas.length).toBe(DATA_ROW_BYTES)
    expect(first.paints.length).toBe(4 * DATA_TEXTURE_WIDTH)
    expect(first.instances.length).toBe(0)
    expect(first.mesh.length).toBe(0)
    expect([first.width, first.height]).toEqual([8, 9])
    expect(first.commands).toBe(commands)
    expect(first.layers).toBe(layers)
    builder.strips(stripsOf([[0, 0, 1, false]]), 0, 2, 0, 0, 0, 8, 8)
    const second = builder.finish(NONE, NONE, 8, 8)
    expect(second.instances.length).toBe(INSTANCE_WORDS)
    expect(second.alphas.length).toBe(DATA_ROW_BYTES)
    const buffers = new Set([first, second].flatMap((list) => [list.instances, list.alphas, list.paints, list.mesh]
      .map((array) => array.buffer)))
    expect(buffers.size).toBe(8)
  })

  it('sizes the paint texture from its bytes, 16 a texel, once the paints pass one row', () => {
    // 70 tables of 64 texels are 4,480 texels: two rows of 4,096.
    const transfers = new Uint8Array(70 * 1024)
    transfers[69 * 1024 + 255] = 7
    const builder = new ListBuilder()
    let last = 0
    for (let id = 0; id < 70; id += 1) {
      last = builder.table(transfers, id)
    }
    expect(last).toBe(69 * 64)
    const { paints } = builder.finish(NONE, NONE, 8, 8)
    expect(paints.length).toBe(2 * 4 * DATA_TEXTURE_WIDTH)
    expect(paints[4 * last + 255]).toBe(7)
  })

  it(`sizes data textures in whole rows and refuses more than ${MAX_DATA_ROWS}`, () => {
    // `finish` sizes both data textures by this rule; reaching the limit through it would take 256 MiB of coverage.
    expect(dataRows(0)).toBe(1)
    expect(dataRows(DATA_ROW_BYTES)).toBe(1)
    expect(dataRows(DATA_ROW_BYTES + 1)).toBe(2)
    expect(dataRows(MAX_DATA_ROWS * DATA_ROW_BYTES)).toBe(MAX_DATA_ROWS)
    expect(() => dataRows(MAX_DATA_ROWS * DATA_ROW_BYTES + 1)).toThrow(/texture rows/)
  })
})

describe('the colour helpers', () => {
  it('premultiply with r in the low byte', () => {
    // r g b a = 0, 0, 128, 128.
    expect(premulRgba8(0x00_00ff, 0.5)).toBe(0x8080_0000)
    expect(premulRgba8(0xff_8040, 1)).toBe(0xff40_80ff)
    expect(premulRgba8(0x12_3456, 0)).toBe(0)
  })

  it('divide by 255 with exact rounding over 0..65025', () => {
    for (let x = 0; x <= 65_025; x += 1) {
      if (div255(x) !== Math.round(x / 255)) {
        expect(div255(x), String(x)).toBe(Math.round(x / 255))
      }
    }
  })
})
