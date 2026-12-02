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
import { Comp, COMMAND_WORDS, commandsError, Filter, GRADIENT_TEXELS, INSTANCE_WORDS, LAYER_FACTOR, LAYER_SLOT, MAX_PASSES, MESH_WORDS,
  Mode, NO_SLOT, NotDrawn, Op, PAINT_TEXEL_MASK, PAINT_TYPE_SHIFT, PaintType, type DrawList, type GlyphPainter } from './protocol.ts'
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
function synthetic(ops: [number, unknown][], images: Record<string, [number, number]> = {},
  shadings: Record<string, unknown[]> = {}): PageScene {
  const input: PageInput = {
    page: 0,
    stamp: 'stamp',
    view: { width: 100, height: 100, transform: [1, 0, 0, -1, 0, 100] },
    fnArray: ops.map(([fn]) => fn),
    argsArray: ops.map(([, args]) => args),
    font: () => null,
    glyphBounds: () => [0, 0, 0.5, 0.7],
    image: (id) => images[id] ? { width: images[id][0], height: images[id][1], interpolate: false } : null,
    shading: (id) => shadings[id] ?? null,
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

function group(ops: [number, unknown][], flags: { isolated?: boolean; knockout?: boolean; needsIsolation?: boolean;
  hasSoftMask?: boolean } = {}): [number, unknown][] {
  const g = { matrix: null, bbox: null, smask: null, isolated: false, knockout: false, needsIsolation: false, ...flags }
  return [[OPS.beginGroup, [g]], ...ops, [OPS.endGroup, [g]]]
}

/** A soft mask group holding `ops`, then the `SMask` that puts it in force. */
function softMask(subtype: 'Alpha' | 'Luminosity', ops: [number, unknown][], backdrop: string | null = null,
  transferMap: Uint8Array | null = null): [number, unknown][] {
  const g = { matrix: null, bbox: null, smask: { subtype, backdrop, transferMap }, isolated: true, knockout: false,
    needsIsolation: true }
  return [[OPS.beginGroup, [g]], ...ops, [OPS.endGroup, [g]], [OPS.setGState, [[['SMask', true]]]]]
}

/** Under optional content 0. */
function optional(ops: [number, unknown][]): [number, unknown][] {
  return [[OPS.beginMarkedContentProps, ['OC', { id: 'oc' }]], ...ops, [OPS.endMarkedContent, null]]
}

/** The list's commands, COMMAND_WORDS words each. */
function commandWords(list: DrawList): number[][] {
  return Array.from({ length: list.commands.length / COMMAND_WORDS },
    (_, i) => Array.from(list.commands.subarray(COMMAND_WORDS * i, COMMAND_WORDS * i + COMMAND_WORDS)))
}

/** The Draws into `frame` (NO_SLOT, or LAYER_SLOT + a layer), over all its passes. */
function drawsIn(list: DrawList, frame: number): number[][] {
  let current = -1
  const draws: number[][] = []
  for (const command of commandWords(list)) {
    if (command[0] === Op.Frame) {
      current = command[1]!
    } else if (command[0] === Op.Draw && current === frame) {
      draws.push(command)
    }
  }
  return draws
}

/** The instances' word `word` (3 the payload, 4 the paint, 5 the comp) over the Draw `command`. */
function instanceWords(list: DrawList, command: readonly number[], word: number): number[] {
  return Array.from({ length: command[2]! }, (_, n) => list.instances[INSTANCE_WORDS * (command[1]! + n) + word]!)
}

const HALF = [OPS.setGState, [[['ca', 0.5]]]] as [number, unknown]

function draw(scene: PageScene, width: number, height: number, transform: Mat6 = [1, 0, 0, 1, 0, 0], dpr = 1,
  ocVisible = new Uint8Array(0)) {
  return runRegion({ scene, ocVisible, inlineSizes: new Uint32Array(0), slots: new Int32Array(0) },
    new GlyphStore(), boxPainter, { width, height, transform, dpr })
}

/** Every instance's payload word, in paint order. */
function payloads(instances: Uint32Array): number[] {
  return Array.from({ length: instances.length / INSTANCE_WORDS }, (_, n) => instances[INSTANCE_WORDS * n + 3]!)
}

describe('runRegion on the stored fixture pages', () => {
  it('draws each page whole and as four quadrant targets with the same pixels, but at a rounding tie', () => {
    // The pages with such a tie; every other page agrees exactly, as in stage 4.
    const ties = new Set(['text.p0', 'glyphs.p0', 'shadings.p8'])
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
        // pixels, glyphs.p0 1), and so does a radial gradient's parameter, read at a px the target moves (shadings.p8
        // has 1). A glyph or a row culled when it should not be loses whole levels.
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
  }, 60_000)

  it('gives every page a valid list that draws everything, at its base scale and at twice it', () => {
    for (const p of PAGES) {
      for (const scale of [2, 4]) {
        const { list, notDrawn } = runRegion({ scene: p.scene, ocVisible: p.ocVisible, inlineSizes: p.inlineSizes, slots: p.slots },
          p.store, boxPainter, { width: Math.ceil(p.scene.view.width * scale), height: Math.ceil(p.scene.view.height * scale),
            transform: [scale, 0, 0, scale, 0, 0], dpr: 2 })
        expect(commandsError(list), `${p.name} at ${scale}`).toBeNull()
        expect(Array.from(notDrawn), `${p.name} at ${scale}`).toEqual([])
      }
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

    // groups p2's masks are gray and its masked fills red, blue and green: a mask's own content, drawn into its mask
    // layer only, would leave gray on the page. Every Draw into the target is masked.
    const masks = picture(fixturePage('groups.p2'))
    for (let i = 0; i < masks.pixels.length; i += 4) {
      const [r, g, b] = masks.pixels.subarray(i, i + 3)
      expect(r === g && g === b && r !== 255, `gray at ${i / 4}`).toBe(false)
    }
    const target = drawsIn(masks.list, NO_SLOT)
    expect(target.length).toBeGreaterThan(0)
    expect(target.every((command) => command[5] !== NO_SLOT)).toBe(true)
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
  }, 60_000)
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

  it('draws a translucent group holding two paints into a layer composited once, so their overlap is no darker', () => {
    const two = draw(synthetic([HALF, ...group([fillRect(10, 10, 30, 30), fillRect(20, 20, 40, 40)])]), 100, 100)
    expect([two.notDrawn.length, two.stats.layers, two.stats.passes]).toEqual([0, 1, 2])
    const pixels = composeList(two.list, [])
    // Device y is 100 - y: the overlap is at (25, 75), the first square alone at (15, 85).
    expect(rgb(pixels, 100, 25, 75)).toEqual(rgb(pixels, 100, 15, 85))
    expect(rgb(pixels, 100, 15, 85)[0]).toBeGreaterThan(110)
    expect(rgb(pixels, 100, 15, 85)[0]).toBeLessThan(145)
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
  const b = new SceneBuilder(0, 'stamp', { width: 100, height: 100, transform: [1, 0, 0, 1, 0, 0] })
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

  it('fills each glyph of a run with a shading pattern in the pattern’s own space', () => {
    // Red at x 0 to blue at x 100: the first glyph (x 10-30) is mostly red, the last (x 70-90) mostly blue.
    const page = render(built((b) => {
      const shading = b.shading(['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [0, 0], [100, 0], null, null])
      textRow(b, b.font(fontRecord('outline', 'f')), [{ x: 10, y: 50 }, { x: 40, y: 50 }, { x: 70, y: 50 }], [20, 0, 0, -20, 0, 0],
        { flags: Flag.Fill, clip: -1, fill: b.pattern(1, shading, b.xform(IDENTITY)) })
    }))
    expect(page.notDrawn.length).toBe(0)
    const [r0, , b0] = page.at(15, 40)
    const [r1, , b1] = page.at(85, 40)
    expect(r0! > b0! && b1! > r1!).toBe(true)
    expect(page.at(35, 40)).toEqual(WHITE)
    expect(page.stats.glyphs).toBe(3)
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
    // Two glyphs overlap at x 40-60, and a fill and its stroke at x 18-22: a layer composites the overlap once, at
    // the gray of the rest.
    for (const [glyphs, flags, overlap] of [[[{ x: 20, y: 70 }, { x: 40, y: 70 }], Flag.Fill, 50],
      [[{ x: 20, y: 70 }], Flag.Fill | Flag.Stroke, 21]] as const) {
      const layer = grouped([...glyphs], flags)
      expect([layer.notDrawn.length, layer.stats.layers]).toEqual([0, 1])
      expect(layer.at(overlap, 50)).toEqual(layer.at(30, 50))
      expect(layer.at(30, 50)[0]).toBeGreaterThan(110)
      expect(layer.at(30, 50)[0]).toBeLessThan(145)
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

  it('draws a group in a glyph shown at ca 0.5 as pdf.js’s layer: one paint at 0.5, two at ca 1 in a layer at 0.5', () => {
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
    // Inside the layer the procedure's unset alpha is the content's reset ca 1, not the text's 0.5 (B 11714): the
    // overlap at (35, 45) and one square alone at (26, 54) are both red at 0.5 once.
    expect(two.notDrawn.length).toBe(0)
    expect(new Set(payloads(two.list.instances))).toContain(premulRgba8(RED, 1))
    expect(two.at(35, 45)).toEqual(two.at(26, 54))
    const [, green] = two.at(26, 54)
    expect(green).toBeGreaterThan(120)
    expect(green).toBeLessThan(135)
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

  it('maps a pattern set inside a form in a procedure through the glyph, the form’s CTM being its base', () => {
    // pdf.js's paintFormXObjectBegin sets baseTransform (B 11587-11591): red at glyph x 100 to blue at 800 spans the
    // glyph (page x 23-44), not page x 100-800, where the whole glyph would be red.
    const page = render(type3Page((b) => show(b, ['p']), {
      p: (b) => {
        const form = b.open(Kind.Form, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY) })
        const shading = b.shading(['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [100, 0], [800, 0], null, null])
        rectRow(b, [100, 100, 800, 800], { fill: b.pattern(1, shading, b.xform(IDENTITY)), comp: alphas(b, 1, 1, 3) })
        b.close(form)
      },
    }))
    expect(page.notDrawn.length).toBe(0)
    const [r0, , b0] = page.at(24, 46)
    const [r1, , b1] = page.at(43, 46)
    expect(r0! > 200 && b0! < 55).toBe(true)
    expect(r1! < 55 && b1! > 200).toBe(true)
  })

  it('places a pattern set at a procedure’s top level against its text’s base, and the text’s own against the page’s', () => {
    // Red at pattern x 100 to blue at 800. Under a base that is the glyph's own matrix it spans the glyph (page x
    // 23-44); with no base it would run over page x 100-800, the whole glyph red.
    const procs = {
      p: (b: SceneBuilder) => {
        const shading = b.shading(['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [100, 0], [800, 0], null, null])
        rectRow(b, [100, 100, 800, 800], { fill: b.pattern(1, shading, b.xform(IDENTITY)), comp: alphas(b, 1, 1, 3) })
      },
    }
    const base: Mat6 = [0.03, 0, 0, -0.03, 20, 60]
    const onPage = type3Page((b) => show(b, ['p']), procs)
    onPage.view.transform = base
    const inForm = type3Page((b) => {
      const form = b.open(Kind.Form, 0, { flags: 0, clip: -1, xform: b.xform(base) })
      show(b, ['p'])
      b.close(form)
    }, procs)
    // The text's own pattern, which a d1 glyph is drawn in, was set on the page: its matrix holds the viewport's
    // already, so it spans page x 23-44 as it is.
    const inherited = type3Page((b) => {
      const shading = b.shading(['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [23, 0], [44, 0], null, null])
      show(b, ['a'], { fill: b.pattern(1, shading, b.xform(IDENTITY)) })
    }, { a: d1 })
    inherited.view.transform = base
    for (const scene of [onPage, inForm, inherited]) {
      const page = render(scene)
      expect(page.notDrawn.length).toBe(0)
      const [r0, , b0] = page.at(24, 46)
      const [r1, , b1] = page.at(43, 46)
      expect(r0! > 200 && b0! < 55).toBe(true)
      expect(r1! < 55 && b1! > 200).toBe(true)
    }
  })

  it('cuts a layer inside a glyph shown in a tiling cell by the text’s clip in the cell’s space, not the page’s', () => {
    // A 50-unit cell under a pattern matrix of scale 2: one period is the page. The cell shows glyph g under the
    // cell's BBox as its clip; g holds a group of two squares at ca 0.5, which is a layer.
    const scene = built((b) => {
      const type3 = fontRecord('type3', 't')
      b.font(type3)
      const record = { cell: -1, xform: b.xform([2, 0, 0, 2, 0, 0]), matrix: -1, bbox: [0, 0, 50, 50] as [number, number, number, number],
        xstep: 50, ystep: 50, paintType: 1 as const, tilingType: 1, rgb: -1 }
      rectRow(b, [0, 0, 100, 100], { fill: b.pattern(2, b.tiling(record), record.xform) })
      b.markTreeEnd()
      record.cell = b.open(Kind.TilingCell, -1, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0, d1: 0 })
      // Glyph space 100-800 at cell (10, 40): cell x 13-34, y 16-37, which is page x 26-68, y 32-74.
      textRow(b, 0, [{ x: 10, y: 40, code: b.string('g'), flags: 0 }], T3, { flags: Flag.Fill, clip: rectClip(b, -1, [0, 0, 50, 50]),
        fill: b.solid(RED) })
      b.close(record.cell)
      type3.procs.g = b.open(Kind.Type3Glyph, -1, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0, d1: b.string('g') })
      const group = b.open(Kind.Group, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 0.5, 0.5) })
      rectRow(b, [100, 100, 800, 800], { fill: b.solid(GREEN) })
      rectRow(b, [100, 100, 800, 800], { fill: b.solid(GREEN) })
      b.close(group)
      b.close(type3.procs.g)
    })
    const page = render(scene)
    expect(page.notDrawn.length).toBe(0)
    // Page (60, 60) is cell (30, 30): inside the glyph, and past the page-space reading of the clip, x and y below 50.
    // Green at 128/255 over white.
    expect(page.at(60, 60)).toEqual([127, 255, 127])
    expect(page.at(40, 40)).toEqual([127, 255, 127])
    expect(page.at(80, 60)).toEqual(WHITE)
  })

  it('draws a soft mask set inside a procedure once for each glyph, where that glyph is', () => {
    // The mask keeps glyph x 100-450: page x 23-33.5 of the first glyph and 53-63.5 of the second.
    const page = render(type3Page((b) => show(b, ['m', 'm']), {
      m: (b) => {
        const mask = b.open(Kind.SoftMask, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0, d1: 0 })
        rectRow(b, [100, 100, 450, 800])
        b.close(mask)
        rectRow(b, [100, 100, 800, 800], { fill: b.solid(GREEN),
          comp: b.comp({ blend: 0, fillAlpha: 1, strokeAlpha: 1, mask, transfer: -1 }) })
      },
    }))
    expect([page.notDrawn.length, page.stats.layers]).toEqual([0, 2])
    for (const x of [28, 58]) {
      expect(page.at(x, 46), `x ${x}`).toEqual([0, 255, 0])
      expect(page.at(x + 12, 46), `x ${x + 12}`).toEqual(WHITE)
    }
  })

  it('fills a procedure’s unclipped sh, whose box is the whole plane, to the clip its text is shown under', () => {
    // The plane through the glyph's matrix is NaN on each axis (infinity times its zero shear): the frame's edges.
    const page = render(type3Page((b) => show(b, ['h'], { clip: rectClip(b, -1, [10, 10, 50, 50]) }), {
      h: (b) => {
        const shading = b.shading(['RadialAxial', 'axial', null, [[0, '#00ff00'], [1, '#00ff00']], [0, 0], [1000, 0], null, null])
        const row = b.leaf(Kind.Shading, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 1, 1, 3),
          d0: shading, d1: 0 })
        b.setBox(row, [-Infinity, -Infinity, Infinity, Infinity])
      },
    }))
    expect(page.notDrawn.length).toBe(0)
    expect(page.at(30, 30)).toEqual([0, 255, 0])
    expect(page.at(5, 30)).toEqual(WHITE)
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
    // Two nested non-isolated knockout groups over the whole target: each takes a backdrop copy and a layer, 4 × 100 ×
    // 100 bytes each. The first glyph's two groups fill the bound; the second and the third glyph's outer group does
    // not fit.
    let row = -1
    const page = render(type3Page((b) => {
      rectRow(b, [0, 0, 10, 10])
      row = show(b, ['e', 'e', 'e'])
    }, {
      e: (b) => {
        const outer = b.open(Kind.Group, 0, { flags: Flag.Knockout, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 1, 1, 3) })
        const inner = b.open(Kind.Group, 0, { flags: Flag.Knockout, clip: -1, xform: b.xform(IDENTITY), comp: alphas(b, 1, 1, 3) })
        rectRow(b, [100, 100, 800, 800], { fill: -1, comp: alphas(b, 1, 1, 3) })
        b.close(inner)
        b.setBox(inner, [-1e5, -1e5, 1e5, 1e5])
        b.close(outer)
        b.setBox(outer, [-1e5, -1e5, 1e5, 1e5])
      },
    }))
    expect(row).toBe(1)
    expect(Array.from(page.notDrawn)).toEqual([1, NotDrawn.GroupLayer, 1, NotDrawn.GroupLayer])
  })

  it('draws the run’s other glyphs past a glyph with no procedure', () => {
    // The first glyph's procedure is missing; the second, glyph a, lands at x 50.
    const page = render(type3Page((b) => show(b, ['z', 'a'], {}, [GlyphFlag.NotInFont, 0]), { a: d1 }))
    expect(page.at(63, 46)).toEqual([255, 0, 0])
    expect(page.at(33, 46)).toEqual(WHITE)
    expect(page.stats.glyphs).toBe(1)
  })
})

describe('runRegion compositing', () => {
  const TWO = [fillRect(10, 10, 30, 30), fillRect(20, 20, 40, 40)]
  const INVERT = Uint8Array.from({ length: 256 }, (_, i) => 255 - i)

  it('draws a group in place, skips it, folds its one paint in, or gives it a layer, by pdf.js’s rules', () => {
    const run = (ops: [number, unknown][]) => draw(synthetic(ops), 100, 100)
    const shape = (r: ReturnType<typeof run>) => [r.stats.layers, r.stats.passes, r.notDrawn.length]
    // In place: nothing to isolate; a non-isolated group with no soft mask; pdf.js's replaceBackdrop, a non-isolated
    // group with a soft mask inside and no transfer.
    for (const flags of [{}, { needsIsolation: true }, { needsIsolation: true, hasSoftMask: true }]) {
      expect(shape(run(group(TWO, flags))), JSON.stringify(flags)).toEqual([0, 1, 0])
    }
    // With a transfer in force, only the soft mask inside it decides; an isolated group that needs isolation is a layer.
    const tr: [number, unknown] = [OPS.setGState, [[['TR', [INVERT]]]]]
    expect(shape(run([tr, ...group(TWO, { needsIsolation: true })]))).toEqual([0, 1, 0])
    expect(shape(run([tr, ...group(TWO, { needsIsolation: true, hasSoftMask: true })]))).toEqual([1, 2, 0])
    expect(shape(run(group(TWO, { needsIsolation: true, isolated: true, hasSoftMask: true })))).toEqual([1, 2, 0])
    // At alpha 0 nothing composites.
    const zero = run([[OPS.setGState, [[['ca', 0]]]], ...group(TWO)])
    expect([zero.stats.layers, zero.list.instances.length]).toEqual([0, 0])
    // One paint at the product of the alphas, and two in a layer.
    const one = run([HALF, ...group([fillRect(10, 10, 30, 30)])])
    expect([...shape(one), ...new Set(payloads(one.list.instances))]).toEqual([0, 1, 0, premulRgba8(0, 0.5)])
    const layer = run([HALF, ...group(TWO)])
    expect(shape(layer)).toEqual([1, 2, 0])
    // The composite reads layer 0 over the group's box, at alpha 0.5.
    const [composite] = drawsIn(layer.list, NO_SLOT)
    expect(composite![3]).toBe(LAYER_SLOT)
    const texel = instanceWords(layer.list, composite!, 4)[0]! & PAINT_TEXEL_MASK
    expect(layer.list.paints[4 * texel + 6]).toBe(128)
  })

  it('starts a non-isolated group under a soft mask with a copy of its backdrop, and an isolated one clear', () => {
    const copies = (isolated: boolean) => {
      const { list } = draw(synthetic([...softMask('Alpha', [fillRect(0, 0, 100, 100)]),
        ...group(TWO, { needsIsolation: true, isolated })]), 100, 100)
      return commandWords(list).filter((command) => command[0] === Op.Copy)
    }
    // Layer 0 is the mask, drawn first; layer 1 the group, over its box x 10-40, device y 60-90.
    expect(copies(false)).toEqual([[Op.Copy, NO_SLOT, LAYER_SLOT + 1, 10, 60, 30, 30, 0]])
    expect(copies(true)).toEqual([])
  })

  it('draws each knockout element as Erase, then Restore when not isolated, then itself, over the same instances', () => {
    for (const isolated of [false, true]) {
      const { list, notDrawn } = draw(synthetic(group(TWO, { knockout: true, isolated })), 100, 100)
      expect(notDrawn.length).toBe(0)
      // A non-isolated group's backdrop is layer 0 and its own layer 1.
      const draws = drawsIn(list, LAYER_SLOT + (isolated ? 0 : 1))
      const element = isolated ? [Mode.Erase, Mode.SourceOver] : [Mode.Erase, Mode.Restore, Mode.SourceOver]
      expect(draws.map((command) => command[6]), `isolated ${isolated}`).toEqual([...element, ...element])
      for (let e = 0; e < 2; e += 1) {
        const own = draws.slice(e * element.length, (e + 1) * element.length)
        expect(new Set(own.map((command) => `${command[1]} ${command[2]}`)).size).toBe(1)
      }
      expect(draws.filter((command) => command[6] === Mode.Restore).map((command) => command[7]))
        .toEqual(isolated ? [] : [LAYER_SLOT, LAYER_SLOT])
    }
  })

  it('draws one mask layer per soft mask and frame, which its uses share', () => {
    // Two fills share a comp; an image under a transfer has a comp of its own, over the same mask layer.
    const { list, stats } = draw(synthetic([...softMask('Alpha', [fillRect(0, 0, 50, 100)]), fillRect(10, 10, 30, 30),
      fillRect(60, 60, 80, 80), [OPS.setGState, [[['TR', [INVERT]]]]], ...image([20, 0, 0, 20, 10, 10])], { img: [10, 10] }),
    100, 100)
    expect(stats.layers).toBe(1)
    const draws = drawsIn(list, NO_SLOT)
    expect(draws.map((command) => command[5])).toEqual(draws.map(() => LAYER_SLOT))
    expect(new Set(draws.flatMap((command) => instanceWords(list, command, 5))).size).toBe(2)
    // The mask covers x 0-50: the first square is drawn, the second masked out.
    const pixels = composeList(list, [])
    expect(rgb(pixels, 100, 20, 80)).toEqual([0, 0, 0])
    expect(rgb(pixels, 100, 70, 30)).toEqual(WHITE)
  })

  it('takes a soft mask defined under hidden optional content as no mask, and draws nothing of a hidden group', () => {
    const hidden = Uint8Array.of(0)
    const [begin, ...rest] = softMask('Alpha', [fillRect(0, 0, 50, 100)])
    const unmasked = draw(synthetic([...optional([begin!, ...rest.slice(0, -1)]), rest.at(-1)!, fillRect(60, 60, 80, 80)]), 100, 100,
      [...IDENTITY], 1, hidden)
    expect([unmasked.stats.layers, unmasked.notDrawn.length]).toEqual([0, 0])
    expect(drawsIn(unmasked.list, NO_SLOT).map((command) => command[5])).toEqual([NO_SLOT])
    expect(rgb(composeList(unmasked.list, []), 100, 70, 30)).toEqual([0, 0, 0])
    const group6 = draw(synthetic(optional([HALF, ...group(TWO)])), 100, 100, [...IDENTITY], 1, hidden)
    expect([group6.stats.layers, group6.list.instances.length, group6.notDrawn.length]).toEqual([0, 0, 0])
  })

  it('reads a luminosity mask’s backdrop colour through its TR’s R map outside the mask, and gives the table its maps', () => {
    const { list } = draw(synthetic([...softMask('Luminosity', [fillRect(0, 0, 50, 100)], '#336699', INVERT),
      fillRect(10, 10, 30, 30)]), 100, 100)
    // The mask layer's own instances come first in the list.
    const texel = instanceWords(list, drawsIn(list, NO_SLOT)[0]!, 5)[0]! - 1
    const word = list.paints[4 * texel]!
    expect(word & 0xff).toBe(Comp.LuminosityMask)
    // round(0.3 · 0x33 + 0.59 · 0x66 + 0.11 · 0x99) = 92, through the map: 163.
    expect((word >>> 8) & 0xff).toBe(163)
    const table = list.paints[4 * texel + 6]! - 1
    expect(Array.from({ length: 256 }, (_, i) => list.paints[4 * table + i]! & 0xff)).toEqual(Array.from(INVERT))
  })

  it('maps a solid colour by its transfer in the worker, and gives an image’s comp the table', () => {
    const halve = Uint8Array.from({ length: 256 }, (_, i) => i >> 1)
    const tr: [number, unknown] = [OPS.setGState, [[['TR', [halve]]]]]
    const solid = draw(synthetic([tr, [OPS.setFillRGBColor, ['#ff8040']], fillRect(10, 10, 30, 30)]), 100, 100)
    expect(new Set(payloads(solid.list.instances))).toEqual(new Set([premulRgba8(0x7f4020, 1)]))
    expect(new Set(instanceWords(solid.list, drawsIn(solid.list, NO_SLOT)[0]!, 5))).toEqual(new Set([0]))
    const picture = draw(synthetic([tr, ...image([20, 0, 0, 20, 10, 30])], { img: [10, 10] }), 100, 100)
    const comp = picture.list.instances[5]!
    expect(comp).toBeGreaterThan(0)
    const table = picture.list.paints[4 * (comp - 1) + 5]! - 1
    expect(table).toBeGreaterThanOrEqual(0)
    expect(Array.from({ length: 256 }, (_, i) => picture.list.paints[4 * table + i]! & 0xff)).toEqual(Array.from(halve))
  })

  it('draws an image mask filled with a pattern through a mask layer, as one Draw with an alpha-mask comp', () => {
    const ops: [number, unknown][] = [[OPS.setFillColorN, ['Shading', 'sh', null]], [OPS.save, null],
      [OPS.transform, [20, 0, 0, 20, 10, 30]], [OPS.paintImageMaskXObject, [{ data: 'img', width: 10, height: 10 }]],
      [OPS.restore, null]]
    const { list, notDrawn, stats } = draw(synthetic(ops, { img: [10, 10] },
      { sh: ['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [0, 0], [100, 0], null, null] }), 100, 100)
    expect([notDrawn.length, stats.layers]).toEqual([0, 1])
    const mask = drawsIn(list, LAYER_SLOT)
    expect(mask.map((command) => instanceWords(list, command, 4)[0]! >>> PAINT_TYPE_SHIFT)).toEqual([PaintType.Mask])
    const target = drawsIn(list, NO_SLOT)
    expect(target.map((command) => command[5])).toEqual([LAYER_SLOT])
    const comp = instanceWords(list, target[0]!, 5)[0]!
    expect(list.paints[4 * (comp - 1)]! & Comp.AlphaMask).toBe(Comp.AlphaMask)
  })

  it('maps each channel of a solid colour by its own transfer map', () => {
    const halve = Uint8Array.from({ length: 256 }, (_, i) => i >> 1)
    const { list } = draw(synthetic([[OPS.setGState, [[['TR', [null, INVERT, halve]]]]], [OPS.setFillRGBColor, ['#ff8040']],
      fillRect(10, 10, 30, 30)]), 100, 100)
    expect(new Set(payloads(list.instances))).toEqual(new Set([premulRgba8(0xff7f20, 1)]))
  })

  it('takes a group’s box through f32 before it is floored and ceiled, as pdf.js does', () => {
    // The group's box is x 10-50, device y 50-90. Scaled by 1 + 2e-11 its far corner is 1e-9 past a whole px in
    // doubles and on it as an f32: the layer is 40 px each way, not 41.
    const s = 1 + 2e-11
    const { list } = draw(synthetic([HALF, ...group([fillRect(10, 10, 30, 30), fillRect(20, 20, 50, 50)])]), 100, 100,
      [s, 0, 0, s, 0, 0])
    expect(Array.from(list.layers)).toEqual([40, 40])
  })

  it('lets a group at alpha 0 in a knockout group take its shape out of the elements before it', () => {
    // A black square, then a group at alpha 0 over its middle: the group paints nothing, and as a knockout element it
    // still replaces what is under its shape.
    const inner = group([fillRect(15, 15, 25, 25), fillRect(15, 15, 25, 25)])
    const { list, notDrawn } = draw(synthetic(group([fillRect(10, 10, 30, 30), [OPS.setGState, [[['ca', 0]]]], ...inner],
      { knockout: true, isolated: true })), 100, 100)
    expect(notDrawn.length).toBe(0)
    const pixels = composeList(list, [])
    expect(rgb(pixels, 100, 12, 88)).toEqual([0, 0, 0])
    expect(rgb(pixels, 100, 20, 80)).toEqual(WHITE)
  })

  it('moves a pattern that fills an image mask with the mask’s canvas, by the rounding of its corner', () => {
    // The mask's device box starts at x 10.4 and pdf.js draws its canvas at 10: the pattern set on that canvas is
    // 0.4 px to the left. An axial gradient over x 20-24, read at the px centre 21.5, is at t = (21.9 - 20) / 4.
    const ops: [number, unknown][] = [[OPS.setFillColorN, ['Shading', 'sh', null]], [OPS.save, null],
      [OPS.transform, [20, 0, 0, 20, 10.4, 30]], [OPS.paintImageMaskXObject, [{ data: 'img', width: 10, height: 10 }]],
      [OPS.restore, null]]
    const { list } = draw(synthetic(ops, { img: [10, 10] },
      { sh: ['RadialAxial', 'axial', null, [[0, '#ff0000'], [1, '#0000ff']], [20, 0], [24, 0], null, null] }), 100, 100)
    const { width, height } = textureSize(10, 10)
    const pixels = composeList(list, [[{ width, height, data: new Uint8Array(4 * width * height).fill(255) }]])
    const [r, , b] = rgb(pixels, 100, 21, 60)
    // 255 × (1 - 0.475) = 134; unmoved it would be 159, and moved the other way 185.
    expect(Math.abs(r! - 134)).toBeLessThanOrEqual(6)
    expect(Math.abs(b! - 121)).toBeLessThanOrEqual(6)
  })

  it('draws a page that names a blend mode on clear paper put over white at the end, as pdf.js does', () => {
    const colour = (hex: string): [number, unknown] => [OPS.setFillRGBColor, [hex]]
    const screen: [number, unknown] = [OPS.setGState, [[['BM', 'screen']]]]
    // An opaque square, then a Screen square half over it and half over bare paper.
    const scene = synthetic([colour('#0000ff'), fillRect(10, 10, 50, 50), screen, colour('#ff0000'), fillRect(30, 10, 70, 50)])
    const { list, stats } = draw(scene, 100, 100)
    const pixels = composeList(list, [])
    // Over the blue it screens to magenta; over bare paper it has no backdrop and stays red, where white would screen to white.
    expect(rgb(pixels, 100, 40, 70)).toEqual([255, 0, 255])
    expect(rgb(pixels, 100, 60, 70)).toEqual([255, 0, 0])
    expect(rgb(pixels, 100, 80, 70)).toEqual(WHITE)
    // The page's layer and its blend backdrop; a page with no blend mode has neither.
    expect(stats.layers).toBe(2)
    expect(draw(synthetic([colour('#0000ff'), fillRect(10, 10, 50, 50)]), 100, 100).stats.layers).toBe(0)
  })

  /** A text row of em squares 40 px wide at `xs`, under an alpha soft mask of 128/255 over the page. */
  const maskedRun = (xs: number[], flags: number) => render(built((b) => {
    const mask = b.open(Kind.SoftMask, 0, { flags: 0, clip: -1, xform: b.xform(IDENTITY), d0: 0, d1: 0 })
    rectRow(b, [0, 0, 100, 100], { comp: alphas(b, 0.5, 0.5) })
    b.close(mask)
    textRow(b, b.font(fontRecord('outline', 'f')), xs.map((x) => ({ x, y: 70 })), [40, 0, 0, -40, 0, 0],
      { flags, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.2),
        comp: b.comp({ blend: 0, fillAlpha: 1, strokeAlpha: 1, mask, transfer: -1 }) })
  }))

  it('puts a run through its soft mask once: glyphs that overlap are one shape', () => {
    // Glyphs over x 20-60 and 40-80. Red at 128/255 over white; masked glyph by glyph, the overlap would be red at 3/4.
    const page = maskedRun([20, 40], Flag.Fill)
    expect(page.notDrawn.length).toBe(0)
    expect(page.stats.layers).toBe(1)
    expect(page.at(30, 50)).toEqual([255, 127, 127])
    expect(page.at(50, 50)).toEqual([255, 127, 127])
  })

  it('draws a run or a path that is filled and stroked under a soft mask into a layer of its own, masked once', () => {
    // The stroke is 8 px wide on the glyph's edge at x 20: its inner half lies over the fill. Masked once, that px is
    // the stroke's blue at 128/255 over white; masked as two paints, the fill's red would show through it.
    const run = maskedRun([20], Flag.Fill | Flag.Stroke)
    expect([run.notDrawn.length, run.stats.layers]).toEqual([0, 2])
    expect(run.at(22, 50)).toEqual([127, 127, 255])
    expect(run.at(40, 50)).toEqual([255, 127, 127])
    // The same for a path painted with B: a square over x 30-70, its stroke 16 wide.
    const square = new Float32Array([0, 30, 30, 1, 70, 30, 1, 70, 70, 1, 30, 70, 4])
    const path = draw(synthetic([...softMask('Alpha', [HALF, fillRect(0, 0, 100, 100)]), [OPS.setGState, [[['ca', 1]]]],
      [OPS.setFillRGBColor, ['#ff0000']], [OPS.setStrokeRGBColor, ['#0000ff']], [OPS.setLineWidth, [16]],
      [OPS.constructPath, [OPS.fillStroke, [square], new Float32Array([30, 30, 70, 70])]]]), 100, 100)
    expect([path.notDrawn.length, path.stats.layers]).toEqual([0, 2])
    const pixels = composeList(path.list, [])
    expect(rgb(pixels, 100, 34, 50)).toEqual([127, 127, 255])
    expect(rgb(pixels, 100, 50, 50)).toEqual([255, 127, 127])
    // With no mask the two paints go straight to the target.
    const bare = draw(synthetic([[OPS.setLineWidth, [16]], [OPS.constructPath, [OPS.fillStroke, [square],
      new Float32Array([30, 30, 70, 70])]]]), 100, 100)
    expect(bare.stats.layers).toBe(0)
  })

  it('blends a filled and stroked path in a knockout group once, as the one element it is', () => {
    // An isolated knockout group has no backdrop, so under Multiply the element is its own colours: the stroke's inner
    // half is the stroke over the fill. Blended as two paints, the stroke would multiply the fill there.
    const square = new Float32Array([0, 30, 30, 1, 70, 30, 1, 70, 70, 1, 30, 70, 4])
    const scene = synthetic(group([[OPS.setGState, [[['BM', 'multiply']]]], [OPS.setFillRGBColor, ['#ff8080']],
      [OPS.setStrokeRGBColor, ['#8080ff']], [OPS.setLineWidth, [16]],
      [OPS.constructPath, [OPS.fillStroke, [square], new Float32Array([30, 30, 70, 70])]]], { knockout: true, isolated: true }))
    const { list, notDrawn } = draw(scene, 100, 100)
    expect([notDrawn.length, commandsError(list)]).toEqual([0, null])
    // Layer 0 is the page's, layer 1 the group, layer 2 the path's own, layer 3 the group's blend backdrop: one
    // element of one Draw.
    expect(drawsIn(list, LAYER_SLOT + 2).map((command) => command[6])).toEqual([Mode.SourceOver])
    expect(drawsIn(list, LAYER_SLOT + 1).map((command) => [command[3], command[6]])).toEqual([[LAYER_SLOT + 2, Mode.Erase],
      [LAYER_SLOT + 2, 1]])
    const pixels = composeList(list, [])
    expect(rgb(pixels, 100, 34, 50)).toEqual([128, 128, 255])
    expect(rgb(pixels, 100, 50, 50)).toEqual([255, 128, 128])
    expect(rgb(pixels, 100, 10, 50)).toEqual(WHITE)
  })

  it('draws a blended run in mode 2 as all its fills, then all its strokes, and a Normal one glyph by glyph', () => {
    const run = (blend: number) => render(built((b) => {
      textRow(b, b.font(fontRecord('outline', 'f')), [10, 26, 42, 58, 74].map((x) => ({ x, y: 60 })), [12, 0, 0, -12, 0, 0],
        { flags: Flag.Fill | Flag.Stroke, clip: -1, fill: b.solid(RED), stroke: b.solid(BLUE), style: strokeStyle(b, 0.1),
          comp: b.comp({ blend, fillAlpha: 1, strokeAlpha: 1, mask: -1, transfer: -1 }) })
    }))
    /** How many runs of one payload the solid instances make: a page with a blend has its layer's instances after them. */
    const runs = (instances: Uint32Array) => payloads(instances).filter((_, n) => instances[INSTANCE_WORDS * n + 4] === 0)
      .filter((word, n, all) => n === 0 || word !== all[n - 1]).length
    const blended = run(1)
    // In the page's layer.
    expect(drawsIn(blended.list, LAYER_SLOT).map((command) => command[6])).toEqual([1, 1])
    expect(runs(blended.list.instances)).toBe(2)
    expect(runs(run(0).list.instances)).toBe(10)
  })
})

describe('runRegion paints', () => {
  const RED_TO_BLUE = [[0, '#ff0000'], [1, '#0000ff']]
  const shaded = (ir: unknown[], ops: [number, unknown][]) =>
    draw(synthetic([[OPS.setFillColorN, ['Shading', 'sh', null]], ...ops], {}, { sh: ir }), 100, 100)
  const shFill = (ir: unknown[]) => draw(synthetic([[OPS.shadingFill, ['sh']]], {}, { sh: ir }), 100, 100)

  it('draws a radial whose circles do not contain each other as two gradients, the reversed one first', () => {
    const { list, notDrawn } = shFill(['RadialAxial', 'radial', null, RED_TO_BLUE, [30, 50], [70, 50], 10, 20])
    expect(notDrawn.length).toBe(0)
    // The two paints differ in no Draw word, so they join one Draw: their order is the instances'.
    const paints = [...new Set(drawsIn(list, NO_SLOT).flatMap((command) => instanceWords(list, command, 4)))]
    expect(paints.map((word) => word >>> PAINT_TYPE_SHIFT)).toEqual([PaintType.RadialGradient, PaintType.RadialGradient])
    const firstStop = (word: number) => list.paints[4 * ((word & PAINT_TEXEL_MASK) + GRADIENT_TEXELS) + 1]
    // rgba8 with r low: the reversed gradient starts at blue.
    expect(paints.map(firstStop)).toEqual([0xffff0000, 0xff0000ff])
  })

  it('draws such a radial as a fill pattern into one layer, which is then one paint at the alpha, as pdf.js’s raster pattern is', () => {
    const conic = ['RadialAxial', 'radial', null, RED_TO_BLUE, [30, 50], [70, 50], 10, 20]
    const { list, notDrawn } = shaded(conic, [HALF, fillRect(0, 0, 100, 100)])
    expect([Array.from(list.layers), notDrawn.length]).toEqual([[100, 100], 0])
    // Both gradients in the layer at full opacity, the reversed one first.
    const inside = [...new Set(drawsIn(list, LAYER_SLOT).flatMap((command) => instanceWords(list, command, 4)))]
    expect(inside.map((word) => word >>> PAINT_TYPE_SHIFT)).toEqual([PaintType.RadialGradient, PaintType.RadialGradient])
    expect(inside.map((word) => list.paints[4 * (word & PAINT_TEXEL_MASK) + 6]! & 0xff)).toEqual([255, 255])
    // The target takes the layer once, at 0.5.
    const [composite, ...rest] = drawsIn(list, NO_SLOT)
    expect([rest.length, composite![3]]).toEqual([0, LAYER_SLOT])
    expect(list.paints[4 * (instanceWords(list, composite!, 4)[0]! & PAINT_TEXEL_MASK) + 6]).toBe(128)
    // An sh of it is two paints, so a group at 0.5 that holds it alone is a layer; an sh of one gradient is drawn in place.
    const inGroup = (ir: unknown[]) => draw(synthetic([HALF, ...group([[OPS.shadingFill, ['sh']]])], {}, { sh: ir }), 100, 100).stats.layers
    expect(inGroup(conic)).toBe(1)
    expect(inGroup(['RadialAxial', 'axial', null, RED_TO_BLUE, [30, 50], [70, 50], 0, 0])).toBe(0)
  })

  it('cuts by the BBox for sh and on pdf.js’s raster path, and not on its origin-based path', () => {
    const at = (r: ReturnType<typeof shFill>, x: number) => rgb(composeList(r.list, []), 100, x, 50)
    const box = [0, 0, 50, 100]
    expect(at(shFill(['RadialAxial', 'axial', box, RED_TO_BLUE, [0, 0], [100, 0], null, null]), 75)).toEqual(WHITE)
    const fill = (p0: [number, number]) => shaded(['RadialAxial', 'axial', box, RED_TO_BLUE, p0, [100, 0], null, null],
      [fillRect(0, 0, 100, 100)])
    expect(at(fill([10, 0]), 75)).toEqual(WHITE)
    expect(at(fill([10, 0]), 25)).not.toEqual(WHITE)
    expect(at(fill([0, 0]), 75)).not.toEqual(WHITE)
  })

  it('cuts a gradient stroke on the raster path by pdf.js’s stroke box: the larger scale pads x, the smaller y', () => {
    // A vertical line at x 20 from y 40 to 60, 10 wide, under scale(2, 1): ink at device x 30-50. The box pads the
    // line's device x 40 by 2 × 5 each way, so it keeps it all; padded by 1 × 5 it would cut x 30-35 and 45-50.
    const line = new Float32Array([0, 20, 40, 1, 20, 60])
    const { list } = draw(synthetic([[OPS.transform, [2, 0, 0, 1, 0, 0]], [OPS.setLineWidth, [10]],
      [OPS.setStrokeColorN, ['Shading', 'sh', null]], [OPS.constructPath, [OPS.stroke, [line], new Float32Array([20, 40, 20, 60])]]],
    {}, { sh: ['RadialAxial', 'axial', null, RED_TO_BLUE, [10, 0], [100, 0], null, null] }), 100, 100)
    const pixels = composeList(list, [])
    expect([32, 48].map((x) => rgb(pixels, 100, x, 50)).some((value) => value.join() === WHITE.join())).toBe(false)
    expect([28, 52].map((x) => rgb(pixels, 100, x, 50))).toEqual([WHITE, WHITE])
  })

  it('draws a mesh into a layer over the painted part of its bounds, with a Background only for a fill', () => {
    const mesh = ['Mesh', 4, Float32Array.of(20, 20, 60, 20, 20, 60), Uint8Array.of(255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255), 3,
      [20, 20, 60, 60], null, [255, 255, 0]]
    // Bounds x 20-60, device y 40-80: 40 px each way.
    const fill = shaded(mesh, [fillRect(0, 0, 100, 100)])
    expect([Array.from(fill.list.layers), fill.list.mesh.length / MESH_WORDS, fill.notDrawn.length]).toEqual([[40, 40], 9, 0])
    const sh = shFill(mesh)
    expect([Array.from(sh.list.layers), sh.list.mesh.length / MESH_WORDS]).toEqual([[40, 40], 3])
  })

  it('paints a mesh nowhere past its bounds, at a lower resolution too', () => {
    const mesh = ['Mesh', 4, Float32Array.of(10, 10, 90, 10, 10, 90), Uint8Array.of(255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255), 3,
      [10, 10, 90, 90], null, [255, 255, 0]]
    // Three page-size layers leave 40 000 bytes: the mesh's 80 x 80 layer, 25 600, is over half of them and is drawn at 1/2.
    const full = group([fillRect(0, 0, 100, 100), fillRect(0, 0, 100, 100)])
    const before: [number, unknown][] = [HALF, ...full, ...full, ...full]
    const scene = synthetic([...before, [OPS.setFillColorN, ['Shading', 'sh', null]], fillRect(0, 0, 100, 100)], {}, { sh: mesh })
    const { list, stats } = draw(scene, 100, 100)
    expect([Array.from(list.layers.subarray(6)), stats.reduced]).toEqual([[40, 40], 1])
    const pixels = composeList(list, [])
    const bare = composeList(draw(synthetic(before), 100, 100).list, [])
    // Left of, above and below the bounds the page is as it was; inside them the Background shows.
    for (const [x, y] of [[5, 50], [95, 50], [50, 5], [50, 95], [9, 9]] as const) {
      expect(rgb(pixels, 100, x, y), `${x}, ${y}`).toEqual(rgb(bare, 100, x, y))
    }
    expect(rgb(pixels, 100, 80, 20)).not.toEqual(rgb(bare, 100, 80, 20))
  })

  /** A coloured or uncoloured tiling pattern of one `cell` square (the cell's own ops), `step` apart, under `matrix`. */
  const tiling = (cell: [number, unknown][], step: number, matrix: Mat6 | null, color: string | null = null) =>
    [OPS.setFillColorN, ['TilingPattern', color, { fnArray: cell.map(([fn]) => fn), argsArray: cell.map(([, args]) => args) },
      matrix, [0, 0, step, step], step, step, color === null ? 1 : 2, 1, false]] as [number, unknown]
  const RED_CELL: [number, unknown][] = [[OPS.setFillRGBColor, ['#ff0000']], fillRect(0, 0, 2, 2)]

  it('sizes a cell layer at ceil(step × the f32 scales of the pattern matrix and the base), and a window when smaller', () => {
    const layers = (step: number, matrix: Mat6 | null, rect = fillRect(0, 0, 100, 100)) =>
      Array.from(draw(synthetic([tiling(RED_CELL, step, matrix), rect]), 100, 100).list.layers)
    expect(layers(10, [0.5, 0, 0, 0.5, 0, 0])).toEqual([5, 5])
    // 0.1 as an f32 is a little over: ceil(10 × 0.1f) is 2, where the double product rounds up to 1.
    expect(layers(10, [0.1, 0, 0, 0.1, 0, 0])).toEqual([2, 2])
    // pdf.js multiplies the matrix's sorted scales into the base's: (1, 0.5) of a quarter-turned scale(1, 0.5), into
    // (2, 1) of a form's scale(2, 1). The product's own scales would be (1, 1).
    const form = Array.from(draw(synthetic([[OPS.paintFormXObjectBegin, [[2, 0, 0, 1, 0, 0], null]],
      tiling(RED_CELL, 10, [0, 1, -0.5, 0, 0, 0]), fillRect(0, 0, 50, 100), [OPS.paintFormXObjectEnd, null]]), 100, 100).list.layers)
    expect(form).toEqual([20, 5])
    // A 10 px square against a 60 px period: the window it reaches, with a texel of margin each side.
    const [w, h] = layers(60, null, fillRect(20, 20, 30, 30))
    expect(w).toBeGreaterThanOrEqual(10)
    expect(w).toBeLessThanOrEqual(13)
    expect(h).toBe(w)
  })

  it('draws a cell wider than its step at the BBox’s whole-px scale, and folds it into the period in ascending order', () => {
    const cellFill = (bbox: number[], cell: [number, unknown][]) => {
      const pattern: [number, unknown] = [OPS.setFillColorN, ['TilingPattern', null, { fnArray: cell.map(([fn]) => fn),
        argsArray: cell.map(([, args]) => args) }, null, bbox, 12, 12, 1, 1, false]]
      const { list, notDrawn } = draw(synthetic([pattern, fillRect(0, 0, 100, 100)]), 100, 100)
      expect([Array.from(list.layers), notDrawn.length]).toEqual([[12, 12], 0])
      return composeList(list, [])
    }
    // A BBox 15.5 wide is drawn 16 px wide, so a bar over its right half is texels 8-16: columns 8-11, and 0-3 of the
    // next period. At the step's scale it would be 7.75-15.5, which leaves columns 7 and 3 part red.
    const wide = cellFill([0, 0, 15.5, 12], [[OPS.setFillRGBColor, ['#ff0000']], fillRect(7.75, 0, 15.5, 12)])
    expect([3, 4, 7, 8].map((x) => rgb(wide, 100, x, 50))).toEqual([[255, 0, 0], WHITE, WHITE, [255, 0, 0]])
    // A BBox 18 tall, red below 9 and blue above: each period's first 6 rows hold the cell before's blue top and its
    // own red bottom, which is drawn later. Texel row t is device row 99 - t.
    const tall = cellFill([0, 0, 12, 18], [[OPS.setFillRGBColor, ['#ff0000']], fillRect(0, 0, 12, 9),
      [OPS.setFillRGBColor, ['#0000ff']], fillRect(0, 9, 12, 18)])
    expect([97, 92, 89].map((y) => rgb(tall, 100, 5, y))).toEqual([[255, 0, 0], [255, 0, 0], [0, 0, 255]])
  })

  it('fills an upscaled image mask from a cell layer read nearest, cut at the mask’s own fractional edge', () => {
    // A 2 × 2 mask 20.5 px wide at x 10 (y 50-70 on the page): pdf.js's canvas is 21 px, at 10-31, its smoothing is off (10.25 px per texel),
    // and its source-in fillRect covers x 10-30.5, so column 30 is half red (B 10240-10250).
    const ops: [number, unknown][] = [tiling([[OPS.setFillRGBColor, ['#ff0000']], fillRect(0, 0, 10, 10)], 10, null),
      [OPS.save, null], [OPS.transform, [20.5, 0, 0, 20, 10, 30]],
      [OPS.paintImageMaskXObject, [{ data: 'img', width: 2, height: 2 }]], [OPS.restore, null]]
    const { list, notDrawn } = draw(synthetic(ops, { img: [2, 2] }), 100, 100)
    expect(notDrawn.length).toBe(0)
    expect(drawsIn(list, NO_SLOT).map((command) => command[4])).toEqual([Filter.Repeat])
    const { width, height } = textureSize(2, 2)
    const pixels = composeList(list, [[{ width, height, data: new Uint8Array(4 * width * height).fill(255) }]])
    expect(rgb(pixels, 100, 29, 60)).toEqual([255, 0, 0])
    const [, g] = rgb(pixels, 100, 30, 60)
    expect(g).toBeGreaterThan(100)
    expect(g).toBeLessThan(155)
    expect(rgb(pixels, 100, 31, 60)).toEqual(WHITE)
  })

  it('draws an uncoloured cell in its pattern’s colour, a cell layer per fill, and a nested cell before its user', () => {
    const uncoloured = draw(synthetic([tiling([fillRect(0, 0, 10, 10)], 10, null, '#00ff00'), fillRect(0, 0, 100, 100)]), 100, 100)
    expect(rgb(composeList(uncoloured.list, []), 100, 5, 95)).toEqual([0, 255, 0])
    const twice = draw(synthetic([tiling(RED_CELL, 10, null), fillRect(0, 0, 40, 40), fillRect(60, 60, 100, 100)]), 100, 100)
    expect(twice.stats.layers).toBe(2)
    const nested = draw(synthetic([tiling([tiling(RED_CELL, 4, null), fillRect(0, 0, 10, 10)], 10, null),
      fillRect(0, 0, 100, 100)]), 100, 100)
    const frames = commandWords(nested.list).filter((command) => command[0] === Op.Frame).map((command) => command[1])
    // The outer cell's layer opens first, as layer 0; the inner one's pass comes before the outer's, which samples it.
    expect(frames).toEqual([LAYER_SLOT + 1, LAYER_SLOT, NO_SLOT])
  })
})

describe('runRegion under the job’s bound', () => {
  /** A group at ca 0.5 holding two copies of the square (x0, y0)-(x1, y1), so it is drawn into a layer. */
  const layered = (x0: number, y0: number, x1: number, y1: number, flags = {}) =>
    group([fillRect(x0, y0, x1, y1), fillRect(x0, y0, x1, y1)], flags)
  const FULL = layered(0, 0, 100, 100)
  const lastGroup = (scene: PageScene) => scene.obj.kind.lastIndexOf(Kind.Group)

  it('gives a layer at most half of the bytes still free, at the largest scale that keeps to it, and records one that fits at no scale', () => {
    // 4 × 40 000 bytes. Three whole layers leave 40 000; then 1/2 (10 000 of the 20 000 allowed), 1/2, 1/2, 1/4, 1/4.
    const eight = draw(synthetic([HALF, ...Array.from({ length: 8 }, () => FULL).flat()]), 100, 100)
    expect([Array.from(eight.list.layers), eight.stats.reduced, eight.notDrawn.length])
      .toEqual([[100, 100, 100, 100, 100, 100, 50, 50, 50, 50, 50, 50, 25, 25, 25, 25], 5, 0])
    expect(eight.stats.layerBytes).toBeLessThanOrEqual(LAYER_FACTOR * 4 * 100 * 100)
    const composite = drawsIn(eight.list, NO_SLOT).find((command) => command[3] === LAYER_SLOT + 3)!
    expect(composite[4]).toBe(Filter.Linear)
    const texel = instanceWords(eight.list, composite, 4)[0]! & PAINT_TEXEL_MASK
    const uv = Array.from(new Float32Array(eight.list.paints.buffer, eight.list.paints.byteOffset + 16 * texel, 6))
    expect(uv.map((v) => v + 0)).toEqual([0.5 / 50, 0, 0, 0.5 / 50, 0, 0].map(Math.fround))
    // A small layer first, and the third page-size layer is over half of what is left: it is drawn at 1/2.
    const small = draw(synthetic([HALF, ...layered(0, 0, 10, 10), ...FULL, ...FULL, ...FULL]), 100, 100)
    expect(Array.from(small.list.layers)).toEqual([10, 10, 100, 100, 100, 100, 50, 50])
    // After eleven, 1 148 bytes are free: a twelfth is 676 bytes at 1/8, over half of them, and adds no instances.
    const eleven = synthetic([HALF, ...Array.from({ length: 11 }, () => FULL).flat()])
    const twelve = synthetic([HALF, ...Array.from({ length: 12 }, () => FULL).flat()])
    const result = draw(twelve, 100, 100)
    expect(Array.from(result.notDrawn)).toEqual([lastGroup(twelve), NotDrawn.GroupLayer])
    expect(result.list.instances.length).toBe(draw(eleven, 100, 100).list.instances.length)
  })

  it('never reduces a copy-backed layer, which may take all that is free', () => {
    // After three full layers 40 000 bytes are free: a 100 x 60 group is over half of them and is drawn at 1/2.
    const plain = draw(synthetic([HALF, ...FULL, ...FULL, ...FULL, ...layered(0, 0, 100, 60)]), 100, 100)
    expect([Array.from(plain.list.layers.subarray(6)), plain.stats.reduced, plain.notDrawn.length]).toEqual([[50, 30], 1, 0])
    // An isolated knockout group's layer is whole or nothing: the page-size one takes the 40 000.
    const whole = draw(synthetic([HALF, ...FULL, ...FULL, ...FULL, ...layered(0, 0, 100, 100, { knockout: true, isolated: true })]),
      100, 100)
    expect([Array.from(whole.list.layers.subarray(6)), whole.stats.reduced, whole.notDrawn.length]).toEqual([[100, 100], 0, 0])
    // A 100 x 60 knockout group that is not isolated takes a backdrop copy of 24 000 and a layer as large, which the
    // copy is read against at full resolution: 48 000 do not fit.
    const scene = synthetic([HALF, ...FULL, ...FULL, ...FULL, ...layered(0, 0, 100, 60, { knockout: true })])
    const refused = draw(scene, 100, 100)
    expect(Array.from(refused.notDrawn)).toEqual([lastGroup(scene), NotDrawn.GroupLayer])
    // The copy is not made for a layer that will not fit beside it.
    expect([refused.stats.layers, refused.stats.copies]).toEqual([3, 0])
  })

  it('draws nothing of a knockout element whose blend does not fit, its erase included', () => {
    // 252 passes of chained blends in the page's layer, which owes a pass as the target does, then an isolated
    // knockout group: its layer's pass, one more for the red element's blend, and none for the green one's.
    const multiply: [number, unknown] = [OPS.setGState, [[['BM', 'multiply']]]]
    const scene = synthetic([multiply, ...Array.from({ length: 252 }, () => fillRect(10, 10, 30, 30)),
      [OPS.setGState, [[['BM', 'normal']]]],
      ...group([fillRect(40, 40, 80, 80), multiply, fillRect(50, 50, 70, 70), fillRect(60, 60, 90, 90)], { knockout: true, isolated: true })])
    const { list, notDrawn, stats } = draw(scene, 100, 100)
    expect(commandsError(list)).toBeNull()
    expect(stats.passes).toBe(MAX_PASSES)
    expect(Array.from(notDrawn)).toEqual([scene.obj.kind.lastIndexOf(Kind.Path), NotDrawn.Blend])
    // Layer 0 is the page's, layer 1 its backdrop, layer 2 the group: the blue and the red element, and no third erase.
    expect(drawsIn(list, LAYER_SLOT + 2).map((command) => command[6])).toEqual([Mode.Erase, Mode.SourceOver, Mode.Erase, 1])
  })

  it('records a soft mask that fits at no scale against every row it masks, which draw nothing', () => {
    // Eleven page-size layers leave too little for a twelfth at 1/8.
    const full = [HALF, ...Array.from({ length: 11 }, () => FULL).flat(), [OPS.setGState, [[['ca', 1]]]]] as [number, unknown][]
    const scene = synthetic([...full, ...softMask('Alpha', [fillRect(0, 0, 100, 100)]), fillRect(10, 10, 30, 30),
      fillRect(60, 60, 80, 80)])
    const { notDrawn, list } = draw(scene, 100, 100)
    const paths = [...scene.obj.kind.keys()].filter((row) => scene.obj.kind[row] === Kind.Path).slice(-2)
    expect(Array.from(notDrawn)).toEqual(paths.flatMap((row) => [row, NotDrawn.SoftMask]))
    expect(list.instances.length).toBe(draw(synthetic(full), 100, 100).list.instances.length)
  })

  it('keeps 300 overlapping blends within the pass cap, recording Blend for those past it', () => {
    const blends = draw(synthetic([[OPS.setGState, [[['BM', 'multiply']]]],
      ...Array.from({ length: 300 }, () => fillRect(10, 10, 30, 30))]), 100, 100)
    expect(blends.stats.passes).toBeLessThanOrEqual(MAX_PASSES)
    expect(commandsError(blends.list)).toBeNull()
    const reasons = Array.from(blends.notDrawn).filter((_, n) => n % 2 === 1)
    expect(new Set(reasons)).toEqual(new Set([NotDrawn.Blend]))
    // The Draws are in the page's layer; the target takes that layer alone.
    expect(reasons.length + drawsIn(blends.list, LAYER_SLOT).length).toBe(300)
    expect(drawsIn(blends.list, NO_SLOT).map((command) => command[3])).toEqual([LAYER_SLOT])
  })
})
