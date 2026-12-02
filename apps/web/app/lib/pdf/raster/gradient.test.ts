import { describe, expect, it } from 'vitest'
import { apply, invert, multiply, type Mat6 } from '../scene/matrix.ts'
import { areConic, gradientParams, NEGATE_ROOT, parseStops, RadialKind, radialT, reversedStops, stopColour } from './gradient.ts'

/** A rotation by 30°, then a non-uniform scale and an offset: shading space to frame px. */
const DEVICE: Mat6 = multiply([1.5, 0, 0, 0.75, 12, -7], [Math.cos(Math.PI / 6), Math.sin(Math.PI / 6), -Math.sin(Math.PI / 6),
  Math.cos(Math.PI / 6), 0, 0])

/**
 * Canvas 2D's radial gradient at shading-space point p: the largest ω with r(ω) = r0 + ω (r1 - r0) ≥ 0 whose circle,
 * centred at p0 + ω (p1 - p0), passes through p; null where there is none.
 */
function canvasOmega(p0: [number, number], r0: number, p1: [number, number], r1: number, p: [number, number]): number | null {
  const [dx, dy] = [p1[0] - p0[0], p1[1] - p0[1]]
  const dr = r1 - r0
  const [qx, qy] = [p[0] - p0[0], p[1] - p0[1]]
  // |q - ω d|² = (r0 + ω dr)²: a ω² - 2 b ω + c = 0.
  const a = dx * dx + dy * dy - dr * dr
  const b = qx * dx + qy * dy + r0 * dr
  const c = qx * qx + qy * qy - r0 * r0
  const roots = a === 0 ? [c / (2 * b)] : b * b - a * c < 0 ? []
    : [(b + Math.sqrt(b * b - a * c)) / a, (b - Math.sqrt(b * b - a * c)) / a]
  const good = roots.filter((omega) => r0 + omega * dr >= 0)
  return good.length === 0 ? null : Math.max(...good)
}

describe('gradient parameters', () => {
  it('maps an axial gradient’s first point to t = 0 and its second to t = 1, and its normal to no change', () => {
    const p0: [number, number] = [10, 20]
    const p1: [number, number] = [40, 5]
    const params = gradientParams('axial', p0, p1, 0, 0, DEVICE)!
    expect(params.radial).toBe(false)
    const t = (p: [number, number]) => apply(params.m, ...apply(DEVICE, p[0], p[1]))[0]
    expect(t(p0)).toBeCloseTo(0, 10)
    expect(t(p1)).toBeCloseTo(1, 10)
    expect(t([25, 12.5])).toBeCloseTo(0.5, 10)
    // Along the normal of p0 p1 in shading space, which the non-uniform device matrix does not keep normal.
    expect(t([10 + 15, 20 + 30])).toBeCloseTo(0, 10)
    expect([params.kind, params.param, params.scale, params.bias]).toEqual([0, 0, 1, 0])
  })

  const cases: [string, [number, number], number, [number, number], number, number][] = [
    ['concentric', [50, 50], 10, [50, 50], 40, RadialKind.WellBehaved],
    ['equal radii', [30, 50], 15, [70, 50], 15, RadialKind.Strip],
    ['focal on the end circle', [50, 50], 0, [70, 50], 20, RadialKind.FocalOnCircle],
    ['focal inside the end circle', [55, 52], 0, [50, 50], 30, RadialKind.WellBehaved],
    ['disjoint circles, the second larger', [20, 50], 5, [60, 50], 10, RadialKind.Focal],
    ['disjoint circles, the first larger', [20, 50], 10, [60, 50], 5, RadialKind.Focal | NEGATE_ROOT],
    ['swapped: the end circle a point', [50, 50], 5, [60, 50], 0, RadialKind.Focal | NEGATE_ROOT],
  ]
  for (const [name, p0, r0, p1, r1, kind] of cases) {
    it(`gives Canvas 2D's radial t on a grid: ${name}`, () => {
      const params = gradientParams('radial', p0, p1, r0, r1, DEVICE)!
      expect(params.kind).toBe(kind)
      const toShading = invert(DEVICE)!
      let checked = 0
      for (let y = -60; y <= 160; y += 3.7) {
        for (let x = -60; x <= 180; x += 3.3) {
          const [gx, gy] = apply(params.m, x, y)
          const [t, valid] = radialT(params, gx, gy)
          const omega = canvasOmega(p0, r0, p1, r1, apply(toShading, x, y))
          expect(valid, `${x}, ${y}`).toBe(omega !== null)
          if (omega !== null) {
            expect(Math.abs(t - omega), `${x}, ${y}`).toBeLessThan(1e-4)
            checked += 1
          }
        }
      }
      expect(checked).toBeGreaterThan(100)
    })
  }

  it('is null where Canvas 2D paints nothing: equal points, equal circles, a singular matrix', () => {
    expect(gradientParams('axial', [3, 4], [3, 4], 0, 0, DEVICE)).toBeNull()
    expect(gradientParams('radial', [3, 4], [3, 4], 5, 5, DEVICE)).toBeNull()
    // Centres a rounding apart with equal radii: no division by the zero difference of the radii.
    expect(gradientParams('radial', [3, 4], [3 + 1e-9, 4], 5, 5, DEVICE)).toBeNull()
    expect(gradientParams('axial', [0, 0], [1, 0], 0, 0, [1, 2, 2, 4, 0, 0])).toBeNull()
    expect(gradientParams('radial', [0, 0], [1, 0], 1, 2, [1, 2, 2, 4, 0, 0])).toBeNull()
  })
})

describe('stops', () => {
  it('parses pdf.js’s colours with r in the low byte and a = 255, and transparent as 0', () => {
    expect(parseStops([[0, '#ff8000'], [0.5, 'transparent'], [1, '#0a0b0c']])).toEqual([
      { t: 0, rgba: 0xff00_80ff }, { t: 0.5, rgba: 0 }, { t: 1, rgba: 0xff0c_0b0a },
    ])
  })

  const RED = 0xff00_00ff
  const GREEN = 0xff00_ff00
  const BLUE = 0xffff_0000

  it('takes the later stop at a tie, and pads before the first and after the last', () => {
    const stops = [{ t: 0.2, rgba: RED }, { t: 0.5, rgba: GREEN }, { t: 0.5, rgba: BLUE }, { t: 0.8, rgba: RED }]
    expect(stopColour(stops, 0.5)).toEqual([0, 0, 1, 1])
    // Just below the tie: red to green, nearly green.
    const below = stopColour(stops, 0.4999)
    expect(below[1]).toBeGreaterThan(0.99)
    expect(below[2]).toBe(0)
    expect(stopColour(stops, -3)).toEqual([1, 0, 0, 1])
    expect(stopColour(stops, 0.1)).toEqual([1, 0, 0, 1])
    expect(stopColour(stops, 0.9)).toEqual([1, 0, 0, 1])
    expect(stopColour(stops, 7)).toEqual([1, 0, 0, 1])
  })

  it('interpolates the straight colour and returns it premultiplied', () => {
    // Red to transparent at the midpoint: straight (127.5, 0, 0, 127.5) / 255, so premultiplied r = 0.5 · 0.5.
    expect(stopColour([{ t: 0, rgba: RED }, { t: 1, rgba: 0 }], 0.5)).toEqual([0.25, 0, 0, 0.5])
  })

  it('reads the offsets as f32, as the shader does', () => {
    // 0.1 < t < fround(0.1): with f64 offsets t is past the stop at 0.1; in f32 it is before it, in the first segment.
    const t = (0.1 + Math.fround(0.1)) / 2
    expect(t).toBeGreaterThan(0.1)
    const stops = [{ t: 0, rgba: RED }, { t: 0.1, rgba: GREEN }, { t: 1, rgba: BLUE }]
    const colour = stopColour(stops, t)
    expect(colour[2]).toBe(0)
    expect(colour[1]).toBeGreaterThan(0.99)
  })

  it('interpolates from the f32 offset too', () => {
    // One f32 step is 2^-27 near 0.1. From fround(0.1), t is one step along a segment two steps long: k = 0.5 exactly.
    // From the f64 offset 0.1 it would be 0.545.
    const step = 2 ** -27
    const stops = [{ t: 0.1, rgba: RED }, { t: Math.fround(0.1) + 2 * step, rgba: GREEN }]
    expect(stopColour(stops, Math.fround(0.1) + step)).toEqual([0.5, 0.5, 0, 1])
  })

  it('counts the edge of an equal-radii strip, y² = r², as inside it', () => {
    const strip = { radial: true, m: [1, 0, 0, 1, 0, 0] as Mat6, kind: RadialKind.Strip, param: 4, scale: 1, bias: 0 }
    expect(radialT(strip, 3, 2)).toEqual([3, true])
    expect(radialT(strip, 3, -2)).toEqual([3, true])
    expect(radialT(strip, 3, 2.001)[1]).toBe(false)
  })
})

describe('pdf.js’s conic radials', () => {
  it('are circles that do not contain each other', () => {
    expect(areConic([0, 0], 5, [20, 0], 5)).toBe(true)
    // Touching from outside is still conic; touching from inside, or nested, is not.
    expect(areConic([0, 0], 5, [10, 0], 5)).toBe(true)
    expect(areConic([0, 0], 10, [5, 0], 5)).toBe(false)
    expect(areConic([0, 0], 10, [2, 0], 3)).toBe(false)
    expect(areConic([2, 0], 3, [0, 0], 10)).toBe(false)
  })

  it('reverse the stops: 1 - t, in reverse order', () => {
    expect(reversedStops([{ t: 0, rgba: 1 }, { t: 1e-6, rgba: 2 }, { t: 0.75, rgba: 3 }, { t: 1, rgba: 4 }]))
      .toEqual([{ t: 0, rgba: 4 }, { t: 0.25, rgba: 3 }, { t: 1 - 1e-6, rgba: 2 }, { t: 1, rgba: 1 }])
  })
})
