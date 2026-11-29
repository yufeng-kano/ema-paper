import { describe, expect, it } from 'vitest'
import { DRAW_OPS } from '../scene/ops.ts'
import { PathBuffer } from './buffers.ts'
import { strokeScale, strokeToFill } from './stroke.ts'
import type { StrokeParams } from './stroke.ts'

const { moveTo, lineTo, curveTo, quadraticCurveTo, closePath } = DRAW_OPS
const BUTT = 0
const ROUND = 1
const SQUARE = 2
const MITER = 0
const BEVEL = 2

type Point = readonly [number, number]

/** xorshift64, uniform in [0, 1). */
function random(seed: bigint): () => number {
  let state = seed
  return () => {
    state ^= (state << 13n) & 0xffff_ffff_ffff_ffffn
    state ^= state >> 7n
    state ^= (state << 17n) & 0xffff_ffff_ffff_ffffn
    return Number(state >> 11n) / 2 ** 53
  }
}

function stroke(path: number[], p: Partial<StrokeParams>, tolerance = 0.01): PathBuffer {
  const out = new PathBuffer()
  strokeToFill(path, 0, path.length, { width: 1, cap: BUTT, join: MITER, miter: 10, dash: [], phase: 0, ...p }, tolerance, out)
  return out
}

/** A Bézier of 2 to 4 control points at t. */
function bezier(points: readonly Point[], t: number): [number, number] {
  const mt = 1 - t
  const weights = points.length === 2 ? [mt, t] : points.length === 3 ? [mt * mt, 2 * mt * t, t * t]
    : [mt * mt * mt, 3 * mt * mt * t, 3 * mt * t * t, t * t * t]
  let x = 0
  let y = 0
  weights.forEach((w, k) => {
    x += w * points[k]![0]
    y += w * points[k]![1]
  })
  return [x, y]
}

/** The derivative of a Bézier of 2 to 4 control points at t, up to a positive factor. */
function derivative(points: readonly Point[], t: number): [number, number] {
  const differences = points.slice(1).map((q, k) => [q[0] - points[k]![0], q[1] - points[k]![1]] as const)
  return differences.length === 1 ? [differences[0]![0], differences[0]![1]] : bezier(differences, t)
}

/** The outline's contours, each a list of Béziers of 2 to 4 control points. */
function contours(out: PathBuffer): Point[][][] {
  const found: Point[][][] = []
  const data = out.data
  let start: Point = [0, 0]
  let last: Point = [0, 0]
  for (let i = 0; i < out.length;) {
    const op = data[i]!
    if (op === moveTo) {
      start = last = [data[i + 1]!, data[i + 2]!]
      found.push([])
      i += 3
    } else if (op === closePath) {
      if (last[0] !== start[0] || last[1] !== start[1]) {
        found.at(-1)!.push([last, start])
      }
      last = start
      i += 1
    } else {
      const size = op === curveTo ? 7 : 3
      const points: Point[] = [last]
      for (let k = 1; k < size; k += 2) {
        points.push([data[i + k]!, data[i + k + 1]!])
      }
      found.at(-1)!.push(points)
      last = points.at(-1)!
      i += size
    }
  }
  return found
}

/** Points along every element of the outline, ends included. */
function outlinePoints(out: PathBuffer, perElement = 8): Point[] {
  return contours(out).flat().flatMap((seg) => Array.from({ length: perElement + 1 }, (_, k) => bezier(seg, k / perElement)))
}

/** The finest chord and bulge of the polylines the distances are measured on. */
const CHORD = 0.25
const BULGE = 5e-4

/**
 * Points along a curve over [0, 1], bisected until neighbours are at most CHORD apart and the curve strays at most
 * BULGE from the chord between them, so that the turn the offset makes about a sharp turn of the source is resolved.
 */
function polyline(f: (t: number) => Point): Point[] {
  const N = 64
  const pending: [number, number][] = Array.from({ length: N }, (_, k) => [(N - 1 - k) / N, (N - k) / N])
  const points = [f(0)]
  for (let next = pending.pop(); next !== undefined; next = pending.pop()) {
    const [s0, s1] = next
    const [x0, y0] = f(s0)
    const [x1, y1] = f(s1)
    const [xm, ym] = f(0.5 * (s0 + s1))
    const bulge = Math.hypot(xm - 0.5 * (x0 + x1), ym - 0.5 * (y0 + y1))
    if ((Math.hypot(x1 - x0, y1 - y0) > CHORD || bulge > BULGE) && s1 - s0 > 1e-12) {
      pending.push([0.5 * (s0 + s1), s1], [s0, 0.5 * (s0 + s1)])
    } else {
      points.push([x1, y1])
    }
  }
  return points
}

/** The segments of a set of polylines in a uniform grid of cells, for the distance from a point to the nearest. */
class SegmentGrid {
  static readonly CELL = 0.5
  readonly cells = new Map<number, number[]>()
  readonly segments: number[] = []

  constructor(polylines: readonly Point[][]) {
    for (const points of polylines) {
      for (let k = 1; k < points.length; k += 1) {
        const [x0, y0] = points[k - 1]!
        const [x1, y1] = points[k]!
        const index = this.segments.length / 4
        this.segments.push(x0, y0, x1, y1)
        for (let i = this.cell(Math.min(x0, x1)); i <= this.cell(Math.max(x0, x1)); i += 1) {
          for (let j = this.cell(Math.min(y0, y1)); j <= this.cell(Math.max(y0, y1)); j += 1) {
            const list = this.cells.get(i * 4096 + j)
            if (list === undefined) {
              this.cells.set(i * 4096 + j, [index])
            } else {
              list.push(index)
            }
          }
        }
      }
    }
  }

  cell(v: number): number {
    return Math.floor(v / SegmentGrid.CELL) + 1024
  }

  /** The distance from p to the nearest segment; Infinity if none is within 40 cells. */
  distance(p: Point): number {
    const ci = this.cell(p[0])
    const cj = this.cell(p[1])
    const s = this.segments
    let best = Infinity
    // A segment in ring r of cells around p's is at least (r - 1) cells away.
    for (let ring = 0; ring <= 40 && best > (ring - 1) * SegmentGrid.CELL; ring += 1) {
      for (let i = ci - ring; i <= ci + ring; i += 1) {
        for (let j = cj - ring; j <= cj + ring; j += 1) {
          if (Math.max(Math.abs(i - ci), Math.abs(j - cj)) !== ring) {
            continue
          }
          for (const k of this.cells.get(i * 4096 + j) ?? []) {
            const dx = s[4 * k + 2]! - s[4 * k]!
            const dy = s[4 * k + 3]! - s[4 * k + 1]!
            const vx = p[0] - s[4 * k]!
            const vy = p[1] - s[4 * k + 1]!
            const length2 = dx * dx + dy * dy
            const t = length2 > 0 ? Math.min(1, Math.max(0, (vx * dx + vy * dy) / length2)) : 0
            best = Math.min(best, Math.hypot(vx - t * dx, vy - t * dy))
          }
        }
      }
    }
    return best
  }
}

/** The true offset of a segment by `side` times half the width, along its unit normal (its end tangent where the derivative vanishes). */
function offsetCurve(seg: readonly Point[], halfWidth: number, side: number): (t: number) => Point {
  return (t) => {
    let [dx, dy] = derivative(seg, t)
    if (!(Math.hypot(dx, dy) > 1e-9)) {
      [dx, dy] = derivative(seg, t < 0.5 ? 1e-6 : 1 - 1e-6)
    }
    const length = Math.hypot(dx, dy)
    const [x, y] = bezier(seg, t)
    return [x - (side * halfWidth * dy) / length, y + (side * halfWidth * dx) / length]
  }
}

/** A seeded path of `count` segments, lines, quads and cubics, in a 100 x 100 square. */
function seededPath(next: () => number, kinds: readonly number[]): { path: number[]; segments: Point[][] } {
  const point = (): Point => [100 * next(), 100 * next()]
  let last = point()
  const path = [moveTo, ...last]
  const segments: Point[][] = []
  for (const kind of kinds) {
    const points = [last, ...Array.from({ length: kind - 1 }, point)]
    path.push(kind === 2 ? lineTo : kind === 3 ? quadraticCurveTo : curveTo, ...points.slice(1).flat())
    segments.push(points)
    last = points.at(-1)!
  }
  return { path, segments }
}

describe('strokeToFill', () => {
  // The gate for the offset port. Outside the disk of radius w/2 about each segment's ends, where the caps and the
  // joins are, every outline point is within the tolerance of the true offset of the path, so within w/2 ± tol of
  // the path along its normal; every point of the true offset, on both sides, is within the tolerance of the
  // outline; and no outline point is further than w/2 + tol from the path. kurbo's own offset tests allow 1.1 times
  // the tolerance; the arcs of the round joins and caps add theirs, under 3e-4 of the half width, and the polylines
  // the distances are measured on add BULGE.
  it('keeps the outline of seeded lines, quads, cubics and chains of them within w/2 ± tol of the path', () => {
    const next = random(0x5851_f42d_4c95_7f2dn)
    const tolerance = 0.01
    const shapes: number[][] = []
    for (let k = 0; k < 30; k += 1) {
      shapes.push([2], [3], [4])
    }
    for (let k = 0; k < 60; k += 1) {
      shapes.push(Array.from({ length: 2 + Math.floor(3 * next()) }, () => 2 + Math.floor(3 * next())))
    }
    let worstOff = 0
    let worstCover = 0
    let worstOut = 0
    for (const [index, kinds] of shapes.entries()) {
      const { path, segments } = seededPath(next, kinds)
      if (index % 4 === 3) {
        path.push(closePath)
        segments.push([segments.at(-1)!.at(-1)!, segments[0]![0]!])
      }
      const width = 0.5 + 19.5 * next() ** 2
      const halfWidth = width / 2
      const out = stroke(path, { width, cap: index % 2 === 0 ? ROUND : BUTT, join: index % 3 === 0 ? BEVEL : ROUND }, tolerance)
      const slack = 1.1 * tolerance + 3e-4 * halfWidth + BULGE
      const offsets = segments.flatMap((seg) => [1, -1].map((side) => polyline(offsetCurve(seg, halfWidth, side))))
      const outline = contours(out).flat().map((seg) => polyline((t) => bezier(seg, t)))
      const source = new SegmentGrid(segments.map((seg) => polyline((t) => bezier(seg, t))))
      const offsetGrid = new SegmentGrid(offsets)
      const outlineGrid = new SegmentGrid(outline)
      const ends = segments.flatMap((seg) => [seg[0]!, seg.at(-1)!])
      for (const p of outline.flat()) {
        worstOut = Math.max(worstOut, source.distance(p) - halfWidth)
        if (!ends.some(([x, y]) => Math.hypot(p[0] - x, p[1] - y) <= halfWidth + slack)) {
          worstOff = Math.max(worstOff, offsetGrid.distance(p) / slack)
        }
      }
      for (const q of offsets.flat()) {
        worstCover = Math.max(worstCover, outlineGrid.distance(q) / slack)
      }
    }
    expect(worstOff).toBeLessThanOrEqual(1)
    expect(worstCover).toBeLessThanOrEqual(1)
    expect(worstOut).toBeLessThanOrEqual(1.1 * tolerance + BULGE)
  }, 60_000)

  it('makes a miter a bevel exactly at the miter limit', () => {
    // Tangents (25, 0) and (7, 24): hypot 625 and dot 175, so 2 hypot = (hypot + dot) 1.25² exactly.
    const path = [moveTo, 0, 0, lineTo, 25, 0, lineTo, 32, 24]
    // The outer side is the line y = -1, which a bevel leaves at x = 25 and a miter follows to its tip at 25.75.
    const tip = (miter: number) => Math.max(...outlinePoints(stroke(path, { width: 2, join: MITER, miter }), 1)
      .filter(([, y]) => y === -1).map(([x]) => x))
    expect(tip(1.25)).toBe(25)
    expect(tip(1.25 + 1e-12)).toBeCloseTo(25.75, 12)
  })

  it('covers the stroke at a bevel, round or over-limit miter join after a segment shorter than half the width', () => {
    // A 0.45 long first segment, then a turn of 60 degrees; width 8.3. A chord straight across the inner side, from
    // the first segment's offset end to the next one's offset start, would leave a wedge of the second segment at
    // winding 0.
    const turn = Math.PI / 3
    const points: Point[] = [[0, 0], [0.45, 0], [0.45 + 10 * Math.cos(turn), 10 * Math.sin(turn)]]
    const path = [moveTo, ...points[0]!, lineTo, ...points[1]!, lineTo, ...points[2]!]
    const halfWidth = 4.15
    for (const sign of [1, -1]) {
      const mirrored = path.map((v, k) => (k % 3 === 2 ? sign * v : v))
      for (const join of [BEVEL, ROUND, MITER] as const) {
        const edges = contours(stroke(mirrored, { width: 2 * halfWidth, join, miter: 1 })).flat()
          .map((seg) => Array.from({ length: 65 }, (_, k) => bezier(seg, k / 64)))
        const winding = ([x, y]: Point) => {
          let w = 0
          for (const polyline of edges) {
            for (let k = 0; k + 1 < polyline.length; k += 1) {
              const [x0, y0] = polyline[k]!
              const [x1, y1] = polyline[k + 1]!
              if ((y0 <= y) !== (y1 <= y) && x0 + ((y - y0) / (y1 - y0)) * (x1 - x0) > x) {
                w += y1 > y0 ? 1 : -1
              }
            }
          }
          return w
        }
        // Points well inside the second segment's rectangle, its ends left out, must be painted.
        const a = points[1]!
        const along: Point = [Math.cos(turn), Math.sin(turn)]
        for (let u = 0.1; u < 9.9; u += 0.1) {
          for (let v = -halfWidth + 0.05; v < halfWidth - 0.05; v += 0.1) {
            const p: Point = [a[0] + u * along[0] - v * along[1], sign * (a[1] + u * along[1] + v * along[0])]
            expect(winding(p), `join ${join}, side ${sign}, at ${u.toFixed(1)} ${v.toFixed(2)}`).not.toBe(0)
          }
        }
      }
    }
  })

  it('draws round joins and caps at half the width from their centre', () => {
    const join = outlinePoints(stroke([moveTo, 0, 0, lineTo, 20, 0, lineTo, 20, 20], { width: 4, join: ROUND }), 32)
    const corner = join.filter(([x, y]) => x > 20 && y < 0)
    expect(corner.length).toBeGreaterThan(16)
    for (const [x, y] of corner) {
      expect(Math.abs(Math.hypot(x - 20, y) - 2)).toBeLessThan(2e-3)
    }
    const caps = outlinePoints(stroke([moveTo, 0, 0, lineTo, 10, 0], { width: 4, cap: ROUND }), 32)
    for (const [x, y] of caps.filter(([x]) => x > 10 || x < 0)) {
      expect(Math.abs(Math.hypot(x > 10 ? x - 10 : x, y) - 2)).toBeLessThan(2e-3)
    }
    expect(Math.max(...caps.map(([x]) => x))).toBeCloseTo(12, 2)
    expect(Math.min(...caps.map(([x]) => x))).toBeCloseTo(-2, 2)
    // A square cap reaches half the width beyond the end, a butt cap stops there.
    const square = outlinePoints(stroke([moveTo, 0, 0, lineTo, 10, 0], { width: 4, cap: SQUARE }), 1)
    expect([Math.min(...square.map(([x]) => x)) + 0, Math.max(...square.map(([x]) => x)) + 0]).toEqual([-2, 12])
    const butt = outlinePoints(stroke([moveTo, 0, 0, lineTo, 10, 0], { width: 4, cap: BUTT }), 1)
    expect([Math.min(...butt.map(([x]) => x)) + 0, Math.max(...butt.map(([x]) => x)) + 0]).toEqual([0, 10])
  })

  it('draws a dot for a zero-length subpath with round caps, and nothing for butt or square caps (PDF 8.5.3.2)', () => {
    for (const path of [[moveTo, 5, 5, lineTo, 5, 5], [moveTo, 5, 5, closePath], [moveTo, 5, 5, curveTo, 5, 5, 5, 5, 5, 5]]) {
      const dot = outlinePoints(stroke(path, { width: 4, cap: ROUND }), 16)
      expect(dot.length).toBeGreaterThan(0)
      for (const [x, y] of dot) {
        expect(Math.abs(Math.hypot(x - 5, y - 5) - 2)).toBeLessThan(2e-3)
      }
      expect(Math.max(...dot.map(([x]) => x)) - Math.min(...dot.map(([x]) => x))).toBeCloseTo(4, 2)
      expect(Math.max(...dot.map(([, y]) => y)) - Math.min(...dot.map(([, y]) => y))).toBeCloseTo(4, 2)
      expect(stroke(path, { width: 4, cap: BUTT }).length).toBe(0)
      expect(stroke(path, { width: 4, cap: SQUARE }).length).toBe(0)
    }
    // A lone moveTo is not a subpath to paint, and a zero-length segment beside a real one adds no dot.
    expect(stroke([moveTo, 5, 5], { width: 4, cap: ROUND }).length).toBe(0)
    expect(contours(stroke([moveTo, 0, 0, lineTo, 0, 0, lineTo, 10, 0], { width: 4, cap: ROUND }))).toHaveLength(1)
    // A dash of length zero is a zero-length subpath too: a dotted line of round dots, at 10, 20 and then 0 (the
    // first dash is played last); a dash due exactly at the end is not reached.
    const dotted = contours(stroke([moveTo, 0, 0, lineTo, 30, 0], { width: 2, cap: ROUND, dash: [0, 10] }))
    expect(dotted.map((contour) => Math.round(Math.max(...contour.flat().map(([x]) => x))))).toEqual([11, 21, 1])
  })

  /** The x extent of each contour of a stroked horizontal path, in output order. */
  function extents(out: PathBuffer): number[][] {
    return contours(out).map((contour) => {
      const xs = contour.flat().map(([x]) => x)
      return [Math.min(...xs), Math.max(...xs)].map((x) => Math.round(x * 1e9) / 1e9 + 0)
    })
  }

  it('starts [6 3] with phase 2 four units on, and plays a subpath\'s first dash after it', () => {
    expect(extents(stroke([moveTo, 0, 0, lineTo, 30, 0], { dash: [6, 3], phase: 2 }))).toEqual([[7, 13], [16, 22], [25, 30], [0, 4]])
    // The phase is taken modulo the period, negative phases included.
    expect(extents(stroke([moveTo, 0, 0, lineTo, 30, 0], { dash: [6, 3], phase: 2 - 27 }))).toEqual([[7, 13], [16, 22], [25, 30], [0, 4]])
  })

  it('doubles an odd dash array', () => {
    // [5] is [5 5]: phase 7 starts in a gap with 3 units left.
    expect(extents(stroke([moveTo, 0, 0, lineTo, 30, 0], { dash: [5], phase: 7 }))).toEqual([[3, 8], [13, 18], [23, 28]])
    // [1 2 3] is [1 2 3 1 2 3]: dashes of 1, 3 and 2.
    expect(extents(stroke([moveTo, 0, 0, lineTo, 13, 0], { dash: [1, 2, 3] }))).toEqual([[3, 6], [7, 9], [12, 13], [0, 1]])
  })

  it('starts the dashes along a curve where kurbo does, within 1e-6', () => {
    // A quarter circle of radius 20 as a cubic, [3 2] from phase 1. kurbo git 6bc7521's dash() starts its dashes at
    // these points; the first, from the curve's start, is played last. A butt-capped dash's outline closes across
    // its start cap, so the middle of its closing segment is where the dash starts.
    const k = (4 / 3) * (Math.SQRT2 - 1) * 20
    const out = stroke([moveTo, 20, 0, curveTo, 20, k, k, 20, 0, 20], { width: 0.5, dash: [3, 2], phase: 1 })
    const starts = contours(out).map((contour) => {
      const [a, b] = contour.at(-1)!
      return [(a![0] + b![0]) / 2, (a![1] + b![1]) / 2]
    })
    const kurbo = [[19.605219638468462, 3.973839156737121], [18.013757037441255, 8.699875244021673],
      [15.298595289764247, 12.882964763935638], [11.636418755537331, 16.2682256770213],
      [7.252103485893455, 18.644621625110698], [2.4145811780123436, 19.85573081116585], [20, 0]]
    expect(starts).toHaveLength(kurbo.length)
    starts.forEach(([x, y], i) => {
      expect(Math.hypot(x! - kurbo[i]![0]!, y! - kurbo[i]![1]!), `dash ${i}`).toBeLessThan(1e-6)
    })
  })

  it('restarts the dash phase at each moveTo', () => {
    const out = stroke([moveTo, 0, 0, lineTo, 30, 0, moveTo, 0, 10, lineTo, 30, 10], { dash: [6, 3], phase: 2 })
    expect(extents(out)).toEqual([[7, 13], [16, 22], [25, 30], [0, 4], [7, 13], [16, 22], [25, 30], [0, 4]])
  })

  it('joins the dash through a close to the subpath\'s first dash', () => {
    // The perimeter is 40: the dash from 35 runs through the start and on to 30, one dash and one contour.
    const square = [moveTo, 0, 0, lineTo, 10, 0, lineTo, 10, 10, lineTo, 0, 10, closePath]
    const out = stroke(square, { width: 2, dash: [30, 5] })
    expect(contours(out)).toHaveLength(1)
    expect(extents(out)).toEqual([[-1, 11]])
    // A dash longer than the perimeter strokes the closed path whole: its two sides, joined at the start.
    expect(contours(stroke(square, { width: 2, dash: [50, 5] }))).toHaveLength(2)
  })

  it('strokes a closed path that ends on its start inside one dash as it strokes it undashed', () => {
    // A circle of radius 20 in four cubics, its last one ending on the start point, as a glyph's contour does: the
    // dash's last piece comes before the close, with no chord back to the start and no loop after it.
    const k = (4 / 3) * (Math.SQRT2 - 1) * 20
    const circle = [moveTo, 20, 0, curveTo, 20, k, k, 20, 0, 20, curveTo, -k, 20, -20, k, -20, 0,
      curveTo, -20, -k, -k, -20, 0, -20, curveTo, k, -20, 20, -k, 20, 0, closePath]
    const data = (out: PathBuffer) => Array.from(out.data.subarray(0, out.length))
    expect(data(stroke(circle, { width: 2, dash: [600, 300] }))).toEqual(data(stroke(circle, { width: 2 })))
    // The same with straight sides.
    const square = [moveTo, 0, 0, lineTo, 10, 0, lineTo, 10, 10, lineTo, 0, 10, lineTo, 0, 0, closePath]
    expect(data(stroke(square, { width: 2, dash: [50, 5] }))).toEqual(data(stroke(square, { width: 2 })))
  })

  it('ignores a close that ends a dashed subpath with no segment', () => {
    // kurbo plays the held-back dash from the wrong point there: after an open line, its first dash comes from
    // the origin; alone, with round caps, two dots at the origin.
    const data = (out: PathBuffer) => Array.from(out.data.subarray(0, out.length))
    const line = [moveTo, 10, 10, lineTo, 20, 10]
    const dashed = { width: 2, dash: [5] }
    expect(extents(stroke(line, dashed))).toEqual([[10, 15]])
    expect(data(stroke([...line, moveTo, 54, 52, closePath], dashed))).toEqual(data(stroke(line, dashed)))
    expect(stroke([moveTo, 54, 52, closePath], { ...dashed, cap: ROUND }).length).toBe(0)
    // A second close ends a subpath with no segment too.
    const square = [moveTo, 0, 0, lineTo, 10, 0, lineTo, 10, 10, lineTo, 0, 10, closePath]
    expect(data(stroke([...square, closePath], { width: 2, dash: [30, 5] }))).toEqual(data(stroke(square, { width: 2, dash: [30, 5] })))
  })

  it('strokes undashed a dash array pdf.js\'s canvas would refuse', () => {
    const solid = stroke([moveTo, 0, 0, lineTo, 30, 0], {})
    expect(Array.from(stroke([moveTo, 0, 0, lineTo, 30, 0], { dash: [-1, 2] }).data.subarray(0, solid.length)))
      .toEqual(Array.from(solid.data.subarray(0, solid.length)))
  })
})

describe('strokeScale', () => {
  it('follows pdf.js getScaleForStroking', () => {
    // Width 0 is one device pixel; a 0.1 pt line at scale 1 is widened to one pixel, (w || 1) · scale.
    expect(strokeScale([1, 0, 0, 1, 0, 0], 0)).toEqual([1, 1])
    expect(strokeScale([2, 0, 0, -2, 5, 5], 0)).toEqual([0.5, 0.5])
    const [scale] = strokeScale([1, 0, 0, 1, 0, 0], 0.1)
    expect(scale).toBe(10)
    expect(0.1 * scale).toBe(1)
    expect(strokeScale([4, 0, 0, 4, 0, 0], 1)).toEqual([1, 1])
    // Each axis is widened on its own.
    expect(strokeScale([2, 0, 0, 4, 0, 0], 0.1)).toEqual([5, 2.5])
    expect(strokeScale([2, 0, 0, 4, 0, 0], 0)).toEqual([0.5, 0.25])
    expect(strokeScale([2, 0, 0, 4, 0, 0], 1)).toEqual([1, 1])
    // Rotated: by the determinant and the column norms.
    expect(strokeScale([0, 2, -4, 0, 0, 0], 0.1)).toEqual([5, 2.5])
    expect(strokeScale([0, 2, -4, 0, 0, 0], 0)).toEqual([0.5, 0.25])
    expect(strokeScale([0, 2, -2, 0, 0, 0], 1)).toEqual([1, 1])
  })
})
