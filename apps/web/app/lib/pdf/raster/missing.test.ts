import { describe, expect, it } from 'vitest'
import { apply, multiply, type Mat6 } from '../scene/matrix.ts'
import { composeList } from './compose.ts'
import { ListBuilder } from './encode.ts'
import { boxPainter, coverageStrips, fontString, inkBox, MAX_FONT_PX, MIN_FONT_PX, missingPlacement } from './missing.ts'
import { Filter, NO_SLOT, type GlyphMetrics, type GlyphPainter } from './protocol.ts'
import { Stream } from './stream.ts'
import { SENTINEL_X, Strips } from './strips.ts'

const CSS = 'normal normal "g_d0_f1", sans-serif'
const BLACK = 0xff00_0000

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

/** `em`, metrics per em, at `size` px: measureText's grow in proportion to the size. */
function scaled(em: GlyphMetrics, size: number): GlyphMetrics {
  return { width: em.width * size, left: em.left * size, right: em.right * size, ascent: em.ascent * size, descent: em.descent * size }
}

/** A painter that records each `measure` and never draws. */
function recorder(aa: boolean, em: GlyphMetrics): { painter: GlyphPainter; calls: [string, string, number][] } {
  const calls: [string, string, number][] = []
  const painter: GlyphPainter = {
    aa,
    measure(text, css, size) {
      calls.push([text, css, size])
      return scaled(em, size)
    },
    draw() {
      throw new Error('missingPlacement never draws')
    },
  }
  return { painter, calls }
}

function rotation(degrees: number, e = 0, f = 0): Mat6 {
  const r = degrees * Math.PI / 180
  return [Math.cos(r), Math.sin(r), -Math.sin(r), Math.cos(r), e, f]
}

function expectMatrix(actual: Readonly<Mat6>, expected: Readonly<Mat6>): void {
  for (let i = 0; i < 6; i += 1) {
    expect(actual[i], `entry ${i}`).toBeCloseTo(expected[i]!, 9)
  }
}

interface PdfjsGlyph { width: number; vmetric: readonly [number, number, number]; isRotated: boolean }

/**
 * pdf.js's showText for one glyph, transcribed here on its own from build/pdf.mjs 11348-11386 as the oracle.
 * `ctx` is the canvas transform once showText has set up text space (its scale(textHScale, ∓1) and
 * scale(fontSizeScale), B 11283-11301), and `x` the pen position along the run. Returns the matrix that
 * `fillText(character, scaledX, scaledY)` draws font px through, and the glyph's origin in `ctx`'s space before
 * any rotation.
 */
function pdfjsShowGlyph(ctx: Readonly<Mat6>, glyph: PdfjsGlyph, x: number, vertical: boolean, remeasure: boolean,
  aa: boolean, fontSize: number, fontSizeScale: number, fm0: number, measureText: () => GlyphMetrics):
  { fillText: Mat6; origin: [number, number] } {
  let transform: Mat6 = [...ctx]
  const widthAdvanceScale = fontSize * fm0
  let scaledX: number
  let scaledY: number
  let measure: GlyphMetrics | undefined
  let width = glyph.width
  if (vertical) {
    const vmetric = glyph.vmetric
    const vx = -vmetric[1] * widthAdvanceScale
    const vy = vmetric[2] * widthAdvanceScale
    width = -vmetric[0]
    scaledX = vx / fontSizeScale
    scaledY = (x + vy) / fontSizeScale
  } else {
    scaledX = x / fontSizeScale
    scaledY = 0
  }
  const origin: [number, number] = [scaledX, scaledY]
  if (vertical && glyph.isRotated) {
    measure = measureText()
    const glyphScale = widthAdvanceScale / fontSizeScale
    const halfWidth = glyph.width / 2 * glyphScale
    const centerX = scaledX + halfWidth
    scaledX = scaledY - (880 - 1000 / 2) * glyphScale - halfWidth
    scaledY = (measure.ascent - measure.descent) / 2 - centerX
    // ctx.rotate(Math.PI / 2).
    transform = multiply(transform, [Math.cos(Math.PI / 2), Math.sin(Math.PI / 2), -Math.sin(Math.PI / 2), Math.cos(Math.PI / 2), 0, 0])
  }
  const glyphWidth = glyph.isRotated ? glyph.width : width
  if ((remeasure || glyph.isRotated) && glyphWidth > 0) {
    measure ??= measureText()
    const measuredWidth = measure.width * 1000 / fontSize * fontSizeScale
    if (glyphWidth < measuredWidth && aa) {
      const characterScaleX = glyphWidth / measuredWidth
      transform = multiply(transform, [characterScaleX, 0, 0, 1, 0, 0])
      scaledX /= characterScaleX
    } else if (glyphWidth !== measuredWidth) {
      scaledX += (glyphWidth - measuredWidth) / 2000 * fontSize / fontSizeScale
    }
  }
  return { fillText: multiply(transform, [1, 0, 0, 1, scaledX, scaledY]), origin }
}

/**
 * One glyph through the oracle and through missingPlacement. The page's text space is a rotation scaled by `zoom`,
 * so the device em is `zoom` times the font size, and the font size the painter is asked for must be pdf.js's
 * browser font size, the font size held to 16-100 px, whatever the zoom.
 */
function againstPdfjs(glyph: PdfjsGlyph, vertical: boolean, remeasure: boolean, aa: boolean, fontSize: number,
  em: GlyphMetrics, zoom = 1): { placed: Mat6; oracle: Mat6; calls: number } {
  const fm0 = 0.001
  const fontSizeScale = fontSize / Math.min(Math.max(fontSize, MIN_FONT_PX), MAX_FONT_PX)
  const browserFontSize = fontSize / fontSizeScale
  const ctx = multiply(multiply(rotation(25, 300, 200), [zoom, 0, 0, zoom, 0, 0]), [fontSizeScale, 0, 0, fontSizeScale, 0, 0])
  const { fillText, origin } = pdfjsShowGlyph(ctx, glyph, 12.5, vertical, remeasure, aa, fontSize, fontSizeScale, fm0,
    () => scaled(em, browserFontSize))
  // The glyph's em space, y up, at its origin: one em is browserFontSize units of `ctx` after its scale.
  const u = multiply(ctx, [browserFontSize, 0, 0, -browserFontSize, origin[0], origin[1]])
  const { painter, calls } = recorder(aa, em)
  const placed = missingPlacement(u, fontSize, vertical && !glyph.isRotated ? -glyph.vmetric[0] : glyph.width, fm0,
    glyph.isRotated, remeasure, painter, 'A', CSS)
  expect(placed.size).toBe(browserFontSize)
  return { placed: placed.matrix, oracle: fillText, calls: calls.length }
}

describe('a glyph with no outline: its placement', () => {
  it('takes the font size clamped to 16..100 px as its size, whatever the device em, and measures once at it', () => {
    // [Tf, device em, size]: setFont's browserFontSize, from the Tf size alone. Tf 12 at 160 px per em is fixture
    // text p1 at 500 %, drawn by pdf.js at 16 px scaled by 10, not at 100 px scaled by 1.6.
    for (const [fontSize, em, size] of [[12, 160, 16], [9, 9, 16], [40, 9, 40], [40, 300, 40], [300, 40, 100]] as const) {
      // A horizontal scale of 1.5 (Tz 150) as well: no axis of the device em matters.
      const u = multiply(rotation(30, 70, 90), [em, 0, 0, -em / 1.5, 0, 0])
      const { painter, calls } = recorder(true, { width: 0.6, left: 0, right: 0.6, ascent: 0.7, descent: 0.2 })
      const placed = missingPlacement(u, fontSize, 600, 0.001, false, false, painter, 'g', CSS)
      expect(placed.size, `Tf ${fontSize} at ${em} px per em`).toBe(size)
      expect(calls).toEqual([['g', CSS, placed.size]])
      expect(placed.metrics.width).toBeCloseTo(0.6 * placed.size, 9)
    }
    expect([MIN_FONT_PX, MAX_FONT_PX]).toEqual([16, 100])
  })

  it('maps font px, y down, to target px through the glyph\'s em space at every size', () => {
    for (const em of [9, 40, 300]) {
      const u = multiply(rotation(-20, 55.25, 81.5), [1.2 * em, 0.1 * em, 0, -em, 0, 0])
      const { painter } = recorder(true, { width: 0.6, left: 0, right: 0.6, ascent: 0.7, descent: 0.2 })
      const { matrix, size } = missingPlacement(u, 12, 600, 0.001, false, false, painter, 'g', CSS)
      for (const [fx, fy, ex, ey] of [[0, 0, 0, 0], [size, 0, 1, 0], [0, size, 0, -1], [size, -size, 1, 1]] as const) {
        const [x, y] = apply(matrix, fx, fy)
        const [x2, y2] = apply(u, ex, ey)
        expect(x).toBeCloseTo(x2, 9)
        expect(y).toBeCloseTo(y2, 9)
      }
    }
  })

  it('squeezes or shifts a remeasured glyph to its PDF width, as pdf.js does (B 11370-11386)', () => {
    // 40 px per em, the page y down: font px are target px moved to the origin (100, 50).
    const u: Mat6 = [40, 0, 0, -40, 100, 50]
    // The system font's glyph is 600 thousandths of an em wide.
    const em = { width: 0.6, left: 0.05, right: 0.55, ascent: 0.7, descent: 0.2 }
    const place = (width: number, aa: boolean, remeasure = true) => {
      const { painter, calls } = recorder(aa, em)
      const placed = missingPlacement(u, 40, width, 0.001, false, remeasure, painter, 'g', CSS)
      expect(calls.length).toBe(1)
      return placed.matrix
    }
    // Narrower, antialiased: squeezed by 500/600 about the origin.
    expectMatrix(place(500, true), [5 / 6, 0, 0, 1, 100, 50])
    // Narrower, not antialiased: moved by (500 - 600)/2000 em.
    expectMatrix(place(500, false), [1, 0, 0, 1, 98, 50])
    // Wider: moved by (700 - 600)/2000 em, antialiased or not.
    expectMatrix(place(700, true), [1, 0, 0, 1, 102, 50])
    expectMatrix(place(700, false), [1, 0, 0, 1, 102, 50])
    // The same width, a width of 0, and a font pdf.js does not remeasure: left alone.
    expectMatrix(place(600, true), [1, 0, 0, 1, 100, 50])
    expectMatrix(place(0, true), [1, 0, 0, 1, 100, 50])
    expectMatrix(place(500, true, false), [1, 0, 0, 1, 100, 50])

    // The same cases on a rotated page and against pdf.js's own steps.
    for (const [width, aa] of [[500, true], [500, false], [700, true], [600, true], [0, true]] as const) {
      for (const [fontSize, zoom] of [[40, 1], [12, 13.3], [150, 0.4]] as const) {
        const { placed, oracle, calls } = againstPdfjs({ width, vmetric: [-1000, 300, 880], isRotated: false }, false, true, aa,
          fontSize, em, zoom)
        expectMatrix(placed, oracle)
        expect(calls).toBe(1)
      }
    }
  })

  it('centres a rotated vertical glyph as pdf.js does (B 11355-11365), and remeasures it', () => {
    const glyph: PdfjsGlyph = { width: 960, vmetric: [-1000, 480, 880], isRotated: true }
    for (const [fontSize, zoom] of [[40, 1], [300, 1], [10, 6.5]] as const) {
      // Measured narrower than 960, wider, and wider without antialiasing.
      for (const [width, aa] of [[0.9, true], [1.1, true], [1.1, false]] as const) {
        const em = { width, left: 0.02, right: width - 0.03, ascent: 0.75, descent: 0.12 }
        // The text is not remeasured: the rotation alone measures it.
        const { placed, oracle, calls } = againstPdfjs(glyph, true, false, aa, fontSize, em, zoom)
        expectMatrix(placed, oracle)
        expect(calls).toBe(1)
      }
    }
    // A rotated glyph with no width is centred and not remeasured.
    const em = { width: 0.9, left: 0, right: 0.9, ascent: 0.75, descent: 0.12 }
    const { placed, oracle } = againstPdfjs({ width: 0, vmetric: [-1000, 0, 880], isRotated: true }, true, true, true, 40, em)
    expectMatrix(placed, oracle)
  })
})

describe('a glyph with no outline: its font string', () => {
  it('puts the size after the style and the weight, keeping the family list as it is', () => {
    expect(fontString('normal bold "g_d0_f1", sans-serif', 26.5)).toBe('normal bold 26.5px "g_d0_f1", sans-serif')
    expect(fontString('italic 900 "Times New Roman", serif', 16)).toBe('italic 900 16px "Times New Roman", serif')
  })
})

describe('a glyph with no outline: its ink box', () => {
  const metrics: GlyphMetrics = { width: 10, left: 2, right: 10, ascent: 7, descent: 3 }

  it('holds the measured ink under the matrix, grown by the pad, in whole px', () => {
    // Ink x -2..10 and y -7..3 at (20.3, 30.6): x 18.3..30.3, y 23.6..33.6, then 2 px more each side.
    expect(inkBox(metrics, [1, 0, 0, 1, 20.3, 30.6], 2, 100, 100)).toEqual([16, 21, 17, 15])
    // A quarter turn: font x goes down the target and font y to its left, so x 27.6..37.6 and y 18.3..30.3.
    expect(inkBox(metrics, [0, 1, -1, 0, 30.6, 20.3], 0, 100, 100)).toEqual([27, 18, 11, 13])
  })

  it('is cut to the target, and null when it misses it', () => {
    expect(inkBox(metrics, [1, 0, 0, 1, 20.3, 30.6], 2, 25, 30)).toEqual([16, 21, 9, 9])
    expect(inkBox(metrics, [1, 0, 0, 1, -3, 30.6], 1, 100, 100)).toEqual([0, 22, 8, 13])
    expect(inkBox(metrics, [1, 0, 0, 1, -20, 30.6], 2, 100, 100)).toBeNull()
    expect(inkBox(metrics, [1, 0, 0, 1, 20.3, 110], 2, 100, 100)).toBeNull()
    expect(inkBox(metrics, [1, 0, 0, 1, Number.NaN, 30.6], 2, 100, 100)).toBeNull()
  })
})

describe('a glyph with no outline: its coverage as strips', () => {
  const WIDTH = 32
  const HEIGHT = 24
  // 13 x 9 at an odd position: it starts and ends inside tiles on every side.
  const BOX = [5, 7, 13, 9] as const

  /** The target's coverage after the run is drawn in black over white. */
  function drawn(strips: Strips, start: number, end: number): Uint8Array {
    const builder = new ListBuilder()
    const stream = new Stream(WIDTH, HEIGHT)
    const added = builder.strips(strips, start, end, BLACK, 0, 0, WIDTH, HEIGHT)
    if (added !== null) {
      stream.draw(added.first, added.count, NO_SLOT, Filter.Nearest, NO_SLOT, 0, NO_SLOT, added.box, false)
    }
    const { commands, layers } = stream.finish()
    const pixels = composeList(builder.finish(commands, layers, WIDTH, HEIGHT), [])
    return Uint8Array.from({ length: WIDTH * HEIGHT }, (_, i) => 255 - pixels[4 * i]!)
  }

  function expected(alpha: Uint8Array): Uint8Array {
    const out = new Uint8Array(WIDTH * HEIGHT)
    for (let y = 0; y < BOX[3]; y += 1) {
      for (let x = 0; x < BOX[2]; x += 1) {
        out[(BOX[1] + y) * WIDTH + BOX[0] + x] = alpha[y * BOX[2] + x]!
      }
    }
    return out
  }

  /** The run's strips as [x, y], the sentinel's x being SENTINEL_X. */
  function positions(strips: Strips, start: number, end: number): [number, number][] {
    return Array.from({ length: end - start }, (_, i) => {
      const xy = strips.data[2 * (start + i)]!
      return [xy & 0xffff, xy >>> 16]
    })
  }

  it('round-trips a bitmap through the draw list exactly, appended after what the strips held', () => {
    const next = random(5)
    const alpha = Uint8Array.from({ length: BOX[2] * BOX[3] }, () => (next() < 0.3 ? 0 : 1 + Math.floor(next() * 255)))
    const strips = new Strips()
    // Something already there, which the run must leave alone.
    strips.push(0, 0, strips.reserveAlphas(16), false)
    strips.alphas.fill(9, 0, 16)
    strips.push(SENTINEL_X, 0, strips.alphaCount, false)
    const run = coverageStrips(alpha, BOX, WIDTH, HEIGHT, strips)!
    expect(run.store).toBe(strips)
    expect(run.start).toBe(2)
    expect(run.end).toBe(strips.count)
    expect(drawn(strips, run.start, run.end)).toEqual(expected(alpha))
    // Tile rows 1 to 3, each from tile column 1 to 4, then the sentinel at the last strip's row.
    expect(positions(strips, run.start, run.end)).toEqual([[4, 4], [4, 8], [4, 12], [SENTINEL_X, 12]])
  })

  it('starts each row\'s strip at its first tile with coverage, and ends with its sentinel at the last strip\'s y', () => {
    const alpha = new Uint8Array(BOX[2] * BOX[3])
    // Ink only in the box's rows 1 to 4 (target rows 8 to 11) and columns 9 to 12 (target x 14 to 17): tile row 2,
    // tile columns 3 and 4. The box's last tile row (y 12) has none.
    for (let y = 1; y <= 4; y += 1) {
      for (let x = 9; x <= 12; x += 1) {
        alpha[y * BOX[2] + x] = 15 * (y + x)
      }
    }
    const strips = new Strips()
    const run = coverageStrips(alpha, BOX, WIDTH, HEIGHT, strips)!
    expect(positions(strips, run.start, run.end)).toEqual([[12, 8], [SENTINEL_X, 8]])
    expect(strips.data[2 * (run.end - 1) + 1]).toBe(strips.alphaCount)
    expect(drawn(strips, run.start, run.end)).toEqual(expected(alpha))
  })

  it('gives null and adds nothing when every byte is 0', () => {
    const strips = new Strips()
    expect(coverageStrips(new Uint8Array(BOX[2] * BOX[3]), BOX, WIDTH, HEIGHT, strips)).toBeNull()
    expect([strips.count, strips.alphaCount]).toEqual([0, 0])
  })
})

describe('the stand-in painter', () => {
  it('measures 0.6 em per code point, 0.7 em up and 0.2 em down, and says text is antialiased', () => {
    expect(boxPainter.measure('a\u{1D400}', CSS, 20)).toEqual({ width: 24, left: 0, right: 24, ascent: 14, descent: 4 })
    expect(boxPainter.aa).toBe(true)
  })

  it('fills exactly the px centres of its box under a quarter turn, whatever the stroke', () => {
    // Font px (p, q) land at (10 - q, 5 + p): the box p 0..24, q -14..4 covers x 6..24 and y 5..29.
    const m: Mat6 = [0, 1, -1, 0, 10, 5]
    const box = [4, 3, 24, 30] as const
    const filled = boxPainter.draw('ab', CSS, 20, m, box, null)
    expect(filled.length).toBe(24 * 30)
    for (let y = 0; y < 30; y += 1) {
      for (let x = 0; x < 24; x += 1) {
        const tx = box[0] + x
        const ty = box[1] + y
        expect(filled[y * 24 + x], `px ${tx}, ${ty}`).toBe(tx >= 6 && tx < 24 && ty >= 5 && ty < 29 ? 255 : 0)
      }
    }
    const stroked = boxPainter.draw('ab', CSS, 20, m, box, { width: 3, cap: 0, join: 0, miter: 10, dash: [], phase: 0 })
    expect(stroked).toEqual(filled)
  })
})
