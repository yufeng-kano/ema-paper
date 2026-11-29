/**
 * A stroked path expanded into the outline the strip rasteriser fills (docs/pdf-viewer.md § Stage 4: the WebGPU
 * core), with dashes, and pdf.js's per-axis width rule.
 *
 * Ported from kurbo git 6bc7521 (unreleased, after 0.13.1): stroke.rs 301-897, arc.rs 77-180, Apache-2.0 OR MIT,
 * Copyright 2023 the Kurbo Authors, THIRD_PARTY_NOTICES § 9; with what they call elsewhere in kurbo:
 * param_curve.rs 98-121 (`inv_arclen`), common.rs 678-748 (`solve_itp`) and 791-907 (the Gauss-Legendre tables
 * used), cubicbez.rs 784-806 (`subdivide`) and 828-887 (`arclen`), quadbez.rs 47-53, 217-229 and 276-321
 * (`raise`, `eval`, `subsegment`, `arclen`), line.rs 141-150 (`arclen`, `inv_arclen`) and bezpath.rs 1326-1356
 * (`PathSeg::tangents`); `solve_quadratic` (common.rs 246-290) and the curve arithmetic come from `offset.ts`.
 * `strokeScale` is ported from pdf.js 6.5.438 (build/pdf.mjs 12256-12304, `getScaleForStroking`), Apache-2.0,
 * Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: DrawOPS in and out, and a drawing op with no current point starts a subpath at its first point, as Path2D
 * does; a zero-length subpath with round caps draws a dot (PDF 8.5.3.2); the dashes ignore a close that ends a
 * subpath with no segment, where kurbo strokes a wrong one, and play a subpath that ends on its start inside its
 * first dash in path order, where kurbo puts the dash's last piece after its close; the inner side of a bevel, round
 * or over-limit miter join runs through the pivot, as kurbo's miter within its limit does, where kurbo cuts across;
 * a dash pattern with a negative or non-finite entry strokes undashed; the arcs are always on the unit circle, so the
 * ellipse rotation is left out; pdf.js's width rule applied by the caller.
 */
import type { Mat6 } from '../scene/matrix.ts'
import { DRAW_OPS } from '../scene/ops.ts'
import { PathBuffer } from './buffers.ts'
import { copysign, CubicBez, fmin, offsetCubicPair, signum, solveQuadratic, Vec2 } from './offset.ts'

export interface StrokeParams { width: number; cap: 0 | 1 | 2; join: 0 | 1 | 2; miter: number; dash: readonly number[]; phase: number }

/** PDF's line cap and join codes (8.4.3.3, 8.4.3.4), as StrokeParams carries them. */
const CAP_BUTT = 0
const CAP_ROUND = 1
const JOIN_MITER = 0
const JOIN_ROUND = 1
const JOIN_BEVEL = 2

/** A path element as DrawOPS writes it: the op code, then its points. */
type PathEl = readonly number[]
/** A path segment by its control points: a line, a quad or a cubic. */
type Seg = readonly Vec2[]

/** kurbo's fixed tolerance for the arcs of round joins and caps, on the unit circle (stroke.rs 405, 443). */
const ARC_TOLERANCE = 1e-3
/** The arc length accuracy of the dashes (stroke.rs 706). */
const DASH_ACCURACY = 1e-6

// The stroker's scratch paths, reused by every call.
const forwardPath = new PathBuffer()
const backwardPath = new PathBuffer()
const elementStarts: number[] = []

/**
 * The outline of path[start, end) as a nonzero fill in the same space. `tolerance` in that space's units. `out` is
 * cleared first.
 */
export function strokeToFill(path: ArrayLike<number>, start: number, end: number, p: StrokeParams, tolerance: number,
  out: PathBuffer): void {
  out.clear()
  const source = readPath(path, start, end)
  // kurbo's phase search never ends on a negative entry; pdf.js's canvas refuses such a pattern (setLineDash).
  const dashed = p.dash.length > 0 && p.dash.every((dash) => dash >= 0 && dash < Infinity)
  strokeUndashed(dashed ? dashIterator(source, p.phase, p.dash) : source, p, tolerance, out)
}

/**
 * pdf.js getScaleForStroking (B 12256-12304): the per-axis scale pdf.js strokes under, for the device matrix `m`.
 * A line thinner than one device pixel along an axis is widened to one there; width 0 is one device pixel.
 */
export function strokeScale(m: Readonly<Mat6>, lineWidth: number): [scaleX: number, scaleY: number] {
  const [a, b, c, d] = m
  if (b === 0 && c === 0) {
    const normX = Math.abs(a)
    const normY = Math.abs(d)
    if (normX === normY) {
      if (lineWidth === 0) {
        return [1 / normX, 1 / normX]
      }
      const scaledLineWidth = normX * lineWidth
      const scale = scaledLineWidth < 1 ? 1 / scaledLineWidth : 1
      return [scale, scale]
    }
    if (lineWidth === 0) {
      return [1 / normX, 1 / normY]
    }
    const scaledXLineWidth = normX * lineWidth
    const scaledYLineWidth = normY * lineWidth
    return [scaledXLineWidth < 1 ? 1 / scaledXLineWidth : 1, scaledYLineWidth < 1 ? 1 / scaledYLineWidth : 1]
  }
  const absDet = Math.abs(a * d - b * c)
  const normX = Math.hypot(a, b)
  const normY = Math.hypot(c, d)
  if (lineWidth === 0) {
    return [normY / absDet, normX / absDet]
  }
  const baseArea = lineWidth * absDet
  return [normY > baseArea ? normY / baseArea : 1, normX > baseArea ? normX / baseArea : 1]
}

/**
 * The elements of a DrawOPS path, one per call, then null. A drawing op with no current point first moves to its
 * first point; an unknown op code is skipped alone, as pdf.js does.
 */
function readPath(path: ArrayLike<number>, start: number, end: number): () => PathEl | null {
  let i = start
  let started = false
  let pending: PathEl | null = null
  return () => {
    if (pending !== null) {
      const el = pending
      pending = null
      return el
    }
    while (i < end) {
      const op = path[i]!
      const size = op === DRAW_OPS.moveTo || op === DRAW_OPS.lineTo ? 3
        : op === DRAW_OPS.curveTo ? 7 : op === DRAW_OPS.quadraticCurveTo ? 5 : op === DRAW_OPS.closePath ? 1 : 0
      if (size === 0) {
        i += 1
        continue
      }
      const el = Array.from({ length: size }, (_, k) => path[i + k]!)
      i += size
      if (op === DRAW_OPS.closePath && !started) {
        continue
      }
      if (op !== DRAW_OPS.moveTo && !started) {
        started = true
        if (op === DRAW_OPS.lineTo) {
          return [DRAW_OPS.moveTo, el[1]!, el[2]!]
        }
        pending = el
        return [DRAW_OPS.moveTo, el[1]!, el[2]!]
      }
      started = true
      return el
    }
    return null
  }
}

/** The end point of an element other than a close. */
function endPoint(el: PathEl): Vec2 {
  return new Vec2(el[el.length - 2]!, el[el.length - 1]!)
}

/** kurbo stroke_undashed (stroke.rs 301-356). */
function strokeUndashed(next: () => PathEl | null, p: StrokeParams, tolerance: number, out: PathBuffer): void {
  const ctx = new StrokeCtx(p, tolerance, out)
  for (let el = next(); el !== null; el = next()) {
    const p0 = ctx.lastPt
    switch (el[0]) {
      case DRAW_OPS.moveTo: {
        ctx.finish()
        ctx.startPt = endPoint(el)
        ctx.lastPt = ctx.startPt
        break
      }
      case DRAW_OPS.lineTo: {
        const p1 = endPoint(el)
        if (!p1.equals(p0)) {
          const tangent = p1.sub(p0)
          ctx.doJoin(p.join, tangent)
          ctx.lastTan = tangent
          ctx.doLine(tangent, p1)
        } else {
          ctx.zeroLength = true
        }
        break
      }
      case DRAW_OPS.quadraticCurveTo: {
        const p1 = new Vec2(el[1]!, el[2]!)
        const p2 = new Vec2(el[3]!, el[4]!)
        if (!p1.equals(p0) || !p2.equals(p0)) {
          // PathSeg::tangents of a quad.
          const EPS = 1e-12
          const d01 = p1.sub(p0)
          const tan0 = d01.hypot2() > EPS ? d01 : p2.sub(p0)
          const d12 = p2.sub(p1)
          const tan1 = d12.hypot2() > EPS ? d12 : p2.sub(p0)
          ctx.doJoin(p.join, tan0)
          // QuadBez::raise: the cubic that is exactly this quad.
          ctx.doCubic(new CubicBez(p0, p0.add(p1.sub(p0).mul(2 / 3)), p2.add(p1.sub(p2).mul(2 / 3)), p2))
          ctx.lastTan = tan1
        } else {
          ctx.zeroLength = true
        }
        break
      }
      case DRAW_OPS.curveTo: {
        const c = new CubicBez(p0, new Vec2(el[1]!, el[2]!), new Vec2(el[3]!, el[4]!), endPoint(el))
        if (!c.p1.equals(p0) || !c.p2.equals(p0) || !c.p3.equals(p0)) {
          const [tan0, tan1] = c.tangents()
          ctx.doJoin(p.join, tan0)
          ctx.doCubic(c)
          ctx.lastTan = tan1
        } else {
          ctx.zeroLength = true
        }
        break
      }
      default: {
        if (!p0.equals(ctx.startPt)) {
          const tangent = ctx.startPt.sub(p0)
          ctx.doJoin(p.join, tangent)
          ctx.lastTan = tangent
          ctx.doLine(tangent, ctx.startPt)
        } else {
          // A single-point closed subpath is degenerate too.
          ctx.zeroLength = true
        }
        ctx.finishClosed()
      }
    }
  }
  ctx.finish()
}

/** Appends the elements of `from` to `out`. */
function extend(out: PathBuffer, from: PathBuffer): void {
  const data = from.data
  for (let i = 0; i < from.length;) {
    switch (data[i]) {
      case DRAW_OPS.moveTo:
        out.moveTo(data[i + 1]!, data[i + 2]!)
        i += 3
        break
      case DRAW_OPS.lineTo:
        out.lineTo(data[i + 1]!, data[i + 2]!)
        i += 3
        break
      case DRAW_OPS.curveTo:
        out.curveTo(data[i + 1]!, data[i + 2]!, data[i + 3]!, data[i + 4]!, data[i + 5]!, data[i + 6]!)
        i += 7
        break
      default:
        out.close()
        i += 1
    }
  }
}

/** kurbo extend_reversed (stroke.rs 385-395): the elements of a forward or backward path, which hold no close, back to front. */
function extendReversed(out: PathBuffer, from: PathBuffer): void {
  const data = from.data
  elementStarts.length = 0
  for (let i = 0; i < from.length; i += data[i] === DRAW_OPS.curveTo ? 7 : 3) {
    elementStarts.push(i)
  }
  for (let k = elementStarts.length - 1; k >= 1; k -= 1) {
    const previous = elementStarts[k - 1]!
    const previousEnd = previous + (data[previous] === DRAW_OPS.curveTo ? 7 : 3)
    const endX = data[previousEnd - 2]!
    const endY = data[previousEnd - 1]!
    const at = elementStarts[k]!
    if (data[at] === DRAW_OPS.lineTo) {
      out.lineTo(endX, endY)
    } else {
      out.curveTo(data[at + 3]!, data[at + 4]!, data[at + 1]!, data[at + 2]!, endX, endY)
    }
  }
}

/** The last point of a forward or backward path. */
function lastPoint(path: PathBuffer): Vec2 {
  return new Vec2(path.data[path.length - 2]!, path.data[path.length - 1]!)
}

/** Whether a forward or backward path holds no drawing element (BezPath::is_empty). */
function isEmpty(path: PathBuffer): boolean {
  return path.length <= 3
}

/**
 * kurbo Arc::to_cubic_beziers (arc.rs 77-180) for the unit circle about the origin from `startAngle` through
 * `sweepAngle`, each point mapped by the affine [a, b, c, d, e, f].
 */
function unitArc(out: PathBuffer, startAngle: number, sweepAngle: number, m: readonly number[]): void {
  const [a, b, c, d, e, f] = m as [number, number, number, number, number, number]
  const sign = signum(sweepAngle)
  const scaledErr = 1 / ARC_TOLERANCE
  // The number of subdivisions per ellipse for the tolerance; it may slightly underestimate a quadrant's error.
  const nErr = Math.max(Math.pow(1.1163 * scaledErr, 1 / 6), 3.999_999)
  const n = Math.ceil(nErr * Math.abs(sweepAngle) * (1 / (2 * Math.PI)))
  const angleStep = sweepAngle / n
  const armLen = (4 / 3) * Math.abs(Math.tan(0.25 * angleStep)) * sign
  let angle0 = startAngle
  let x0 = Math.cos(angle0)
  let y0 = Math.sin(angle0)
  for (let i = 0; i < n; i += 1) {
    const angle1 = angle0 + angleStep
    const x1 = x0 + armLen * Math.cos(angle0 + Math.PI / 2)
    const y1 = y0 + armLen * Math.sin(angle0 + Math.PI / 2)
    const x3 = Math.cos(angle1)
    const y3 = Math.sin(angle1)
    const x2 = x3 - armLen * Math.cos(angle1 + Math.PI / 2)
    const y2 = y3 - armLen * Math.sin(angle1 + Math.PI / 2)
    out.curveTo(a * x1 + c * y1 + e, b * x1 + d * y1 + f, a * x2 + c * y2 + e, b * x2 + d * y2 + f,
      a * x3 + c * y3 + e, b * x3 + d * y3 + f)
    angle0 = angle1
    x0 = x3
    y0 = y3
  }
}

/** kurbo round_join: the arc from center + norm, turning through `angle`. */
function roundJoin(out: PathBuffer, center: Vec2, norm: Vec2, angle: number): void {
  unitArc(out, Math.PI - angle, angle, [norm.x, norm.y, -norm.y, norm.x, center.x, center.y])
}

/** kurbo round_join_rev: the same arc mirrored, for the backward path. */
function roundJoinRev(out: PathBuffer, center: Vec2, norm: Vec2, angle: number): void {
  unitArc(out, Math.PI - angle, angle, [norm.x, norm.y, norm.y, -norm.x, center.x, center.y])
}

/** kurbo round_cap: the half circle from center + norm to center - norm. */
function roundCap(out: PathBuffer, center: Vec2, norm: Vec2): void {
  roundJoin(out, center, norm, Math.PI)
}

/** kurbo square_cap: from center + norm out by |norm| and across. */
function squareCap(out: PathBuffer, close: boolean, center: Vec2, norm: Vec2): void {
  const at = (x: number, y: number): [number, number] =>
    [norm.x * x - norm.y * y + center.x, norm.y * x + norm.x * y + center.y]
  out.lineTo(...at(1, 1))
  out.lineTo(...at(-1, 1))
  if (close) {
    out.close()
  } else {
    out.lineTo(...at(-1, 0))
  }
}

/** kurbo StrokeCtx (stroke.rs 397-612): the two sides of the subpath being stroked, and the outline so far. */
class StrokeCtx {
  startPt = Vec2.ZERO
  startNorm = Vec2.ZERO
  startTan = Vec2.ZERO
  lastPt = Vec2.ZERO
  lastTan = Vec2.ZERO
  /** If hypot < (hypot + dot) · joinThresh, the join is left out. */
  readonly joinThresh: number
  /** The subpath held a zero-length segment or closed on its start point (PDF 8.5.3.2). */
  zeroLength = false

  readonly p: StrokeParams
  readonly tolerance: number
  readonly out: PathBuffer

  constructor(p: StrokeParams, tolerance: number, out: PathBuffer) {
    this.p = p
    this.tolerance = tolerance
    this.out = out
    forwardPath.clear()
    backwardPath.clear()
    this.joinThresh = (2 * tolerance) / p.width
  }

  /** Appends the forward and backward paths to the outline, with the caps. */
  finish(): void {
    if (isEmpty(forwardPath)) {
      this.dot()
      return
    }
    const out = this.out
    extend(out, forwardPath)
    const returnP = lastPoint(backwardPath)
    const d = this.lastPt.sub(returnP)
    if (this.p.cap === CAP_BUTT) {
      out.lineTo(returnP.x, returnP.y)
    } else if (this.p.cap === CAP_ROUND) {
      roundCap(out, this.lastPt, d)
    } else {
      squareCap(out, false, this.lastPt, d)
    }
    extendReversed(out, backwardPath)
    if (this.p.cap === CAP_BUTT) {
      out.close()
    } else if (this.p.cap === CAP_ROUND) {
      roundCap(out, this.startPt, this.startNorm)
    } else {
      squareCap(out, true, this.startPt, this.startNorm)
    }
    forwardPath.clear()
    backwardPath.clear()
    this.zeroLength = false
  }

  /** Finishes a closed subpath: its two sides as two closed contours, joined at the start. */
  finishClosed(): void {
    if (isEmpty(forwardPath)) {
      this.dot()
      return
    }
    const out = this.out
    this.doJoin(this.p.join, this.startTan)
    extend(out, forwardPath)
    out.close()
    const last = lastPoint(backwardPath)
    out.moveTo(last.x, last.y)
    extendReversed(out, backwardPath)
    out.close()
    forwardPath.clear()
    backwardPath.clear()
    this.zeroLength = false
  }

  /**
   * PDF 8.5.3.2, which kurbo lacks: a degenerate subpath, a single-point closed one or one whose points coincide,
   * is painted only with round caps, as a filled circle about the point. With butt or square caps the caps'
   * orientation is undefined and nothing is painted.
   */
  dot(): void {
    if (this.zeroLength && this.p.cap === CAP_ROUND) {
      const norm = new Vec2(0.5 * this.p.width, 0)
      this.out.moveTo(this.lastPt.x + norm.x, this.lastPt.y)
      roundCap(this.out, this.lastPt, norm)
      roundCap(this.out, this.lastPt, norm.neg())
      this.out.close()
    }
    this.zeroLength = false
  }

  doJoin(join: number, tan0: Vec2): void {
    const scale = (0.5 * this.p.width) / tan0.hypot()
    const norm = new Vec2(-tan0.y, tan0.x).mul(scale)
    const p0 = this.lastPt
    if (forwardPath.length === 0) {
      forwardPath.moveTo(p0.x - norm.x, p0.y - norm.y)
      backwardPath.moveTo(p0.x + norm.x, p0.y + norm.y)
      this.startTan = tan0
      this.startNorm = norm
      return
    }
    const ab = this.lastTan
    const cd = tan0
    const cross = ab.cross(cd)
    const dot = ab.dot(cd)
    const hypot = Math.hypot(cross, dot)
    if (!(dot <= 0 || Math.abs(cross) >= hypot * this.joinThresh)) {
      return
    }
    // Not in kurbo: the inner side of a bevel, of a miter past its limit and of a round join runs through the
    // pivot, as kurbo's own miter within its limit does (and Skia's inner join). Straight across from one offset
    // to the next, it would cut a wedge out of the next segment wherever the one before is shorter than half the
    // width, a dash that starts just before a vertex for one. The inner side is the backward path when cross > 0,
    // as in the miter below.
    if (join === JOIN_BEVEL) {
      (cross > 0 ? backwardPath : forwardPath).lineTo(p0.x, p0.y)
      forwardPath.lineTo(p0.x - norm.x, p0.y - norm.y)
      backwardPath.lineTo(p0.x + norm.x, p0.y + norm.y)
    } else if (join === JOIN_MITER) {
      if (2 * hypot < (hypot + dot) * (this.p.miter * this.p.miter)) {
        const lastScale = (0.5 * this.p.width) / ab.hypot()
        const lastNorm = new Vec2(-ab.y, ab.x).mul(lastScale)
        if (cross > 0) {
          const fpLast = p0.sub(lastNorm)
          const fpThis = p0.sub(norm)
          const h = ab.cross(fpThis.sub(fpLast)) / cross
          const miterPt = fpThis.sub(cd.mul(h))
          forwardPath.lineTo(miterPt.x, miterPt.y)
          backwardPath.lineTo(p0.x, p0.y)
        } else if (cross < 0) {
          const fpLast = p0.add(lastNorm)
          const fpThis = p0.add(norm)
          const h = ab.cross(fpThis.sub(fpLast)) / cross
          const miterPt = fpThis.sub(cd.mul(h))
          backwardPath.lineTo(miterPt.x, miterPt.y)
          forwardPath.lineTo(p0.x, p0.y)
        }
      } else {
        (cross > 0 ? backwardPath : forwardPath).lineTo(p0.x, p0.y)
      }
      forwardPath.lineTo(p0.x - norm.x, p0.y - norm.y)
      backwardPath.lineTo(p0.x + norm.x, p0.y + norm.y)
    } else {
      const angle = Math.atan2(cross, dot)
      if (angle > 0) {
        backwardPath.lineTo(p0.x, p0.y)
        backwardPath.lineTo(p0.x + norm.x, p0.y + norm.y)
        roundJoin(forwardPath, p0, norm, angle)
      } else {
        forwardPath.lineTo(p0.x, p0.y)
        forwardPath.lineTo(p0.x - norm.x, p0.y - norm.y)
        roundJoinRev(backwardPath, p0, norm.neg(), -angle)
      }
    }
  }

  doLine(tangent: Vec2, p1: Vec2): void {
    const scale = (0.5 * this.p.width) / tangent.hypot()
    const norm = new Vec2(-tangent.y, tangent.x).mul(scale)
    forwardPath.lineTo(p1.x - norm.x, p1.y - norm.y)
    backwardPath.lineTo(p1.x + norm.x, p1.y + norm.y)
    this.lastPt = p1
  }

  doCubic(c: CubicBez): void {
    // The degenerate linear case first. The reference direction is the chord's, or the longer control arm's when
    // the chord is very short.
    const chord = c.p3.sub(c.p0)
    let chordRef = chord
    let chordRefHypot2 = chordRef.hypot2()
    const d01 = c.p1.sub(c.p0)
    if (d01.hypot2() > chordRefHypot2) {
      chordRef = d01
      chordRefHypot2 = chordRef.hypot2()
    }
    const d23 = c.p3.sub(c.p2)
    if (d23.hypot2() > chordRefHypot2) {
      chordRef = d23
      chordRefHypot2 = chordRef.hypot2()
    }
    // The control points projected onto the reference chord.
    const p0 = c.p0.dot(chordRef)
    const p1 = c.p1.dot(chordRef)
    const p2 = c.p2.dot(chordRef)
    const p3 = c.p3.dot(chordRef)
    const ENDPOINT_D = 0.01
    if (p3 <= p0 || p1 > p2 || p1 < p0 + ENDPOINT_D * (p3 - p0) || p2 > p3 - ENDPOINT_D * (p3 - p0)) {
      // Potentially a cusp inside.
      const x01 = d01.cross(chordRef)
      const x23 = d23.cross(chordRef)
      const x03 = chord.cross(chordRef)
      const thresh = this.tolerance * this.tolerance * chordRefHypot2
      if (x01 * x01 < thresh && x23 * x23 < thresh && x03 * x03 < thresh) {
        // The control points are nearly collinear; map back from the projection onto the reference chord.
        const midpoint = c.p0.midpoint(c.p3)
        const refVec = chordRef.div(chordRefHypot2)
        const refPt = midpoint.sub(refVec.mul(0.5 * (p0 + p3)))
        this.doLinear(c, [p0, p1, p2, p3], refPt, refVec)
        return
      }
    }
    // Both sides at once, appended to the two paths; the forward path is the offset by minus half the width.
    offsetCubicPair([c.p0.x, c.p0.y, c.p1.x, c.p1.y, c.p2.x, c.p2.y, c.p3.x, c.p3.y], 0.5 * this.p.width,
      this.tolerance, backwardPath, forwardPath)
    this.lastPt = c.p3
  }

  /**
   * A cubic that is in fact a line: `p` holds its control points projected onto the reference chord, and refPt,
   * refVec map a projection back. Always round joins, to model a cusp as the limit of finite curvature (Nehab).
   */
  doLinear(c: CubicBez, p: readonly [number, number, number, number], refPt: Vec2, refVec: Vec2): void {
    const [tan0, tan1] = c.tangents()
    this.lastTan = tan0
    // The cusps.
    const c0 = p[1] - p[0]
    const c1 = 2 * p[2] - 4 * p[1] + 2 * p[0]
    const c2 = p[3] - 3 * p[2] + 3 * p[1] - p[0]
    // Cusps right at the ends are discarded.
    const EPSILON = 1e-6
    for (const t of solveQuadratic(c0, c1, c2)) {
      if (t > EPSILON && t < 1 - EPSILON) {
        const mt = 1 - t
        const z = mt * (mt * mt * p[0] + 3 * t * (mt * p[1] + t * p[2])) + t * t * t * p[3]
        const at = refPt.add(refVec.mul(z))
        const tan = at.sub(this.lastPt)
        this.doJoin(JOIN_ROUND, tan)
        this.doLine(tan, at)
        this.lastTan = tan
      }
    }
    const tan = c.p3.sub(this.lastPt)
    this.doJoin(JOIN_ROUND, tan)
    this.doLine(tan, c.p3)
    this.lastTan = tan
    this.doJoin(JOIN_ROUND, tan1)
  }
}

/** Rust's f64::rem_euclid. */
function remEuclid(x: number, period: number): number {
  const r = x % period
  return r < 0 ? r + Math.abs(period) : r
}

const NEED_INPUT = 0
const TO_STASH = 1
const WORKING = 2
const FROM_STASH = 3

/**
 * kurbo dash_iter and DashIterator (stroke.rs 615-897), with `stable_dash_order` false: the dashed elements of
 * `inner`, one per call, then null. The dash that starts a subpath is held back and played after the subpath, so
 * that a dash running through a close is joined to it.
 */
function dashIterator(inner: () => PathEl | null, dashOffset: number, dashes: readonly number[]): () => PathEl | null {
  // An odd array is doubled (SVG's rule, which keeps dashes and gaps from swapping as the phase grows): only the
  // period doubles, as the active flag alternates through the array twice.
  let period = 0
  for (const dash of dashes) {
    period += dash
  }
  if (dashes.length % 2 === 1) {
    period *= 2
  }
  const offset = remEuclid(dashOffset, period)
  let initDashIx = 0
  let initDashRemaining = dashes[0]! - offset
  let initIsActive = true
  // The place in the array for the phase.
  while (initDashRemaining < 0) {
    initDashIx = (initDashIx + 1) % dashes.length
    initDashRemaining += dashes[initDashIx]!
    initIsActive = !initIsActive
  }

  let inputDone = false
  let closepathPending = false
  let dashIx = initDashIx
  let isActive = initIsActive
  let state = NEED_INPUT
  let currentSeg: Seg = [Vec2.ZERO, Vec2.ZERO]
  let t = 0
  let dashRemaining = initDashRemaining
  let segRemaining = 0
  let startPt = Vec2.ZERO
  let lastPt = Vec2.ZERO
  const stash: PathEl[] = []
  let stashIx = 0
  let needsMoveto = true
  // Whether the current subpath has read a drawing element: a close that ends one without any is ignored.
  let subpathDraws = false

  const resetPhase = (): void => {
    dashIx = initDashIx
    dashRemaining = initDashRemaining
    isActive = initIsActive
    needsMoveto = true
  }

  const handleClosepath = (): void => {
    if (state === TO_STASH) {
      // Looped back without breaking a dash: play it back as it is.
      stash.push([DRAW_OPS.closePath])
    } else if (isActive) {
      // Join the dash to the one in the stash, skipping its moveTo.
      stashIx = 1
    }
    state = FROM_STASH
    resetPhase()
  }

  const getInput = (): void => {
    for (;;) {
      if (closepathPending) {
        handleClosepath()
        break
      }
      const nextEl = inner()
      if (nextEl === null) {
        inputDone = true
        state = FROM_STASH
        return
      }
      const p0 = lastPt
      const op = nextEl[0]
      if (op === DRAW_OPS.moveTo) {
        if (stash.length > 0) {
          state = FROM_STASH
        }
        startPt = endPoint(nextEl)
        lastPt = startPt
        resetPhase()
        subpathDraws = false
        continue
      }
      if (op === DRAW_OPS.closePath) {
        // Not as kurbo, which handles such a close as the end of a closed dash: it plays the dash held back from
        // the subpath before from the wrong point, and strokes a segment it never read (from the origin, at
        // first). Dashed, a subpath with no segment draws nothing.
        if (!subpathDraws) {
          continue
        }
        subpathDraws = false
        closepathPending = true
        if (!p0.equals(startPt)) {
          currentSeg = [p0, startPt]
          segRemaining = segArclen(currentSeg, DASH_ACCURACY)
          lastPt = startPt
        } else {
          handleClosepath()
        }
        break
      }
      const points = [p0]
      for (let k = 1; k < nextEl.length; k += 2) {
        points.push(new Vec2(nextEl[k]!, nextEl[k + 1]!))
      }
      currentSeg = points
      segRemaining = segArclen(currentSeg, DASH_ACCURACY)
      lastPt = points[points.length - 1]!
      subpathDraws = true
      break
    }
    t = 0
  }

  /** Moves the arc length on to the next event. */
  const step = (): PathEl | null => {
    let result: PathEl | null = null
    if (state === TO_STASH && needsMoveto) {
      needsMoveto = false
      if (isActive) {
        result = [DRAW_OPS.moveTo, currentSeg[0]!.x, currentSeg[0]!.y]
      } else {
        state = WORKING
      }
    } else if (dashRemaining < segRemaining) {
      // The next event is a dash transition.
      const seg = segSubsegment(currentSeg, t, 1)
      const t1 = segInvArclen(seg, dashRemaining, DASH_ACCURACY)
      if (isActive) {
        result = segToEl(segSubsegment(seg, 0, t1))
        state = WORKING
      } else {
        const at = segEval(seg, t1)
        result = [DRAW_OPS.moveTo, at.x, at.y]
      }
      isActive = !isActive
      t += t1 * (1 - t)
      segRemaining -= dashRemaining
      dashIx += 1
      if (dashIx === dashes.length) {
        dashIx = 0
      }
      dashRemaining = dashes[dashIx]!
    } else {
      if (isActive) {
        result = segToEl(segSubsegment(currentSeg, t, 1))
      }
      dashRemaining -= segRemaining
      // Not as kurbo, which returns this piece to be stashed only after getInput: a subpath that ends on its start
      // inside its first dash has its close stashed at once there, so the piece would follow the close, drawn back
      // from the start as a loop after a chord. Stashed first, the dash plays back in path order.
      if (state === TO_STASH && result !== null) {
        stash.push(result)
        result = null
      }
      getInput()
    }
    return result
  }

  return () => {
    for (;;) {
      if (state === NEED_INPUT) {
        if (inputDone) {
          return null
        }
        getInput()
        if (inputDone) {
          return null
        }
        state = TO_STASH
      } else if (state === TO_STASH) {
        const el = step()
        if (el !== null) {
          stash.push(el)
        }
      } else if (state === WORKING) {
        const el = step()
        if (el !== null) {
          return el
        }
      } else if (stashIx < stash.length) {
        stashIx += 1
        return stash[stashIx - 1]!
      } else {
        stash.length = 0
        stashIx = 0
        if (inputDone) {
          return null
        }
        if (closepathPending) {
          closepathPending = false
          state = NEED_INPUT
        } else {
          state = TO_STASH
        }
      }
    }
  }
}

/** kurbo seg_to_el: the element that draws a segment from the current point. */
function segToEl(seg: Seg): PathEl {
  const op = seg.length === 2 ? DRAW_OPS.lineTo : seg.length === 3 ? DRAW_OPS.quadraticCurveTo : DRAW_OPS.curveTo
  return [op, ...seg.slice(1).flatMap((p) => [p.x, p.y])]
}

/** ParamCurve::eval of a line (Point::lerp), a quad or a cubic. */
function segEval(seg: Seg, t: number): Vec2 {
  if (seg.length === 2) {
    return seg[0]!.lerp(seg[1]!, t)
  }
  const mt = 1 - t
  if (seg.length === 3) {
    return seg[0]!.mul(mt * mt).add(seg[1]!.mul(mt * 2).add(seg[2]!.mul(t)).mul(t))
  }
  return new CubicBez(seg[0]!, seg[1]!, seg[2]!, seg[3]!).eval(t)
}

/** ParamCurve::subsegment of a line, a quad or a cubic. */
function segSubsegment(seg: Seg, t0: number, t1: number): Seg {
  if (seg.length === 2) {
    return [segEval(seg, t0), segEval(seg, t1)]
  }
  if (seg.length === 3) {
    const p0 = segEval(seg, t0)
    const p2 = segEval(seg, t1)
    return [p0, p0.add(seg[1]!.sub(seg[0]!).lerp(seg[2]!.sub(seg[1]!), t0).mul(t1 - t0)), p2]
  }
  const c = new CubicBez(seg[0]!, seg[1]!, seg[2]!, seg[3]!).subsegment(t0, t1)
  return [c.p0, c.p1, c.p2, c.p3]
}

/** ParamCurveArclen::arclen of a line, a quad (analytic) or a cubic (adaptive Gauss-Legendre). */
function segArclen(seg: Seg, accuracy: number): number {
  if (seg.length === 2) {
    return seg[1]!.sub(seg[0]!).hypot()
  }
  if (seg.length === 4) {
    return cubicArclen(seg[0]!, seg[1]!, seg[2]!, seg[3]!, accuracy, 0)
  }
  const [p0, p1, p2] = seg as [Vec2, Vec2, Vec2]
  const d2 = p0.sub(p1.mul(2)).add(p2)
  const a = d2.hypot2()
  const d1 = p1.sub(p0)
  const c = d1.hypot2()
  if (a < 5e-4 * c) {
    // A nearly straight quad, where the formula is unstable: Legendre-Gauss quadrature (Behdad, Pomax/BezierInfo-2
    // issue 77).
    const v0 = p0.mul(-0.492943519233745).add(p1.mul(0.430331482911935)).add(p2.mul(0.0626120363218102)).hypot()
    const v1 = p2.sub(p0).mul(0.4444444444444444).hypot()
    const v2 = p0.mul(-0.0626120363218102).sub(p1.mul(0.430331482911935)).add(p2.mul(0.492943519233745)).hypot()
    return v0 + v1 + v2
  }
  const b = 2 * d2.dot(d1)
  const sabc = Math.sqrt(a + b + c)
  const a2 = Math.pow(a, -0.5)
  const a32 = a2 * a2 * a2
  const c2 = 2 * Math.sqrt(c)
  const baC2 = b * a2 + c2
  const v0 = 0.25 * a2 * a2 * b * (2 * sabc - c2) + sabc
  // ba_c2 small (scale-invariantly, hence the a2): a quad with a sharp kink.
  if (baC2 * a2 < 1e-13) {
    return v0
  }
  return v0 + 0.25 * a32 * (4 * c * a - b * b) * Math.log(((2 * a + b) * a2 + 2 * sabc) / baC2)
}

const GAUSS_LEGENDRE_COEFFS_8: readonly (readonly [number, number])[] = [
  [0.3626837833783620, -0.1834346424956498], [0.3626837833783620, 0.1834346424956498],
  [0.3137066458778873, -0.5255324099163290], [0.3137066458778873, 0.5255324099163290],
  [0.2223810344533745, -0.7966664774136267], [0.2223810344533745, 0.7966664774136267],
  [0.1012285362903763, -0.9602898564975363], [0.1012285362903763, 0.9602898564975363],
]
const GAUSS_LEGENDRE_COEFFS_8_HALF: readonly (readonly [number, number])[] = [
  [0.3626837833783620, 0.1834346424956498], [0.3137066458778873, 0.5255324099163290],
  [0.2223810344533745, 0.7966664774136267], [0.1012285362903763, 0.9602898564975363],
]
const GAUSS_LEGENDRE_COEFFS_16_HALF: readonly (readonly [number, number])[] = [
  [0.1894506104550685, 0.0950125098376374], [0.1826034150449236, 0.2816035507792589],
  [0.1691565193950025, 0.4580167776572274], [0.1495959888165767, 0.6178762444026438],
  [0.1246289712555339, 0.7554044083550030], [0.0951585116824928, 0.8656312023878318],
  [0.0622535239386479, 0.9445750230732326], [0.0271524594117541, 0.9894009349916499],
]
const GAUSS_LEGENDRE_COEFFS_24_HALF: readonly (readonly [number, number])[] = [
  [0.1279381953467522, 0.0640568928626056], [0.1258374563468283, 0.1911188674736163],
  [0.1216704729278034, 0.3150426796961634], [0.1155056680537256, 0.4337935076260451],
  [0.1074442701159656, 0.5454214713888396], [0.0976186521041139, 0.6480936519369755],
  [0.0861901615319533, 0.7401241915785544], [0.0733464814110803, 0.8200019859739029],
  [0.0592985849154368, 0.8864155270044011], [0.0442774388174198, 0.9382745520027328],
  [0.0285313886289337, 0.9747285559713095], [0.0123412297999872, 0.9951872199970213],
]

/** kurbo arclen_quadrature_core: the quadrature about the midpoint, from its derivatives. */
function arclenQuadratureCore(coeffs: readonly (readonly [number, number])[], dm: Vec2, dm1: Vec2, dm2: Vec2): number {
  let sum = 0
  for (const [wi, xi] of coeffs) {
    const d = dm.add(dm2.mul(xi * xi))
    const dpx = d.add(dm1.mul(xi)).hypot()
    const dmx = d.sub(dm1.mul(xi)).hypot()
    sum += 1.5 * wi * (dpx + dmx)
  }
  return sum
}

/** kurbo arclen_rec: the cubic's arc length, by the quadrature its error estimate allows, or by halves. */
function cubicArclen(p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2, accuracy: number, depth: number): number {
  const d03 = p3.sub(p0)
  const d01 = p1.sub(p0)
  const d12 = p2.sub(p1)
  const d23 = p3.sub(p2)
  const lpLc = d01.hypot() + d12.hypot() + d23.hypot() - d03.hypot()
  const dd1 = d12.sub(d01)
  const dd2 = d23.sub(d12)
  // Without the factor 3 of the first derivative: the first derivative, the second, and half the third at the
  // midpoint.
  const dm = d01.add(d23).mul(0.25).add(d12.mul(0.5))
  const dm1 = dd2.add(dd1).mul(0.5)
  const dm2 = dd2.sub(dd1).mul(0.25)
  let est = 0
  for (const [wi, xi] of GAUSS_LEGENDRE_COEFFS_8) {
    const dNorm2 = dm.add(dm1.mul(xi)).add(dm2.mul(xi * xi)).hypot2()
    const ddNorm2 = dm1.add(dm2.mul(2 * xi)).hypot2()
    est += wi * (ddNorm2 / dNorm2)
  }
  // Rust's min, which a NaN estimate (a vanishing derivative) does not turn into endless halving.
  const est3 = est * est * est
  if (fmin(est3 * 2.5e-6, 3e-2) * lpLc < accuracy) {
    return arclenQuadratureCore(GAUSS_LEGENDRE_COEFFS_8_HALF, dm, dm1, dm2)
  }
  if (fmin(est3 * est3 * 1.5e-11, 9e-3) * lpLc < accuracy) {
    return arclenQuadratureCore(GAUSS_LEGENDRE_COEFFS_16_HALF, dm, dm1, dm2)
  }
  if (fmin(est3 * est3 * est3 * 3.5e-16, 3.5e-3) * lpLc < accuracy || depth >= 20) {
    return arclenQuadratureCore(GAUSS_LEGENDRE_COEFFS_24_HALF, dm, dm1, dm2)
  }
  // CubicBez::subdivide, by de Casteljau.
  const pm = new CubicBez(p0, p1, p2, p3).eval(0.5)
  return cubicArclen(p0, p0.midpoint(p1), p0.add(p1.mul(2)).add(p2).mul(0.25), pm, accuracy * 0.5, depth + 1)
    + cubicArclen(pm, p1.add(p2.mul(2)).add(p3).mul(0.25), p2.midpoint(p3), p3, accuracy * 0.5, depth + 1)
}

/**
 * ParamCurveArclen::inv_arclen: the parameter at arc length `arclen` from the start, by kurbo's ITP solver on arc
 * lengths of ever smaller pieces. A line has its own exact form.
 */
function segInvArclen(seg: Seg, arclen: number, accuracy: number): number {
  if (seg.length === 2) {
    return arclen / seg[1]!.sub(seg[0]!).hypot()
  }
  if (arclen <= 0) {
    return 0
  }
  const totalArclen = segArclen(seg, accuracy)
  if (arclen >= totalArclen) {
    return 1
  }
  let tLast = 0
  let arclenLast = 0
  const epsilon = accuracy / totalArclen
  const n = 1 - fmin(Math.ceil(Math.log2(epsilon)), 0)
  const innerAccuracy = accuracy / n
  const f = (at: number): number => {
    const arc = at > tLast
      ? segArclen(segSubsegment(seg, tLast, at), innerAccuracy)
      : -segArclen(segSubsegment(seg, at, tLast), innerAccuracy)
    arclenLast += arc
    tLast = at
    return arclenLast - arclen
  }
  return solveItp(f, 0, 1, epsilon, 1, 0.2, -arclen, totalArclen - arclen)
}

/**
 * kurbo solve_itp (common.rs 678-748; Oliveira and Takahashi's ITP method, k2 = 2): a root of f in [a, b], where
 * ya = f(a) < 0 < yb = f(b), to within epsilon; the midpoint of the final bracket.
 */
function solveItp(f: (x: number) => number, a: number, b: number, epsilon: number, n0: number, k1: number,
  ya: number, yb: number): number {
  // `as usize` saturates, and takes NaN to 0.
  const halvings = Math.ceil(Math.log2((b - a) / epsilon)) - 1
  const n12 = halvings > 0 ? halvings : 0
  let scaledEpsilon = epsilon * 2 ** (n0 + n12)
  while (b - a > 2 * epsilon) {
    const x12 = 0.5 * (a + b)
    const r = scaledEpsilon - 0.5 * (b - a)
    const xf = (yb * a - ya * b) / (yb - ya)
    const sigma = x12 - xf
    const delta = k1 * ((b - a) * (b - a))
    const xt = delta <= Math.abs(x12 - xf) ? xf + copysign(delta, sigma) : x12
    const xitp = Math.abs(xt - x12) <= r ? xt : x12 - copysign(r, sigma)
    const yitp = f(xitp)
    if (yitp > 0) {
      b = xitp
      yb = yitp
    } else if (yitp < 0) {
      a = xitp
      ya = yitp
    } else {
      return xitp
    }
    scaledEpsilon *= 0.5
  }
  return 0.5 * (a + b)
}
