import { describe, expect, it } from 'vitest'
import { DESKTOP_CANVAS_CAP, MAX_CANVAS_DIM, MOBILE_CANVAS_CAP, type Backing } from './budget'
import {
  BASE_PIXELS,
  PHONE_BASE_PIXELS,
  SHARP_STEP,
  baseTransform,
  basePixels,
  keepsBase,
  pageShare,
  sharpCap,
  sharpDrawn,
  sharpRegion,
  sharpStyle,
  sharpTransform,
  shouldRedrawSharp,
  type SharpDrawn,
} from './sharp'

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

const apply = (m: readonly number[], x: number, y: number) => [m[0]! * x + m[2]! * y + m[4]!, m[1]! * x + m[3]! * y + m[5]!]

/** The 5,000 seeded views the region and the redraw rule are both held to. */
function seededViews() {
  const next = random(5_000)
  return Array.from({ length: 5000 }, () => {
    const box = { width: Math.round(200 + next() * 12_000), height: Math.round(200 + next() * 16_000) }
    const width = 1 + next() * Math.min(box.width - 1, 2000)
    const height = 1 + next() * Math.min(box.height - 1, 1500)
    const visible = { left: next() * (box.width - width), top: next() * (box.height - height), width, height }
    const dpr = [1, 1.5, 2, 3, 1 + 2 * next()][Math.floor(next() * 5)]!
    const share = Math.floor(next() * 12_000_000) + 1
    return { box, visible, dpr, share }
  })
}

describe('when the sharp canvas is drawn again (pdf.js shouldRenderDifferentArea)', () => {
  const box = { width: 2000, height: 3000 }
  // 100 px of margin on every side of the visible part.
  const drawn: SharpDrawn = { left: 500, top: 600, width: 400, height: 400, px: 0.5, scale: 4, dpr: 2 }
  const centred = { left: 600, top: 700, width: 200, height: 200 }

  it('always draws a first one, and again on a scale or dpr change', () => {
    expect(shouldRedrawSharp(null, centred, 4, 2, box)).toBe(true)
    expect(shouldRedrawSharp(drawn, centred, 4, 2, box)).toBe(false)
    expect(shouldRedrawSharp(drawn, centred, 5, 2, box)).toBe(true)
    expect(shouldRedrawSharp(drawn, centred, 4, 3, box)).toBe(true)
  })

  it('draws again when the visible part leaves the drawn one at any edge', () => {
    expect(shouldRedrawSharp(drawn, { ...centred, left: 499 }, 4, 2, box)).toBe(true)
    expect(shouldRedrawSharp(drawn, { ...centred, top: 599 }, 4, 2, box)).toBe(true)
    expect(shouldRedrawSharp(drawn, { ...centred, left: 701 }, 4, 2, box)).toBe(true)
    expect(shouldRedrawSharp(drawn, { ...centred, top: 801 }, 4, 2, box)).toBe(true)
  })

  it('draws again once the view has moved half the margin p towards one side, on each axis', () => {
    // A move by d leaves pads p - d and p + d; the ratio passes 3 just beyond d = p / 2.
    for (const sign of [-1, 1]) {
      expect(shouldRedrawSharp(drawn, { ...centred, left: 600 + sign * 49.9 }, 4, 2, box)).toBe(false)
      expect(shouldRedrawSharp(drawn, { ...centred, left: 600 + sign * 50 }, 4, 2, box)).toBe(false)
      expect(shouldRedrawSharp(drawn, { ...centred, left: 600 + sign * 50.1 }, 4, 2, box)).toBe(true)
      expect(shouldRedrawSharp(drawn, { ...centred, top: 700 + sign * 49.9 }, 4, 2, box)).toBe(false)
      expect(shouldRedrawSharp(drawn, { ...centred, top: 700 + sign * 50.1 }, 4, 2, box)).toBe(true)
    }
  })

  it('never draws again for a margin cut by the page edge on that side', () => {
    const atLeft: SharpDrawn = { ...drawn, left: 0, top: 0 }
    expect(shouldRedrawSharp(atLeft, { left: 0, top: 0, width: 200, height: 200 }, 4, 2, box)).toBe(false)
    const atRight: SharpDrawn = { ...drawn, left: box.width - 400, top: box.height - 400 }
    expect(shouldRedrawSharp(atRight, { left: box.width - 200, top: box.height - 200, width: 200, height: 200 }, 4, 2, box)).toBe(false)
  })

  it('stays false when the drawn rect and the visible part are the whole page (every pad zero)', () => {
    const page: SharpDrawn = { left: 0, top: 0, ...box, px: 0.5, scale: 4, dpr: 2 }
    expect(shouldRedrawSharp(page, { left: 0, top: 0, ...box }, 4, 2, box)).toBe(false)
  })

  it('keeps a region with no margin across, whose pads are only the outward snap (dpr 3, 450 %, a 1540 x 1100 pane)', () => {
    const pane = { width: 1540, height: 1100 }
    const page = { width: 3672, height: 4752 }
    const visible = { left: 838.325, top: 1000, ...pane }
    const cap = sharpCap(DESKTOP_CANVAS_CAP, { availWidth: 1540, availHeight: 1100 }, 3)
    const region = sharpRegion(visible, page, 3, pageShare(cap, visible, pane), 8192)!
    expect([region.x, region.width]).toEqual([2514, 4621])
    const drawn = sharpDrawn(region, 4.5, 3)
    expect(visible.left - drawn.left).toBeCloseTo(0.325, 9)
    expect(drawn.left + drawn.width - (visible.left + visible.width)).toBeCloseTo(0.008, 3)
    expect(shouldRedrawSharp(drawn, visible, 4.5, 3, page)).toBe(false)
  })

  it('keeps a region whose scale is bound by the canvas limit, wherever the view sits between pixels', () => {
    const page = { width: 9000, height: 3000 }
    for (let step = 0; step < 100; step += 1) {
      const visible = { left: 1000 + step / 100, top: 500 + step / 100, width: 5000, height: 1200 }
      const region = sharpRegion(visible, page, 2, 1e9, 8192)!
      expect(region.scale).toBe(8191 / 5000)
      expect(region.width).toBeLessThanOrEqual(8192)
      expect(shouldRedrawSharp(sharpDrawn(region, 2, 2), visible, 2, 2, page)).toBe(false)
    }
  })

  it('never finds a region sharpRegion has just made stale for the same view, over the 5,000 seeded views', () => {
    const stale = seededViews().filter(({ box, visible, dpr, share }) =>
      shouldRedrawSharp(sharpDrawn(sharpRegion(visible, box, dpr, share, 8192)!, 2, dpr), visible, 2, dpr, box))
    expect(stale).toEqual([])
  })
})

describe('the sharp cap and its share', () => {
  it('is pdf.js capPixels at an area factor of 100', () => {
    expect(sharpCap(DESKTOP_CANVAS_CAP, { availWidth: 1440, availHeight: 900 }, 2)).toBe(1440 * 900 * 4 * 2)
    expect(sharpCap(MOBILE_CANVAS_CAP, { availWidth: 390, availHeight: 844 }, 3)).toBe(MOBILE_CANVAS_CAP)
    expect(sharpCap(0, { availWidth: 1440, availHeight: 900 }, 1.5)).toBe(Math.ceil(1440 * 900 * 2.25 * 2))
  })

  it('gives two half-visible pages at most the cap between them', () => {
    const cap = 10_368_001
    const pane = { width: 1000, height: 801 }
    const top = pageShare(cap, { left: 0, top: 500, width: 1000, height: 400.5 }, pane)
    const bottom = pageShare(cap, { left: 0, top: 0, width: 1000, height: 400.5 }, pane)
    expect(top + bottom).toBeLessThanOrEqual(cap)
    expect(top + bottom).toBeGreaterThanOrEqual(cap - 2)
  })
})

describe('the sharp region', () => {
  it('is 3840 x 2304 at scale 2 on a 1440 x 900 desktop at dpr 2, with 240 and 126 CSS px of margin', () => {
    const pane = { width: 1440, height: 900 }
    const visible = { left: 1000, top: 2000, ...pane }
    const cap = sharpCap(DESKTOP_CANVAS_CAP, { availWidth: 1440, availHeight: 900 }, 2)
    expect(cap).toBe(10_368_000)
    const region = sharpRegion(visible, { width: 4080, height: 5280 }, 2, pageShare(cap, visible, pane), 8192)!
    expect(region).toEqual({ scale: 2, x: 1520, y: 3748, width: 3840, height: 2304 })
    expect((2 * visible.left - region.x) / 2).toBe(240)
    expect((2 * visible.top - region.y) / 2).toBe(126)
  })

  it('is 1536 x 3328 at scale 3 on a 390 x 844 phone at dpr 3', () => {
    const pane = { width: 390, height: 844 }
    const visible = { left: 500, top: 1000, ...pane }
    const cap = sharpCap(MOBILE_CANVAS_CAP, { availWidth: 390, availHeight: 844 }, 3)
    const region = sharpRegion(visible, { width: 1950, height: 2523 }, 3, pageShare(cap, visible, pane), 8192)!
    expect(region.scale).toBe(3)
    expect([region.width, region.height]).toEqual([1536, 3328])
  })

  it('holds the snapped visible part inside the page, in whole px, within the share, over 5,000 seeded inputs', () => {
    for (const { box, visible, dpr, share } of seededViews()) {
      const region = sharpRegion(visible, box, dpr, share, 8192)!
      const { scale, x, y } = region
      const pageWidth = Math.ceil(box.width * scale)
      const pageHeight = Math.ceil(box.height * scale)
      const x0 = Math.floor(visible.left * scale)
      const y0 = Math.floor(visible.top * scale)
      const shownWidth = Math.ceil((visible.left + visible.width) * scale) - x0
      const shownHeight = Math.ceil((visible.top + visible.height) * scale) - y0
      expect([x, y, region.width, region.height].every(Number.isInteger)).toBe(true)
      expect(scale).toBeLessThanOrEqual(dpr)
      expect(x).toBeLessThanOrEqual(x0)
      expect(y).toBeLessThanOrEqual(y0)
      expect(x + region.width).toBeGreaterThanOrEqual(x0 + shownWidth)
      expect(y + region.height).toBeGreaterThanOrEqual(y0 + shownHeight)
      expect(x).toBeGreaterThanOrEqual(0)
      expect(y).toBeGreaterThanOrEqual(0)
      expect(x + region.width).toBeLessThanOrEqual(pageWidth)
      expect(y + region.height).toBeLessThanOrEqual(pageHeight)
      expect(Math.max(region.width, region.height)).toBeLessThanOrEqual(8192)
      // Snapping outward adds less than two px on each axis: (w + 2)(h + 2) over a visible area of at most the share.
      expect(region.width * region.height).toBeLessThanOrEqual(share + 2 * (region.width + region.height) + 4)
      expect(region.width % SHARP_STEP === 0 || region.width === shownWidth || region.width === pageWidth).toBe(true)
      expect(region.height % SHARP_STEP === 0 || region.height === shownHeight || region.height === pageHeight).toBe(true)
    }
  })

  it('shifts at a page edge, never shrinks', () => {
    const box = { width: 4080, height: 5280 }
    const share = 10_368_000
    const middle = sharpRegion({ left: 1000, top: 2000, width: 1440, height: 900 }, box, 2, share, 8192)!
    const topLeft = sharpRegion({ left: 0, top: 0, width: 1440, height: 900 }, box, 2, share, 8192)!
    const bottomRight = sharpRegion({ left: box.width - 1440, top: box.height - 900, width: 1440, height: 900 }, box, 2, share, 8192)!
    expect([topLeft.width, topLeft.height, topLeft.x, topLeft.y]).toEqual([middle.width, middle.height, 0, 0])
    expect([bottomRight.width, bottomRight.height]).toEqual([middle.width, middle.height])
    expect([bottomRight.x + bottomRight.width, bottomRight.y + bottomRight.height]).toEqual([2 * box.width, 2 * box.height])
  })

  it('draws below device resolution over the visible part only when the share is short (r < 1)', () => {
    const visible = { left: 100.25, top: 200.5, width: 1440, height: 900 }
    const region = sharpRegion(visible, { width: 4080, height: 5280 }, 2, 1_296_000, 8192)!
    expect(region.scale).toBeCloseTo(1, 12)
    expect(region.x).toBe(Math.floor(visible.left * region.scale))
    expect(region.y).toBe(Math.floor(visible.top * region.scale))
    expect(region.width).toBe(Math.ceil((visible.left + visible.width) * region.scale) - region.x)
    expect(region.height).toBe(Math.ceil((visible.top + visible.height) * region.scale) - region.y)
  })

  it('is null for nothing visible or no share', () => {
    expect(sharpRegion({ left: 0, top: 0, width: 0, height: 10 }, { width: 100, height: 100 }, 2, 1000, 8192)).toBeNull()
    expect(sharpRegion({ left: 0, top: 0, width: 10, height: 10 }, { width: 100, height: 100 }, 2, 0, 8192)).toBeNull()
  })
})

describe('the base', () => {
  const backing = (width: number, height: number, capped: boolean): Backing => ({ width, height, sx: 1, sy: 1, capped })

  it('is kept when both it and the next are capped, or the backing is the same', () => {
    expect(keepsBase({ width: 1230, height: 1590, capped: true }, backing(1100, 1800, true))).toBe(true)
    expect(keepsBase({ width: 816, height: 1056, capped: false }, backing(816, 1056, false))).toBe(true)
    expect(keepsBase({ width: 816, height: 1056, capped: false }, backing(1632, 2112, false))).toBe(false)
    expect(keepsBase({ width: 816, height: 1056, capped: false }, backing(1230, 1590, true))).toBe(false)
    expect(keepsBase(null, backing(816, 1056, false))).toBe(false)
  })

  it('holds 1 MP on a phone and 2 MP elsewhere', () => {
    expect(basePixels({ cap: MOBILE_CANVAS_CAP, total: 3 * MOBILE_CANVAS_CAP, maxDim: MAX_CANVAS_DIM })).toBe(PHONE_BASE_PIXELS)
    expect(basePixels({ cap: DESKTOP_CANVAS_CAP, total: 4 * DESKTOP_CANVAS_CAP, maxDim: MAX_CANVAS_DIM })).toBe(BASE_PIXELS)
  })
})

describe('the transforms from page space', () => {
  it('map the view onto the base backing, upright and turned a quarter', () => {
    for (const view of [{ width: 612, height: 792 }, { width: 792, height: 612 }]) {
      const m = baseTransform(backing(view), view)
      expect(apply(m, 0, 0)).toEqual([0, 0])
      const [right, bottom] = apply(m, view.width, view.height)
      expect(right).toBeCloseTo(Math.floor(view.width * 2.1), 9)
      expect(bottom).toBeCloseTo(Math.floor(view.height * 2.1), 9)
    }

    function backing(view: { width: number; height: number }): Backing {
      return { width: Math.floor(view.width * 2.1), height: Math.floor(view.height * 2.1), sx: 2.1, sy: 2.1, capped: true }
    }
  })

  it('map the view onto the region, its top left at the origin, upright and turned a quarter', () => {
    for (const [view, box] of [
      [{ width: 612, height: 792 }, { width: 4080, height: 5280 }],
      [{ width: 792, height: 612 }, { width: 5280, height: 4080 }],
    ] as const) {
      const region = { scale: 2, x: 1520, y: 3000, width: 3840, height: 2304 }
      const m = sharpTransform(region, box, view)
      // The region's top left, in page space, lands on its pixel (0, 0); the page's far corner on the page's px.
      const [x, y] = apply(m, (region.x / (2 * box.width)) * view.width, (region.y / (2 * box.height)) * view.height)
      expect(x).toBeCloseTo(0, 9)
      expect(y).toBeCloseTo(0, 9)
      const [right, bottom] = apply(m, view.width, view.height)
      expect(right).toBeCloseTo(2 * box.width - region.x, 9)
      expect(bottom).toBeCloseTo(2 * box.height - region.y, 9)
    }
  })

  it('place the sharp canvas in percent of the box', () => {
    expect(sharpStyle({ scale: 2, x: 500, y: 1000, width: 1000, height: 2000 }, { width: 1000, height: 2000 })).toEqual({
      left: '25%',
      top: '25%',
      width: '50%',
      height: '50%',
    })
  })
})
