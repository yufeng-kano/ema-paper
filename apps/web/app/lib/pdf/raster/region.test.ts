import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { adaptPage, type PageInput } from '../scene/adapter.ts'
import { decodeFixture, fixtureInput } from '../scene/fixture.ts'
import { IDENTITY, type Mat6 } from '../scene/matrix.ts'
import { DRAW_OPS, OPS } from '../scene/ops.ts'
import { ClipKind, Flag, GlyphFlag, Kind, SceneBuilder, type FontRecord, type PageScene, type RowInit } from '../scene/scene.ts'
import { composeList, mipChain, patternTexture, type Texture } from './compose.ts'
import { premulRgba8 } from './encode.ts'
import { GlyphStore, glyphSlots, packGlyphs } from './glyphs.ts'
import { boxPainter, missingPlacement } from './missing.ts'
import { COMMAND_WORDS, Filter, INSTANCE_WORDS, NotDrawn, PAINT_TEXEL_MASK, type GlyphPainter } from './protocol.ts'
import { runRegion } from './region.ts'
import { textureSize } from './sampling.ts'
import type { StrokeParams } from './stroke.ts'

const FIXTURES = join(import.meta.dirname, '../scene/fixtures')
const STORED = JSON.parse(readFileSync(join(import.meta.dirname, 'fixtures/hashes.json'), 'utf8')) as Record<string, string>

interface Page {
  name: string
  scene: PageScene
  ocVisible: Uint8Array
  inlineSizes: Uint32Array
  textures: Texture[][]
  store: GlyphStore
  slots: Int32Array
}

const PAGES: Page[] = readdirSync(FIXTURES).filter((entry) => entry.endsWith('.oplist.json')).sort().map((entry) => {
  const fixture = decodeFixture(readFileSync(join(FIXTURES, entry), 'utf8'))
  const { scene, side } = adaptPage(fixtureInput(fixture)).finish()
  const inline = side.inline as { width: number; height: number }[]
  // The pattern pixels of `pnpm raster:hashes`, so the pictures here are the ones it hashes.
  const textures = [...scene.images, ...inline].map((size, slot) => {
    const { width, height } = textureSize(size.width, size.height)
    return mipChain(patternTexture(width, height, slot))
  })
  // The outlines of the glyphs the page shows, as pdf.js sent them for the document and the renderer posts them to the worker.
  const store = new GlyphStore()
  const request = packGlyphs(Object.keys(fixture.glyphPaths), (id) => fixture.glyphPaths[id]!, new Set())
  if (request !== null) {
    store.add(request.ids, request.offsets, request.paths)
  }
  return { name: `${fixture.document}.p${fixture.page}`, scene, ocVisible: Uint8Array.from(fixture.ocVisible, Number),
    inlineSizes: Uint32Array.from(inline.flatMap(({ width, height }) => [width, height])), textures, store,
    slots: glyphSlots(scene, store) }
})

function fixturePage(name: string): Page {
  return PAGES.find((p) => p.name === name)!
}

/** The page at scale 2 into a width x height target whose top left is page px (x0, y0) at that scale. */
function picture(p: Page, x0 = 0, y0 = 0, width = Math.ceil(p.scene.view.width * 2), height = Math.ceil(p.scene.view.height * 2),
  scene = p.scene, ocVisible = p.ocVisible) {
  const result = runRegion({ scene, ocVisible, inlineSizes: p.inlineSizes, slots: p.slots }, p.store, boxPainter,
    { width, height, transform: [2, 0, 0, 2, -x0, -y0], dpr: 2 })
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
  return runRegion({ scene, ocVisible: new Uint8Array(0), inlineSizes: new Uint32Array(0), slots: new Int32Array(0) },
    new GlyphStore(), boxPainter, { width, height, transform, dpr })
}

/** Every instance's payload word, in paint order. */
function payloads(instances: Uint32Array): number[] {
  return Array.from({ length: instances.length / INSTANCE_WORDS }, (_, n) => instances[INSTANCE_WORDS * n + 3]!)
}

describe('runRegion on the stored fixture pages', () => {
  it('draws each page whole and as four quadrant targets with the same pixels, but at a rounding tie', () => {
    // The two pages with such a tie; every other page agrees exactly, as in stage 4.
    const ties = new Set(['text.p0', 'glyphs.p0'])
    for (const p of PAGES) {
      const whole = picture(p)
      // Splits on the 4 px tile grid, so each quadrant's strips are cut where the whole page's are.
      const sx = 4 * Math.floor(whole.width / 8)
      const sy = 4 * Math.floor(whole.height / 8)
      for (const [x0, y0, w, h] of [[0, 0, sx, sy], [sx, 0, whole.width - sx, sy], [0, sy, sx, whole.height - sy],
        [sx, sy, whole.width - sx, whole.height - sy]] as const) {
        const part = picture(p, x0, y0, w, h)
        // Lines are kept as f32 in target px, so a point the target moves rounds differently, and an edge pixel whose
        // coverage sits on a byte boundary can come out one level apart: glyph outlines have such edges (text.p0 has 3
        // pixels, glyphs.p0 1). A glyph or a row culled when it should not be loses whole levels.
        let differing = 0
        let largest = 0
        for (let y = 0; y < h; y += 1) {
          for (let x = 0; x < w; x += 1) {
            let differs = false
            for (let channel = 0; channel < 4; channel += 1) {
              const difference = Math.abs(part.pixels[4 * (y * w + x) + channel]!
                - whole.pixels[4 * ((y0 + y) * whole.width + x0 + x) + channel]!)
              differs ||= difference > 0
              largest = Math.max(largest, difference)
            }
            differing += differs ? 1 : 0
          }
        }
        if (ties.has(p.name)) {
          expect(largest, `${p.name} quadrant at ${x0}, ${y0}`).toBeLessThanOrEqual(1)
          expect(differing, `${p.name} quadrant at ${x0}, ${y0}`).toBeLessThanOrEqual(w * h / 10_000)
        } else {
          expect(differing, `${p.name} quadrant at ${x0}, ${y0}`).toBe(0)
        }
      }
    }
  })

  it('records what it does not draw, per page', () => {
    const { Shading, Tiling, Blend, SoftMask, GroupLayer, Transfer } = NotDrawn
    const each = (rows: number[], reason: number) => rows.flatMap((row) => [row, reason])
    // The text pages draw all their text; glyphs.p0 draws all but its translucent group around two glyphs.
    const expected: Record<string, number[]> = {
      'groups.p0': [0, GroupLayer, 4, GroupLayer],
      'groups.p1': [2, Blend],
      'groups.p2': [4, SoftMask, 8, SoftMask, 13, SoftMask],
      'groups.p3': [1, GroupLayer],
      'groups.p4': each([2, 5, 8, 11, 14, 17, 20, 23, 26, 29, 32, 35, 38, 41, 44], Blend),
      'groups.p5': [4, SoftMask, 5, SoftMask, 6, SoftMask],
      'groups.p6': [0, Transfer, 1, Transfer, 2, Transfer],
      'groups.p7': [9, SoftMask],
      'groups.p8': [2, GroupLayer, 9, SoftMask],
      'groups.p9': each([1, 2, 3, 4, 5, 6], Blend),
      'groups.p10': each([3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16], Blend),
      'groups.p11': [1, GroupLayer],
      'groups.p12': [1, GroupLayer],
      'shadings.p0': [0, Shading, 1, Shading],
      'shadings.p1': [0, Shading, 1, Shading],
      'shadings.p2': [0, Shading, 1, Shading],
      'shadings.p3': [0, Tiling, 1, Tiling],
      'shadings.p4': [1, Shading, 2, Tiling],
      'shadings.p5': [4, SoftMask, 5, SoftMask],
      'shadings.p6': [0, Tiling],
      'shadings.p7': [0, Shading, 1, Tiling],
      'shadings.p8': [0, Shading, 1, Shading, 2, Shading],
      'shadings.p9': [0, Shading],
      'glyphs.p0': [4, GroupLayer],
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
    // The first Draw's filter word, after the target's Frame.
    expect(draw(scene, 200, 200, [2, 0, 0, 2, 0, 0], 2).list.commands[COMMAND_WORDS + 4]).toBe(Filter.Linear)
    expect(draw(scene, 200, 200, [2, 0, 0, 2, 0, 0], 1).list.commands[COMMAND_WORDS + 4]).toBe(Filter.Nearest)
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

const { moveTo, lineTo, closePath } = DRAW_OPS
const RED = 0xff_00_00
const GREEN = 0x00_ff_00
const BLUE = 0x00_00_ff
const BLACK = 0

/**
 * Glyph 'A' of font 'f' is the em square, counter-clockwise in em space (y up); 'B' is the same square clockwise.
 * 'C' has no outline (pdf.js's empty one): slot -1.
 */
const STORE = new GlyphStore()
STORE.add(['f_path_A', 'f_path_B'], Uint32Array.of(0, 13, 26), Float32Array.of(
  moveTo, 0, 0, lineTo, 1, 0, lineTo, 1, 1, lineTo, 0, 1, closePath,
  moveTo, 0, 0, lineTo, 0, 1, lineTo, 1, 1, lineTo, 1, 0, closePath))
const A = 0x41
const B = 0x42
const EMPTY = 0x43

function fontRecord(kind: FontRecord['kind'], loadedName: string): FontRecord {
  return { loadedName, kind, css: kind === 'missing' || kind === 'invalid' ? `normal normal "${loadedName}", sans-serif` : null,
    vertical: false, remeasure: false, fontMatrix: [0.001, 0, 0, 0.001, 0, 0], bbox: null, procs: {} }
}

interface GlyphAt { x: number; y: number; code?: number; flags?: number; unicode?: string }

/** A Text row showing `glyphs` (origins in its parent's space) under `em`, the run's em-to-page matrix. */
function textRow(b: SceneBuilder, font: number, glyphs: GlyphAt[], em: Mat6, init: Omit<RowInit, 'xform' | 'd0' | 'd1'>): number {
  let first = -1
  for (const g of glyphs) {
    const id = b.glyph({ font, code: g.code ?? A, x: g.x, y: g.y, width: 1000, unicode: g.unicode === undefined ? -1 : b.string(g.unicode),
      flags: g.flags ?? 0 })
    first = first < 0 ? id : first
  }
  const row = b.leaf(Kind.Text, 0, { ...init, xform: b.xform(em), d0: first, d1: glyphs.length })
  // Wide enough that only a glyph's own cull decides.
  b.setBox(row, [-1e4, -1e4, 1e4, 1e4])
  return row
}

function rectPath(b: SceneBuilder, x0: number, y0: number, x1: number, y1: number): [number, number] {
  return b.path([moveTo, x0, y0, lineTo, x1, y0, lineTo, x1, y1, lineTo, x0, y1, closePath])
}

function rectRow(b: SceneBuilder, box: [number, number, number, number], init: Partial<RowInit> = {}): number {
  const [offset, length] = rectPath(b, ...box)
  const row = b.leaf(Kind.Path, 0, { flags: Flag.Fill, clip: -1, xform: b.xform(IDENTITY), fill: b.solid(BLACK), ...init,
    d0: offset, d1: length })
  b.setBox(row, box)
  return row
}

function rectClip(b: SceneBuilder, parent: number, box: [number, number, number, number]): number {
  const [offset, length] = rectPath(b, ...box)
  return b.clips.intern(parent, ClipKind.Path, false, offset, length, b.xform(IDENTITY), `rect:${offset}`, box)
}

function textClip(b: SceneBuilder, parent: number, rows: number[]): number {
  const [d0, d1] = b.clipRows(rows)
  return b.clips.intern(parent, ClipKind.Text, false, d0, d1, -1, `text:${d0}`, [-1e4, -1e4, 1e4, 1e4])
}

function alphas(b: SceneBuilder, fillAlpha: number, strokeAlpha: number, inherit = 0): number {
  return b.comp({ blend: 0, fillAlpha, strokeAlpha, mask: -1, transfer: -1, inherit })
}

function strokeStyle(b: SceneBuilder, width: number): number {
  return b.style({ width, cap: 0, join: 0, miter: 10, dash: [], phase: 0 })
}

function built(build: (b: SceneBuilder) => void): PageScene {
  const b = new SceneBuilder(0, 'stamp', { width: 100, height: 100 })
  build(b)
  return b.finish()
}

/** A 100 x 100 target at one px per page unit. */
function render(scene: PageScene, painter: GlyphPainter = boxPainter, ocVisible = new Uint8Array(0)) {
  const result = runRegion({ scene, ocVisible, inlineSizes: new Uint32Array(0), slots: glyphSlots(scene, STORE) }, STORE, painter,
    { width: 100, height: 100, transform: [1, 0, 0, 1, 0, 0], dpr: 1 })
  const pixels = composeList(result.list, [])
  // A black paint's coverage, in px: 1 for a pixel wholly covered.
  const ink = (x0: number, y0: number, x1: number, y1: number): number => {
    let sum = 0
    for (let y = y0; y < y1; y += 1) {
      for (let x = x0; x < x1; x += 1) {
        sum += (255 - pixels[4 * (y * 100 + x)]!) / 255
      }
    }
    return sum
  }
  return { ...result, pixels, at: (x: number, y: number) => rgb(pixels, 100, x, y), ink }
}

interface PainterCall { op: 'measure' | 'draw'; text: string; size: number; m?: Mat6; box?: number[]; stroke?: StrokeParams | null }

/** boxPainter, recording each call. */
function recording(): { painter: GlyphPainter; calls: PainterCall[] } {
  const calls: PainterCall[] = []
  const painter: GlyphPainter = {
    aa: true,
    measure: (text, css, size) => {
      calls.push({ op: 'measure', text, size })
      return boxPainter.measure(text, css, size)
    },
    draw: (text, css, size, m, box, stroke) => {
      calls.push({ op: 'draw', text, size, m: [...m], box: [...box], stroke })
      return boxPainter.draw(text, css, size, m, box, stroke)
    },
  }
  return { painter, calls }
}

describe('runRegion text', () => {
  it('fills a glyph’s outline where its origin, size and horizontal scale put it', () => {
    // Size 30 at Tz 50, from (20.25, 60.5): x 20.25 to 35.25 and y 30.5 to 60.5. The run's translation is never set
    // by the scene; it is given here to show that each glyph's origin is its own.
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 20.25, y: 60.5 }], [15, 0, 0, -30, 50, 50],
        { flags: Flag.Fill, clip: -1, fill: b.solid(BLACK) })
    }))
    expect(page.ink(0, 0, 100, 100)).toBeCloseTo(450, 0)
    expect(page.at(21, 31)).toEqual([0, 0, 0])
    expect(page.at(34, 59)).toEqual([0, 0, 0])
    for (const [x, y] of [[19, 45], [36, 45], [27, 29], [27, 61]] as const) {
      expect(page.at(x, y), `${x}, ${y}`).toEqual(WHITE)
    }
    expect(page.stats.glyphs).toBe(1)
  })

  it('strokes a glyph as a ring at its em width times the scale, with nothing inside', () => {
    // 0.1 em at 40 px per em: 4 px, centred on the edge at x 30.
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 30, y: 70 }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Stroke, clip: -1, stroke: b.solid(BLACK), style: strokeStyle(b, 0.1) })
    }))
    const inked = Array.from({ length: 25 }, (_, k) => 20 + k).filter((x) => page.at(x, 50)[0] === 0)
    expect(inked).toEqual([28, 29, 30, 31])
    expect(page.at(50, 50)).toEqual(WHITE)
    expect(page.ink(33, 33, 67, 67)).toBe(0)
  })

  it('fills and then strokes each glyph before the next in mode 2', () => {
    // The second glyph's fill covers the first glyph's stroke at x 60; its own stroke is at x 40 and 80.
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 20, y: 70 }, { x: 40, y: 70 }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Fill | Flag.Stroke, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.1) })
    }))
    expect(page.at(60, 50)).toEqual([255, 0, 0])
    expect(page.at(40, 50)).toEqual([0, 0, 255])
    expect(page.at(80, 50)).toEqual([0, 0, 255])
    expect(page.at(30, 50)).toEqual([255, 0, 0])
    // A fill and a stroke are one glyph.
    expect(page.stats.glyphs).toBe(2)
  })

  it('draws nothing and records nothing for invisible (mode 3) and clip-only (mode 7) text, even given paints', () => {
    for (const mode of [Flag.Invisible, Flag.ClipOnly]) {
      const page = render(built((b) => {
        textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 20, y: 70 }], [40, 0, 0, -40, 0, 0], { flags: Flag.Fill | Flag.Stroke | mode,
          clip: -1, fill: b.solid(BLACK), stroke: b.pattern(1, 0, b.xform(IDENTITY)), style: strokeStyle(b, 0.1) })
      }))
      expect(page.list.instances.length).toBe(0)
      expect(page.notDrawn.length).toBe(0)
      expect(page.stats.glyphs).toBe(0)
    }
  })

  it('strokes a glyph at width 0 one device px wide, under any matrix, and a thinner width without a floor', () => {
    const ring = (em: Mat6, width: number) => render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 30, y: 70 }], em,
        { flags: Flag.Stroke, clip: -1, stroke: b.solid(BLACK), style: strokeStyle(b, width) })
    }))
    // A 40 px square's ring one px wide covers about its perimeter, 160 px.
    const turn = Math.PI / 6
    for (const em of [[40, 0, 0, -40, 0, 0], [40 * Math.cos(turn), 40 * Math.sin(turn), 40 * Math.sin(turn), -40 * Math.cos(turn), 0, 0]] as Mat6[]) {
      const total = ring(em, 0).ink(0, 0, 100, 100)
      expect(total, em.join(' ')).toBeGreaterThan(155)
      expect(total, em.join(' ')).toBeLessThan(170)
    }
    // 40 px across and 20 down: one px is 1/20 em, so the horizontal edges are 1 px thick and the vertical ones 2.
    const tall = ring([40, 0, 0, -20, 0, 0], 0)
    expect(tall.ink(50, 0, 51, 100)).toBeCloseTo(2, 1)
    expect(tall.ink(0, 60, 100, 61)).toBeCloseTo(4, 1)
    // Sheared, as an italic made by Tm: pdf.js divides the larger row norm, hypot(40, 20), by the determinant 800, so
    // one px is 0.0559 em and the ring holds 4 × 0.0559 × 800 = 179 px of ink; the column norms would give 0.05 em, 160.
    const sheared = ring([40, 0, 20, -20, 0, 0], 0).ink(0, 0, 100, 100)
    expect(sheared).toBeGreaterThan(175)
    expect(sheared).toBeLessThan(183)
    // 0.0025 em at 40 px per em is 0.1 px: about 16 px of ink, not the 160 a 1 px floor would give.
    const thin = ring([40, 0, 0, -40, 0, 0], 0.0025).ink(0, 0, 100, 100)
    expect(thin).toBeGreaterThan(14)
    expect(thin).toBeLessThan(18)
  })

  it('strokes a glyph at the fill alpha, as pdf.js strokes text', () => {
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 30, y: 70 }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Stroke, clip: -1, stroke: b.solid(RED), style: strokeStyle(b, 0.1), comp: alphas(b, 0.5, 1) })
    }))
    expect(new Set(payloads(page.list.instances))).toEqual(new Set([premulRgba8(RED, 0.5)]))
  })

  it('records a pattern paint once per run, whatever its glyph count, and draws none of it', () => {
    let row = -1
    const page = render(built((b) => {
      row = textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 10, y: 50 }, { x: 40, y: 50 }, { x: 70, y: 50 }], [20, 0, 0, -20, 0, 0],
        { flags: Flag.Fill, clip: -1, fill: b.pattern(1, 0, b.xform(IDENTITY)) })
    }))
    expect(Array.from(page.notDrawn)).toEqual([row, NotDrawn.Shading])
    expect(page.list.instances.length).toBe(0)
    expect(page.stats.glyphs).toBe(0)
  })

  it('draws a translucent group around one glyph’s fill in place, and around more paints as a layer', () => {
    const grouped = (glyphs: GlyphAt[], flags: number) => render(built((b) => {
      const group = b.open(Kind.Group, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 0.5, 0.5) })
      textRow(b, b.font(fontRecord('outline', 'f')), glyphs, [40, 0, 0, -40, 0, 0],
        { flags, clip: -1, fill: b.solid(BLACK), stroke: b.solid(BLACK), style: strokeStyle(b, 0.1) })
      b.close(group)
    }))
    const one = grouped([{ x: 20, y: 70 }], Flag.Fill)
    expect(one.notDrawn.length).toBe(0)
    expect(new Set(payloads(one.list.instances))).toEqual(new Set([premulRgba8(BLACK, 0.5)]))
    // Two glyphs overlap where a layer would draw them once: drawn in place they would darken there.
    for (const [glyphs, flags] of [[[{ x: 20, y: 70 }, { x: 40, y: 70 }], Flag.Fill], [[{ x: 20, y: 70 }], Flag.Fill | Flag.Stroke]] as const) {
      const layer = grouped([...glyphs], flags)
      expect(Array.from(layer.notDrawn)).toEqual([0, NotDrawn.GroupLayer])
      expect(layer.list.instances.length).toBe(0)
    }
  })

  it('draws an outline under a singular matrix as nothing, and no stroke whose width is not finite', () => {
    const page = (em: Mat6, width: number) => render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 20, y: 60 }], em, { flags: Flag.Fill | Flag.Stroke, clip: -1,
        fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, width) })
    }))
    const singular = page([0, 0, 0, -40, 0, 0], 0)
    expect([singular.list.instances.length, singular.stats.glyphs]).toEqual([0, 0])
    const infinite = page([40, 0, 0, -40, 0, 0], Infinity)
    expect(new Set(payloads(infinite.list.instances))).toEqual(new Set([premulRgba8(RED, 1)]))
  })

  it('counts each glyph drawn once, and none with no outline', () => {
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 10, y: 50 }, { x: 40, y: 50, code: EMPTY }, { x: 70, y: 50, code: B }],
        [20, 0, 0, -20, 0, 0], { flags: Flag.Fill | Flag.Stroke, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.05) })
    }))
    expect(page.stats.glyphs).toBe(2)
  })
})

describe('runRegion text clips', () => {
  /** A page-wide black rect under the text clip of glyphs at `glyphs`, 30 px per em, plus what `more` adds. */
  const clippedRect = (glyphs: GlyphAt[], options: { kind?: FontRecord['kind']; hidden?: boolean; inForm?: boolean;
    after?: [number, number, number, number] } = {}) =>
    render(built((b) => {
      const font = b.font(fontRecord(options.kind ?? 'outline', 'f'))
      const oc = options.hidden ? b.open(Kind.OptionalContent, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0 }) : -1
      const form = options.inForm ? b.open(Kind.Form, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY) }) : -1
      const row = textRow(b, font, glyphs, [30, 0, 0, -30, 0, 0], { flags: Flag.ClipOnly, clip: -1 })
      if (form >= 0) {
        b.close(form)
      }
      if (oc >= 0) {
        b.close(oc)
      }
      const text = textClip(b, -1, [row])
      rectRow(b, [0, 0, 100, 100], { clip: options.after ? rectClip(b, text, options.after) : text })
    }), boxPainter, Uint8Array.of(0))

  it('clips to the union of overlapping glyphs', () => {
    // x 20-50, y 30-60 and x 40-70, y 40-70.
    const page = clippedRect([{ x: 20, y: 60 }, { x: 40, y: 70 }])
    for (const [x, y] of [[25, 35], [45, 50], [65, 65]] as const) {
      expect(page.at(x, y), `${x}, ${y}`).toEqual([0, 0, 0])
    }
    for (const [x, y] of [[25, 65], [65, 35], [80, 80]] as const) {
      expect(page.at(x, y), `${x}, ${y}`).toEqual(WHITE)
    }
  })

  it('fills every glyph of the clip as one nonzero path: opposite windings leave a hole', () => {
    const page = clippedRect([{ x: 20, y: 60 }, { x: 40, y: 70, code: B }])
    expect(page.at(25, 35)).toEqual([0, 0, 0])
    expect(page.at(65, 65)).toEqual([0, 0, 0])
    expect(page.at(45, 50)).toEqual(WHITE)
  })

  it('sets no clip when every clip row is under hidden optional content, however deep inside it', () => {
    const page = clippedRect([{ x: 20, y: 60 }], { hidden: true })
    expect(page.at(80, 80)).toEqual([0, 0, 0])
    expect(page.ink(0, 0, 100, 100)).toBeCloseTo(10_000, 0)
    // Inside a form inside the hidden optional content: pdf.js's contentVisible holds there too.
    expect(clippedRect([{ x: 20, y: 60 }], { hidden: true, inForm: true }).ink(0, 0, 100, 100)).toBeCloseTo(10_000, 0)
  })

  it('sets no clip for a run of glyphs that are not in their font, which pdf.js never pushes', () => {
    const page = clippedRect([{ x: 20, y: 60, flags: GlyphFlag.NotInFont }, { x: 40, y: 60, flags: GlyphFlag.NotInFont }])
    expect(page.ink(0, 0, 100, 100)).toBeCloseTo(10_000, 0)
  })

  it('clips everything when the glyphs pushed have no outline: empty outlines, or a font with none', () => {
    expect(clippedRect([{ x: 20, y: 60, code: EMPTY }, { x: 40, y: 60, code: EMPTY }]).list.instances.length).toBe(0)
    const { painter, calls } = recording()
    const missing = render(built((b) => {
      const row = textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 20, y: 60, code: 0x4d }], [30, 0, 0, -30, 0, 0],
        { flags: Flag.ClipOnly, clip: -1 })
      rectRow(b, [0, 0, 100, 100], { clip: textClip(b, -1, [row]) })
    }), painter)
    expect(missing.list.instances.length).toBe(0)
    expect(calls).toEqual([])
  })

  it('intersects a clip set after the text object with the text clip', () => {
    const page = clippedRect([{ x: 20, y: 60 }], { after: [0, 0, 35, 100] })
    expect(page.at(25, 35)).toEqual([0, 0, 0])
    expect(page.at(45, 45)).toEqual(WHITE)
    expect(page.at(80, 80)).toEqual(WHITE)
  })
})

describe('runRegion glyphs with no outline', () => {
  const MISSING_CSS = 'normal normal "g", sans-serif'

  it('draws a glyph at missingPlacement’s matrix and its row’s font size, in its fill colour, under its row’s clip', () => {
    const { painter, calls } = recording()
    // Tf 12 at 40 px per em: the canvas font is at 16 px, the Tf size held to 16, not at the device em.
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 20, y: 60, code: 0x4d }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Fill, clip: rectClip(b, -1, [0, 0, 100, 50]), fill: b.solid(RED), fontSize: 12 })
    }), painter)
    const { matrix } = missingPlacement([40, 0, 0, -40, 20, 60], 12, 1000, 0.001, false, false, boxPainter, 'M', MISSING_CSS)
    expect(calls.map(({ op, text, size, m, box }) => [op, text, size, m, box])).toEqual([['measure', 'M', 16, undefined, undefined],
      ['draw', 'M', 16, matrix, [18, 30, 28, 40]]])
    // boxPainter's box at 40 px: 24 wide, 28 up and 8 down from the origin, cut at y 50 by the clip.
    expect(page.at(30, 40)).toEqual([255, 0, 0])
    expect(page.at(43, 33)).toEqual([255, 0, 0])
    for (const [x, y] of [[30, 55], [45, 40], [30, 31], [19, 40]] as const) {
      expect(page.at(x, y), `${x}, ${y}`).toEqual(WHITE)
    }
    expect(page.stats.glyphs).toBe(1)
  })

  it('culls a glyph by its em box before any call to the painter', () => {
    // The em box of a font with no bbox is x -0.25 to 1.25 em: at 10 px per em, x - 2.5 to x + 12.5.
    const calls = (x: number) => {
      const recorder = recording()
      render(built((b) => {
        textRow(b, b.font(fontRecord('missing', 'g')), [{ x, y: 50, code: 0x4d }], [10, 0, 0, -10, 0, 0],
          { flags: Flag.Fill, clip: -1, fill: b.solid(BLACK) })
      }), recorder.painter)
      return recorder.calls.map(({ op }) => op)
    }
    // 3 px right of the target: past the 2 px margin.
    expect(calls(105.5)).toEqual([])
    // 1 px inside it on the right, and on the left with the origin 11.5 px outside.
    expect(calls(101.5)).toEqual(['measure', 'draw'])
    expect(calls(-11.5)).toContain('measure')
    // Stroked 1 em (10 px) wide at miter limit 1, the glyph 3 px off the target reaches 5 px past its em box: drawn.
    const recorder = recording()
    render(built((b) => {
      textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 105.5, y: 50, code: 0x4d }], [10, 0, 0, -10, 0, 0], { flags: Flag.Stroke,
        clip: -1, stroke: b.solid(BLACK), style: b.style({ width: 1, cap: 0, join: 0, miter: 1, dash: [], phase: 0 }), fontSize: 10 })
    }), recorder.painter)
    expect(recorder.calls.map(({ op }) => op)).toEqual(['measure', 'draw'])
  })

  it('fills and then strokes each glyph before the next, the stroke in font px', () => {
    const { painter, calls } = recording()
    render(built((b) => {
      // 0.0625 em at Tf 20, drawn at 20 px: 1.25 font px (2.5 target px at 40 px per em).
      textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 10, y: 60, code: 0x4d }, { x: 50, y: 60, code: 0x4e }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Fill | Flag.Stroke, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.0625), fontSize: 20 })
    }), painter)
    expect(calls.map(({ op, text, stroke }) => [op, text, stroke === undefined ? undefined : stroke?.width ?? null])).toEqual([
      ['measure', 'M', undefined], ['draw', 'M', null], ['draw', 'M', 1.25],
      ['measure', 'N', undefined], ['draw', 'N', null], ['draw', 'N', 1.25],
    ])
  })

  it('strokes at width 0 with one device px, in font px at the size drawn', () => {
    const widths = (scale: number, fontSize: number) => {
      const { painter, calls } = recording()
      render(built((b) => {
        textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 30, y: 60, code: 0x4d }], [scale, 0, 0, -scale, 0, 0],
          { flags: Flag.Stroke, clip: -1, stroke: b.solid(BLACK), style: strokeStyle(b, 0), fontSize })
      }), painter)
      return calls.filter(({ op }) => op === 'draw').map(({ size, stroke }) => [size, stroke!.width])
    }
    expect(widths(40, 40)).toEqual([[40, 1]])
    // Tf 10 at 10 px per em: the canvas size is held at 16 px, and one device px is 0.1 em, 1.6 font px.
    expect(widths(10, 10)).toEqual([[16, 1.6]])
    // Tf 12 at 160 px per em: drawn at 16 px, so one device px is 1/160 em, 0.1 font px.
    expect(widths(160, 12)).toEqual([[16, 0.1]])
  })

  it('pads a stroked glyph’s box by the stroke’s half width in target px, where the canvas font is below the device em', () => {
    // Tf 12 at 200 px per em, drawn at 16 font px: a 0.125 em stroke is 25 target px (2 font px), so the box starts
    // 12.5 + 2 px left of the ink at x 30, at 15; a pad of 2 / 2 + 2 font px would start it at 27.
    const { painter, calls } = recording()
    render(built((b) => {
      textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 30, y: 60, code: 0x4d }], [200, 0, 0, -200, 0, 0], { flags: Flag.Stroke,
        clip: -1, stroke: b.solid(BLACK), style: b.style({ width: 0.125, cap: 0, join: 0, miter: 1, dash: [], phase: 0 }), fontSize: 12 })
    }), painter)
    const stroke = calls.find(({ op }) => op === 'draw')!
    expect([stroke.size, stroke.stroke!.width, stroke.box![0]]).toEqual([16, 2, 15])
  })

  it('pads by the canvas’s default miter limit of 10 where the canvas refuses the row’s', () => {
    // 0.01 em at 200 px per em is 2 target px: the box starts 2 + 1 · miter px left of the ink at x 30.
    const left = (miter: number) => {
      const { painter, calls } = recording()
      render(built((b) => {
        textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 30, y: 60, code: 0x4d }], [200, 0, 0, -200, 0, 0], { flags: Flag.Stroke,
          clip: -1, stroke: b.solid(BLACK), style: b.style({ width: 0.01, cap: 0, join: 0, miter, dash: [], phase: 0 }), fontSize: 12 })
      }), painter)
      return calls.find(({ op }) => op === 'draw')!.box![0]
    }
    expect([left(4), left(0), left(-1), left(Infinity)]).toEqual([24, 18, 18, 18])
  })

  it('calls the painter for nothing under a singular matrix, nor for a stroke whose width is not finite', () => {
    // At width 0 one device px is infinite under 0 0 0 1 Tm or 0 Tz: unchecked, each glyph read back the whole target.
    const calls = (em: Mat6, flags: number, width: number) => {
      const recorder = recording()
      const page = render(built((b) => {
        textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 30, y: 60, code: 0x4d }, { x: 60, y: 60, code: 0x4e }], em,
          { flags, clip: -1, fill: b.solid(BLACK), stroke: b.solid(BLACK), style: strokeStyle(b, width), fontSize: 40 })
      }), recorder.painter)
      return [recorder.calls.length, page.list.instances.length, page.stats.glyphs] as const
    }
    expect(calls([0, 0, 0, -40, 0, 0], Flag.Stroke, 0)).toEqual([0, 0, 0])
    expect(calls([0, 0, 0, -40, 0, 0], Flag.Fill | Flag.Stroke, 0)).toEqual([0, 0, 0])
    expect(calls([40, 0, 0, -40, 0, 0], Flag.Stroke, Infinity)).toEqual([0, 0, 0])
    // The fill of a glyph whose stroke is not drawn still is.
    const [count, instances] = calls([40, 0, 0, -40, 0, 0], Flag.Fill | Flag.Stroke, Infinity)
    expect([count, instances > 0]).toEqual([4, true])
  })

  it('draws nothing for code 0', () => {
    const { painter, calls } = recording()
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('missing', 'g')), [{ x: 30, y: 60, code: 0 }], [40, 0, 0, -40, 0, 0],
        { flags: Flag.Fill, clip: -1, fill: b.solid(BLACK) })
    }), painter)
    expect(calls).toEqual([])
    expect(page.stats.glyphs).toBe(0)
  })

  it('draws an invented font’s run as one fill of its joined text at its first glyph’s origin, in every mode', () => {
    const { painter, calls } = recording()
    const page = render(built((b) => {
      textRow(b, b.font(fontRecord('invalid', 'i')), [{ x: 20, y: 60, unicode: 'a' }, { x: 44, y: 60, unicode: 'b' },
        { x: 68, y: 60, unicode: 'c' }], [40, 0, 0, -40, 0, 0],
      { flags: Flag.Fill | Flag.Stroke, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.05), fontSize: 30 })
    }), painter)
    const { matrix } = missingPlacement([40, 0, 0, -40, 20, 60], 30, 0, 0.001, false, false, boxPainter, 'abc',
      'normal normal "i", sans-serif')
    expect(calls.map(({ op, text, size, m, stroke }) => ({ op, text, size, m, stroke }))).toEqual([
      { op: 'measure', text: 'abc', size: 30, m: undefined, stroke: undefined }, { op: 'draw', text: 'abc', size: 30, m: matrix, stroke: null }])
    expect(page.at(30, 40)).toEqual([255, 0, 0])
    expect(page.stats.glyphs).toBe(3)
  })

  it('draws an invented font’s run of several glyphs in a translucent group in place, as the one paint it is', () => {
    const page = render(built((b) => {
      const group = b.open(Kind.Group, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 0.5, 0.5) })
      textRow(b, b.font(fontRecord('invalid', 'i')), [{ x: 20, y: 60, unicode: 'a' }, { x: 44, y: 60, unicode: 'b' }],
        [40, 0, 0, -40, 0, 0], { flags: Flag.Fill, clip: -1, fill: b.solid(BLACK), fontSize: 40 })
      b.close(group)
    }))
    expect(page.notDrawn.length).toBe(0)
    expect(new Set(payloads(page.list.instances))).toEqual(new Set([premulRgba8(BLACK, 0.5)]))
  })
})

describe('runRegion Type 3 glyphs', () => {
  /**
   * A page with Type 3 font 0 ('t'), outline font 1 ('f') and `extraFonts` more, whose procedures `procs` builds
   * after the page tree, each in its own Type3Glyph container.
   */
  function type3Page(page: (b: SceneBuilder) => void, procs: Record<string, (b: SceneBuilder) => void>, extraFonts = 0): PageScene {
    return built((b) => {
      const type3 = fontRecord('type3', 't')
      b.font(type3)
      b.font(fontRecord('outline', 'f'))
      for (let k = 0; k < extraFonts; k += 1) {
        b.font(fontRecord('outline', `x${k}`))
      }
      page(b)
      b.markTreeEnd()
      for (const [name, build] of Object.entries(procs)) {
        const container = b.open(Kind.Type3Glyph, -1, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0, d1: b.string(name) })
        type3.procs[name] = container
        build(b)
        b.close(container)
      }
    })
  }
  /** 30 px per em, glyph space being 1000 units per em, y up. */
  const T3: Mat6 = [0.03, 0, 0, -0.03, 0, 0]
  const show = (b: SceneBuilder, names: string[], init: Partial<RowInit> = {}, flags: number[] = []) =>
    textRow(b, 0, names.map((name, k) => ({ x: 20 + 30 * k, y: 60, code: b.string(name), flags: flags[k] ?? 0 })), T3,
      { flags: Flag.Fill, clip: -1, fill: b.solid(RED), stroke: b.solid(RED), style: strokeStyle(b, 1), ...init })
  /** d1 (a stencil): a rect at 100-800 in glyph space, with no paint and no alpha of its own; d0: the same in green, opaque. */
  const d1 = (b: SceneBuilder) => rectRow(b, [100, 100, 800, 800], { fill: -1, comp: alphas(b, 1, 1, 3) })
  const d0 = (b: SceneBuilder) => rectRow(b, [100, 100, 800, 800], { fill: b.solid(GREEN) })

  it('draws a d1 glyph in the text’s colour and alpha, and a d0 glyph in its own, opaque', () => {
    // Glyph space 100-800 at (20, 60): x 23 to 44, y 36 to 57.
    const red = render(type3Page((b) => show(b, ['a']), { a: d1 }))
    expect(red.at(33, 46)).toEqual([255, 0, 0])
    expect(red.at(22, 46)).toEqual(WHITE)
    expect(red.stats.glyphs).toBe(1)
    const faint = render(type3Page((b) => show(b, ['a'], { comp: alphas(b, 0.4, 1) }), { a: d1 }))
    expect(new Set(payloads(faint.list.instances))).toEqual(new Set([premulRgba8(RED, 0.4)]))
    const green = render(type3Page((b) => show(b, ['b'], { comp: alphas(b, 0.4, 1) }), { b: d0 }))
    expect(new Set(payloads(green.list.instances))).toEqual(new Set([premulRgba8(GREEN, 1)]))
  })

  it('strokes in a d1 glyph with the text’s stroke colour and stroke alpha', () => {
    // Red fill, blue stroke, ca 1 and CA 0.4: the procedure's stroke sets neither paint nor alpha.
    const page = render(type3Page((b) => show(b, ['s'], { fill: b.solid(RED), stroke: b.solid(BLUE), comp: alphas(b, 1, 0.4) }), {
      s: (b) => rectRow(b, [100, 100, 800, 800], { flags: Flag.Stroke, fill: -1, stroke: -1, style: strokeStyle(b, 50),
        comp: alphas(b, 1, 1, 3) }),
    }))
    expect(page.list.instances.length).toBeGreaterThan(0)
    expect(new Set(payloads(page.list.instances))).toEqual(new Set([premulRgba8(BLUE, 0.4)]))
  })

  it('draws a group in a glyph shown at ca 0.5 as pdf.js’s layer: one paint at 0.5 once, two paints not at all', () => {
    // Neither the group nor what it holds sets an alpha. pdf.js's globalAlpha is the text's 0.5, so it makes a layer,
    // starts it at ca 1 CA 1 and composites it at 0.5; at ca 1 it draws the group in place, at the text's CA.
    const grouped = (ca: number, content: (b: SceneBuilder) => void) => render(type3Page((b) => show(b, ['g'],
      { comp: alphas(b, ca, 0.4) }), {
      g: (b) => {
        const group = b.open(Kind.Group, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 1, 1, 3) })
        content(b)
        b.close(group)
      },
    }))
    const square = (box: [number, number, number, number], flags = Flag.Fill) => (b: SceneBuilder) =>
      rectRow(b, box, { flags, fill: -1, stroke: -1, style: strokeStyle(b, 50), comp: alphas(b, 1, 1, 3) })
    const fill = grouped(0.5, square([100, 100, 800, 800]))
    expect(new Set(payloads(fill.list.instances))).toEqual(new Set([premulRgba8(RED, 0.5)]))
    const stroked = grouped(0.5, square([100, 100, 800, 800], Flag.Stroke))
    expect(new Set(payloads(stroked.list.instances))).toEqual(new Set([premulRgba8(RED, 0.5)]))
    expect(new Set(payloads(grouped(1, square([100, 100, 800, 800], Flag.Stroke)).list.instances)))
      .toEqual(new Set([premulRgba8(RED, 0.4)]))
    const two = grouped(0.5, (b) => {
      square([100, 100, 600, 600])(b)
      square([400, 400, 900, 900])(b)
    })
    expect(Array.from(two.notDrawn)).toEqual([0, NotDrawn.GroupLayer])
    expect(two.list.instances.length).toBe(0)
  })

  it('cuts a glyph’s own clip by the clip its text is shown under', () => {
    // The d1 box clip keeps glyph x below 500 (page x 35); the text's clip keeps page y below 50.
    const page = render(type3Page((b) => show(b, ['a'], { clip: rectClip(b, -1, [0, 0, 100, 50]) }), {
      a: (b) => rectRow(b, [100, 100, 800, 800], { fill: -1, comp: alphas(b, 1, 1, 3), clip: rectClip(b, -1, [0, 0, 500, 1000]) }),
    }))
    expect(page.at(28, 45)).toEqual([255, 0, 0])
    expect(page.at(40, 45)).toEqual(WHITE)
    expect(page.at(28, 53)).toEqual(WHITE)
  })

  it('draws a glyph that shows an outline run and a nested Type 3 run, both in the outer text’s colour', () => {
    const page = render(type3Page((b) => show(b, ['c'], { fill: b.solid(BLUE) }), {
      a: d1,
      c: (b) => {
        // In glyph space: the em square at (100, 100), 300 units per em (page x 23-32, y 48-57), and glyph a at
        // (500, 100), 0.3 units per unit (page x 35.9-42.2, y 49.8-56.1).
        textRow(b, 1, [{ x: 100, y: 100 }], [300, 0, 0, 300, 0, 0], { flags: Flag.Fill, clip: -1, fill: -1, comp: alphas(b, 1, 1, 3) })
        textRow(b, 0, [{ x: 500, y: 100, code: b.string('a') }], [0.3, 0, 0, 0.3, 0, 0],
          { flags: Flag.Fill, clip: -1, fill: -1, stroke: -1, style: strokeStyle(b, 1), comp: alphas(b, 1, 1, 3) })
      },
    }))
    expect(page.at(27, 52)).toEqual([0, 0, 255])
    expect(page.at(39, 53)).toEqual([0, 0, 255])
    expect(page.at(34, 52)).toEqual(WHITE)
    expect(page.stats.glyphs).toBe(3)
  })

  it('stops a procedure that shows its own font at the font count, drawing nothing deeper', () => {
    const cycle = (extraFonts: number) => render(type3Page((b) => show(b, ['d']), {
      d: (b) => {
        d1(b)
        textRow(b, 0, [{ x: 0, y: 0, code: b.string('d') }], [1, 0, 0, 1, 0, 0],
          { flags: Flag.Fill, clip: -1, fill: -1, stroke: -1, style: strokeStyle(b, 1), comp: alphas(b, 1, 1, 3) })
      },
    }, extraFonts))
    expect(cycle(0).stats.glyphs).toBe(2)
    expect(cycle(3).stats.glyphs).toBe(5)
  })

  it('records what a glyph does not draw against the page’s Text row, once per glyph drawn', () => {
    let row = -1
    const page = render(type3Page((b) => {
      rectRow(b, [0, 0, 10, 10])
      row = show(b, ['e', 'e'])
    }, {
      e: (b) => b.setBox(b.leaf(Kind.Shading, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0 }), [0, 0, 1000, 1000]),
    }))
    expect(row).toBe(1)
    expect(Array.from(page.notDrawn)).toEqual([1, NotDrawn.Shading, 1, NotDrawn.Shading])
  })

  it('draws the run’s other glyphs past a glyph with no procedure', () => {
    // The first glyph's procedure is missing; the second, glyph a, lands at x 50.
    const page = render(type3Page((b) => show(b, ['z', 'a'], {}, [GlyphFlag.NotInFont, 0]), { a: d1 }))
    expect(page.at(63, 46)).toEqual([255, 0, 0])
    expect(page.at(33, 46)).toEqual(WHITE)
    expect(page.stats.glyphs).toBe(1)
  })
})
