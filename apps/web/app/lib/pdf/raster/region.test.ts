import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { adaptPage, type PageInput } from '../scene/adapter.ts'
import { decodeFixture, fixtureInput } from '../scene/fixture.ts'
import type { Mat6 } from '../scene/matrix.ts'
import { OPS } from '../scene/ops.ts'
import { Flag, type PageScene } from '../scene/scene.ts'
import { composeList, mipChain, patternTexture, type Texture } from './compose.ts'
import { premulRgba8 } from './encode.ts'
import { Filter, INSTANCE_WORDS, NotDrawn, PAINT_TEXEL_MASK } from './protocol.ts'
import { runRegion } from './region.ts'
import { textureSize } from './sampling.ts'

const FIXTURES = join(import.meta.dirname, '../scene/fixtures')
const STORED = JSON.parse(readFileSync(join(import.meta.dirname, 'fixtures/hashes.json'), 'utf8')) as Record<string, string>

interface Page { name: string; scene: PageScene; ocVisible: Uint8Array; inlineSizes: Uint32Array; textures: Texture[][] }

const PAGES: Page[] = readdirSync(FIXTURES).filter((entry) => entry.endsWith('.oplist.json')).sort().map((entry) => {
  const fixture = decodeFixture(readFileSync(join(FIXTURES, entry), 'utf8'))
  const { scene, side } = adaptPage(fixtureInput(fixture)).finish()
  const inline = side.inline as { width: number; height: number }[]
  // The pattern pixels of `pnpm raster:hashes`, so the pictures here are the ones it hashes.
  const textures = [...scene.images, ...inline].map((size, slot) => {
    const { width, height } = textureSize(size.width, size.height)
    return mipChain(patternTexture(width, height, slot))
  })
  return { name: `${fixture.document}.p${fixture.page}`, scene, ocVisible: Uint8Array.from(fixture.ocVisible, Number),
    inlineSizes: Uint32Array.from(inline.flatMap(({ width, height }) => [width, height])), textures }
})

function fixturePage(name: string): Page {
  return PAGES.find((p) => p.name === name)!
}

/** The page at scale 2 into a width x height target whose top left is page px (x0, y0) at that scale. */
function picture(p: Page, x0 = 0, y0 = 0, width = Math.ceil(p.scene.view.width * 2), height = Math.ceil(p.scene.view.height * 2),
  scene = p.scene, ocVisible = p.ocVisible) {
  const result = runRegion(scene, ocVisible, p.inlineSizes, { width, height, transform: [2, 0, 0, 2, -x0, -y0], dpr: 2 })
  return { ...result, pixels: composeList(result.list, p.textures), width, height }
}

function rgb(pixels: Uint8Array, width: number, x: number, y: number): number[] {
  return Array.from(pixels.subarray(4 * (y * width + x), 4 * (y * width + x) + 3))
}

const WHITE = [255, 255, 255]

/** A 100 x 100 page whose viewport flips y, as pdf.js's does. */
function synthetic(ops: [number, unknown][], images: Record<string, [number, number]> = {}): PageScene {
  const input: PageInput = {
    page: 0,
    stamp: 'stamp',
    view: { width: 100, height: 100, transform: [1, 0, 0, -1, 0, 100] },
    fnArray: ops.map(([fn]) => fn),
    argsArray: ops.map(([, args]) => args),
    font: () => null,
    glyphBounds: () => [0, 0, 0.5, 0.7],
    image: (id) => images[id] ? { width: images[id][0], height: images[id][1], interpolate: false } : null,
    shading: () => null,
  }
  return adaptPage(input).finish().scene
}

function fillRect(x0: number, y0: number, x1: number, y1: number): [number, unknown] {
  const buffer = new Float32Array([0, x0, y0, 1, x1, y0, 1, x1, y1, 1, x0, y1, 4])
  return [OPS.constructPath, [OPS.fill, [buffer], new Float32Array([x0, y0, x1, y1])]]
}

function image(cm: Mat6): [number, unknown][] {
  return [[OPS.save, null], [OPS.transform, cm], [OPS.paintImageXObject, ['img', 0, 0]], [OPS.restore, null]]
}

function group(ops: [number, unknown][]): [number, unknown][] {
  const g = { matrix: null, bbox: null, smask: null, isolated: false, knockout: false, needsIsolation: false }
  return [[OPS.beginGroup, [g]], ...ops, [OPS.endGroup, [g]]]
}

const HALF = [OPS.setGState, [[['ca', 0.5]]]] as [number, unknown]

function draw(scene: PageScene, width: number, height: number, transform: Mat6 = [1, 0, 0, 1, 0, 0], dpr = 1) {
  return runRegion(scene, new Uint8Array(0), new Uint32Array(0), { width, height, transform, dpr })
}

/** Every instance's payload word, in paint order. */
function payloads(instances: Uint32Array): number[] {
  return Array.from({ length: instances.length / INSTANCE_WORDS }, (_, n) => instances[INSTANCE_WORDS * n + 3]!)
}

describe('runRegion on the stored fixture pages', () => {
  it('draws each page whole and as four quadrant targets with the same pixels', () => {
    for (const p of PAGES) {
      const whole = picture(p)
      // Splits on the 4 px tile grid, so each quadrant's strips are cut where the whole page's are.
      const sx = 4 * Math.floor(whole.width / 8)
      const sy = 4 * Math.floor(whole.height / 8)
      for (const [x0, y0, w, h] of [[0, 0, sx, sy], [sx, 0, whole.width - sx, sy], [0, sy, sx, whole.height - sy],
        [sx, sy, whole.width - sx, whole.height - sy]] as const) {
        const part = picture(p, x0, y0, w, h)
        let differing = 0
        for (let y = 0; y < h; y += 1) {
          for (let x = 0; x < w; x += 1) {
            for (let channel = 0; channel < 4; channel += 1) {
              if (part.pixels[4 * (y * w + x) + channel] !== whole.pixels[4 * ((y0 + y) * whole.width + x0 + x) + channel]) {
                differing += 1
              }
            }
          }
        }
        expect(differing, `${p.name} quadrant at ${x0}, ${y0}`).toBe(0)
      }
    }
  })

  it('records what it does not draw, per page', () => {
    const { Text, Shading, Tiling, Blend, SoftMask, TextClip, GroupLayer } = NotDrawn
    const texts = (rows: number[]) => rows.flatMap((row) => [row, Text])
    const expected: Record<string, number[]> = {
      'groups.p0': [0, GroupLayer, 4, GroupLayer],
      'groups.p1': [2, Blend],
      'groups.p2': [4, SoftMask, 8, SoftMask, 13, SoftMask],
      'shadings.p0': [0, Shading, 1, Shading],
      'shadings.p1': [0, Shading, 1, Shading],
      'shadings.p2': [0, Shading, 1, Shading],
      'shadings.p3': [0, Tiling, 1, Tiling],
      'shadings.p4': [1, Shading, 2, Tiling],
      'structure.p1': [6, Text],
      'text.p0': texts([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]),
      // Row 3 is invisible text and row 10 clip-only text: neither is recorded. The fills under the text clips of
      // modes 4-7 are TextClip, not Text.
      'text.p1': [...texts([0, 1, 2, 4]), 5, TextClip, 6, Text, 7, TextClip, 8, Text, 9, TextClip, 11, TextClip],
      'text.p2': texts([0, 1, 2, 3]),
    }
    for (const p of PAGES) {
      expect(Array.from(picture(p).notDrawn), p.name).toEqual(expected[p.name] ?? [])
    }
  })

  it('draws nothing for hidden optional content, inactive rows and a soft mask’s content', () => {
    const p = fixturePage('structure.p1')
    // Optional content 0 is shown, 1 and 2 hidden; each holds one filled square.
    const shown = picture(p, 0, 0, undefined, undefined, p.scene, Uint8Array.of(1, 1, 1))
    const page = picture(p)
    for (const [x, y] of [[350, 130], [350, 350]] as const) {
      expect(rgb(shown.pixels, shown.width, x, y)).not.toEqual(WHITE)
      expect(rgb(page.pixels, page.width, x, y)).toEqual(WHITE)
    }
    expect(rgb(page.pixels, page.width, 130, 130)).not.toEqual(WHITE)

    // The container of the first square, and the path at (20, 170)-(70, 220), made inactive.
    expect(rgb(page.pixels, page.width, 90, 390)).not.toEqual(WHITE)
    const flags = p.scene.obj.flags.slice()
    flags[0]! &= ~Flag.Active
    flags[7]! &= ~Flag.Active
    const inactive = picture(p, 0, 0, undefined, undefined, { ...p.scene, obj: { ...p.scene.obj, flags } })
    expect(rgb(inactive.pixels, inactive.width, 130, 130)).toEqual(WHITE)
    expect(rgb(inactive.pixels, inactive.width, 90, 390)).toEqual(WHITE)
    expect(rgb(inactive.pixels, inactive.width, 350, 130)).toEqual(WHITE)

    // Every row inactive: nothing at all.
    const none = picture(p, 0, 0, undefined, undefined, { ...p.scene, obj: { ...p.scene.obj, flags: flags.map((f) => f & ~Flag.Active) } })
    expect(none.list.instances.length).toBe(0)

    // groups p2 is soft masks only: their content never reaches the page.
    const masks = picture(fixturePage('groups.p2'))
    expect(masks.list.instances.length).toBe(0)
    expect(masks.pixels.every((value) => value === 255)).toBe(true)
  })

  it('fits a /Rotate 90 page to its own view', () => {
    const p = fixturePage('paths.p3')
    const { pixels, width, height } = picture(p)
    expect([width, height]).toEqual([320, 480])
    // The rows' boxes at scale 2, widened by the cull margin and a stroke's antialiasing.
    const { bbox } = p.scene.obj
    const limits = [Infinity, Infinity, -Infinity, -Infinity]
    for (let row = 0; row < p.scene.treeEnd; row += 1) {
      limits[0] = Math.min(limits[0]!, 2 * bbox[4 * row]! - 2)
      limits[1] = Math.min(limits[1]!, 2 * bbox[4 * row + 1]! - 2)
      limits[2] = Math.max(limits[2]!, 2 * bbox[4 * row + 2]! + 2)
      limits[3] = Math.max(limits[3]!, 2 * bbox[4 * row + 3]! + 2)
    }
    const ink = [Infinity, Infinity, -Infinity, -Infinity]
    for (let y = 0; y < height; y += 1) {
      for (let x = 0; x < width; x += 1) {
        if (rgb(pixels, width, x, y).some((value) => value !== 255)) {
          ink[0] = Math.min(ink[0]!, x)
          ink[1] = Math.min(ink[1]!, y)
          ink[2] = Math.max(ink[2]!, x + 1)
          ink[3] = Math.max(ink[3]!, y + 1)
        }
      }
    }
    expect(ink[0]).toBeGreaterThanOrEqual(limits[0]!)
    expect(ink[1]).toBeGreaterThanOrEqual(limits[1]!)
    expect(ink[2]).toBeLessThanOrEqual(limits[2]!)
    expect(ink[3]).toBeLessThanOrEqual(limits[3]!)
    // Ink below 320 px, which the unrotated page (240 x 160 at scale 2: 480 x 320) has no room for.
    expect(ink[3]).toBeGreaterThan(320)
  })

  it('matches the stored picture hashes', () => {
    expect(Object.keys(STORED).sort()).toEqual(PAGES.map((p) => p.name))
    for (const p of PAGES) {
      const hash = createHash('sha256').update(picture(p).pixels).digest('hex')
      expect(hash, `${p.name} changed: if that is meant, run pnpm raster:hashes`).toBe(STORED[p.name])
    }
  })
})

describe('runRegion groups', () => {
  it('draws a translucent group holding one paint as that paint at the product of the alphas', () => {
    const one = draw(synthetic([HALF, ...group([fillRect(10, 10, 30, 30)])]), 100, 100)
    expect(one.notDrawn.length).toBe(0)
    expect(new Set(payloads(one.list.instances))).toEqual(new Set([premulRgba8(0, 0.5)]))

    const nested = draw(synthetic([HALF, ...group([HALF, ...group([fillRect(10, 10, 30, 30)])])]), 100, 100)
    expect(nested.notDrawn.length).toBe(0)
    expect(new Set(payloads(nested.list.instances))).toEqual(new Set([premulRgba8(0, 0.25)]))

    // What follows the group is back at its own alpha.
    const after = draw(synthetic([HALF, ...group([fillRect(10, 10, 30, 30)]), [OPS.setGState, [[['ca', 1]]]],
      fillRect(50, 50, 70, 70)]), 100, 100)
    expect(new Set(payloads(after.list.instances))).toEqual(new Set([premulRgba8(0, 0.5), premulRgba8(0, 1)]))

    // Three alphas of 0.01 divided back out of their product leave 1 - 2^-52, which takes a fill at 0.5 (127.5 of
    // 255) down to 127: the product is restored, never divided.
    const faint = [OPS.setGState, [[['ca', 0.01]]]] as [number, unknown]
    const deep = draw(synthetic([faint, ...group([faint, ...group([faint, ...group([fillRect(10, 10, 30, 30)])])]), HALF,
      fillRect(50, 50, 70, 70)]), 100, 100)
    expect(payloads(deep.list.instances).at(-1)).toBe(premulRgba8(0, 0.5))
  })

  it('records a translucent group holding two paints as a layer and draws none of it', () => {
    const two = draw(synthetic([HALF, ...group([fillRect(10, 10, 30, 30), fillRect(20, 20, 40, 40)])]), 100, 100)
    expect(Array.from(two.notDrawn)).toEqual([0, NotDrawn.GroupLayer])
    expect(two.list.instances.length).toBe(0)
  })
})

describe('runRegion strokes', () => {
  it('divides the dashes by the larger of two stroke scales, as rescaleAndStroke does', () => {
    // A dashed hairline along x under scale(1, 4): the scales are 1 across and 1/4 down, so [5] stays 5 device px,
    // on from x 10 to 15, off to 20, on to 25. Device y 60.5, so row 60 is the line.
    const line = new Float32Array([0, 10, 9.875, 1, 90, 9.875])
    const scene = synthetic([[OPS.transform, [1, 0, 0, 4, 0, 0]], [OPS.setLineWidth, [0]], [OPS.setDash, [[5], 0]],
      [OPS.constructPath, [OPS.stroke, [line], new Float32Array([10, 9.875, 90, 9.875])]]])
    const pixels = composeList(draw(scene, 100, 100).list, [])
    expect([12, 17, 22].map((x) => rgb(pixels, 100, x, 60))).toEqual([[0, 0, 0], WHITE, [0, 0, 0]])
  })
})

describe('runRegion images', () => {
  const BLACK: Texture[] = [{ width: 10, height: 10, data: Uint8Array.from({ length: 400 }, (_, i) => (i % 4 === 3 ? 255 : 0)) }]

  it('draws an axis-aligned image into the rounded whole px rectangle, as drawImageAtIntegerCoords does', () => {
    // Device x 10.6..30.9 and y 49.3..69.6: rounded, columns 11-30 and rows 49-69.
    const result = draw(synthetic(image([20.3, 0, 0, 20.3, 10.6, 30.4]), { img: [10, 10] }), 100, 100)
    const pixels = composeList(result.list, [BLACK])
    for (const [x, y] of [[11, 49], [30, 69], [11, 69], [30, 49]] as const) {
      expect(rgb(pixels, 100, x, y), `${x}, ${y}`).toEqual([0, 0, 0])
    }
    for (const [x, y] of [[10, 60], [31, 60], [20, 48], [20, 70]] as const) {
      expect(rgb(pixels, 100, x, y), `${x}, ${y}`).toEqual(WHITE)
    }
  })

  it('draws a quarter-turned image into whole px with its axes swapped', () => {
    const texture: Texture[] = [{ width: 2, height: 1, data: Uint8Array.of(255, 0, 0, 255, 0, 0, 255, 255) }]
    // Device x 40.1..60.4 and y 69.3..89.6; the image's x runs up the page, so its first column is at the bottom.
    const result = draw(synthetic(image([0, 20.3, -20.3, 0, 60.4, 10.4]), { img: [2, 1] }), 100, 100)
    const pixels = composeList(result.list, [texture])
    expect(rgb(pixels, 100, 50, 85)).toEqual([255, 0, 0])
    expect(rgb(pixels, 100, 50, 75)).toEqual([0, 0, 255])
    expect(rgb(pixels, 100, 40, 85)).toEqual([255, 0, 0])
    for (const [x, y] of [[39, 80], [60, 80], [50, 68], [50, 90]] as const) {
      expect(rgb(pixels, 100, x, y), `${x}, ${y}`).toEqual(WHITE)
    }
  })

  it('draws an image thinner than a device px one px wide or high, as drawImageAtIntegerCoords does', () => {
    /** The columns of row y, or the rows of column x, that the image inks. */
    const inked = (cm: Mat6, along: 'row' | 'column', at: number) => {
      const pixels = composeList(draw(synthetic(image(cm), { img: [10, 10] }), 100, 100).list, [BLACK])
      return Array.from({ length: 100 }, (_, k) => k)
        .filter((k) => rgb(pixels, 100, along === 'row' ? k : at, along === 'row' ? at : k)[0] === 0)
    }
    // 0.3 px across, then 0.3 px down: device x 10.1..10.4, and device y 69.6..69.9.
    expect(inked([0.3, 0, 0, 20, 10.1, 30.4], 'row', 60)).toEqual([10])
    expect(inked([20, 0, 0, 0.3, 10.6, 30.1], 'column', 20)).toHaveLength(1)
    // Quarter-turned, each way: device y 89.6..89.9, and device x 60.1..60.4.
    expect(inked([0, 0.3, -20, 0, 60.4, 10.1], 'column', 50)).toHaveLength(1)
    expect(inked([0, 20, -0.3, 0, 60.4, 10.4], 'row', 80)).toEqual([60])
  })

  it('gives an image its opacity rounded to a byte', () => {
    const { list } = draw(synthetic([HALF, ...image([20, 0, 0, 20, 10, 30])], { img: [10, 10] }), 100, 100)
    const texel = list.instances[4]! & PAINT_TEXEL_MASK
    // 0.5 · 255 = 127.5. The second texel holds e, f, the opacity as a whole number, then the level.
    expect(list.paints[4 * texel + 6]).toBe(128)
  })

  it('places a mask at its f32 device corner, as _createMaskCanvas does', () => {
    // Device x 10.4999999..30.4999999: as f32, 10.5 and 30.5, so the mask's canvas sits at round(10.5) = 11, where
    // the double corner would round to 10.
    const mask: [number, unknown][] = [[OPS.save, null], [OPS.transform, [20, 0, 0, 20, 10.4999999, 30.4]],
      [OPS.paintImageMaskXObject, [{ data: 'img', width: 10, height: 10 }]], [OPS.restore, null]]
    const pixels = composeList(draw(synthetic(mask, { img: [10, 10] }), 100, 100).list, [BLACK])
    expect([10, 11, 30, 31].map((x) => rgb(pixels, 100, x, 60))).toEqual([WHITE, [0, 0, 0], [0, 0, 0], WHITE])
  })

  it('smooths by devicePixelRatio, not by the target’s scale', () => {
    const scene = synthetic(image([100, 0, 0, 100, 0, 0]), { img: [100, 100] })
    // Two device px per image px: within 2 · 96 / 72, beyond 1 · 96 / 72.
    expect(draw(scene, 200, 200, [2, 0, 0, 2, 0, 0], 2).list.runs[3]).toBe(Filter.Linear)
    expect(draw(scene, 200, 200, [2, 0, 0, 2, 0, 0], 1).list.runs[3]).toBe(Filter.Nearest)
  })

  it('samples the mip level of the less minified axis', () => {
    const lod = (width: number, height: number, cm: Mat6) => {
      const { list } = draw(synthetic(image(cm), { img: [width, height] }), 100, 100)
      const texel = list.instances[4]! & PAINT_TEXEL_MASK
      return new Float32Array(list.paints.buffer, list.paints.byteOffset, list.paints.length)[4 * texel + 7]
    }
    // Ten times minified across and not at all down: level 0, not the 3 the width alone would take.
    expect(lod(1000, 10, [100, 0, 0, 10, 0, 0])).toBe(0)
    expect(lod(1000, 1000, [100, 0, 0, 100, 0, 0])).toBe(3)
  })
})
