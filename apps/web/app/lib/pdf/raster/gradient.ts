/**
 * The gradient paints (docs/pdf-viewer.md § The WebGPU renderer, *Paints and layers*): an axial or radial shading's
 * parameter at a pixel and its colour from pdf.js's own stops, as Canvas 2D evaluates the gradient pdf.js gives it.
 *
 * Ported from Vello 0.4.0 (git 570f0c4): vello_common/src/encode.rs 110-160, 607-760, 1015-1036 and
 * vello_gpu_shaders/shaders/helpers/gradient.wesl 56, 274-303, Apache-2.0 OR MIT, Copyright 2025-2026 the Vello
 * Authors, THIRD_PARTY_NOTICES § 8.
 * Changed: pdf.js's stops evaluated exactly as Canvas 2D evaluates them, with no lookup table; the extend is always
 * pad, since pdf.js's worker has turned Extend into stops (W 27992-28000); f64 set-up.
 * Also ports pdf.js 6.5.438 areConic and _createReversedGradient (build/pdf.mjs 8988-8995, 9023-9044), Apache-2.0,
 * Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 */
import { invert, multiply, type Mat6 } from '../scene/matrix.ts'

/** A pdf.js stop: offset and straight rgba8 (r low; `transparent` is 0). */
export interface GradientStop { t: number; rgba: number }
export const RadialKind = { WellBehaved: 0, Strip: 1, FocalOnCircle: 2, Focal: 3 } as const
export const NEGATE_ROOT = 4
export interface GradientParams { radial: boolean; m: Mat6; kind: number; param: number; scale: number; bias: number }

/** Vello's SCALAR_NEARLY_ZERO (vello_common/src/math.rs 34). */
const NEARLY_ZERO = 1 / (1 << 12)

/** encode.rs unit_to_line: the unit vector onto the line from p0 to p1. */
function unitToLine(p0: readonly [number, number], p1: readonly [number, number]): Mat6 {
  return [p1[1] - p0[1], p0[0] - p1[0], p1[0] - p0[0], p1[1] - p0[1], p0[0], p0[1]]
}

/** encode.rs ts_from_line_to_line: the line s1 s2 onto the line d1 d2. Null when s1 and s2 are equal. */
function lineToLine(s1: readonly [number, number], s2: readonly [number, number], d1: readonly [number, number],
  d2: readonly [number, number]): Mat6 | null {
  const inverse = invert(unitToLine(s1, s2))
  return inverse === null ? null : multiply(unitToLine(d1, d2), inverse)
}

/** `device` maps the shading's space to frame px. Null where Canvas 2D paints nothing: equal points, equal circles, a singular matrix. */
export function gradientParams(type: 'axial' | 'radial', p0: readonly [number, number], p1: readonly [number, number],
  r0: number, r1: number, device: Readonly<Mat6>): GradientParams | null {
  const inverse = invert(device)
  if (inverse === null) {
    return null
  }
  if (type === 'axial') {
    const base = lineToLine(p0, p1, [0, 0], [1, 0])
    return base === null ? null : { radial: false, m: multiply(base, inverse), kind: 0, param: 0, scale: 1, bias: 0 }
  }
  if (p0[0] === p1[0] && p0[1] === p1[1] && r0 === r1) {
    return null
  }
  const dRadius = r1 - r0
  let base: Mat6
  let kind: number
  let param = 0
  let scale = 1
  let bias = 0
  if (Math.hypot(p1[0] - p0[0], p1[1] - p0[1]) <= NEARLY_ZERO) {
    // Concentric (encode.rs 136-143). Circles equal within the tolerance paint nothing, as equal ones do.
    if (Math.abs(dRadius) <= NEARLY_ZERO) {
      return null
    }
    const outer = Math.max(r0, r1)
    base = multiply([1 / outer, 0, 0, 1 / outer, 0, 0], [1, 0, 0, 1, -p1[0], -p1[1]])
    kind = RadialKind.WellBehaved
    scale = outer / dRadius
    bias = -r0 / dRadius
  } else {
    base = lineToLine(p0, p1, [0, 0], [1, 0])!
    const dCenter = Math.hypot(p0[0] - p1[0], p0[1] - p1[1])
    if (Math.abs(r1 - r0) <= NEARLY_ZERO) {
      // Equal radii, a strip (encode.rs 148-152).
      const scaledR0 = r1 / dCenter
      kind = RadialKind.Strip
      param = scaledR0 * scaledR0
    } else {
      // FocalData::create (encode.rs 617-660).
      const fr0 = r0 / dCenter
      let fr1 = r1 / dCenter
      let swapped = false
      let focalX = fr0 / (fr0 - fr1)
      if (Math.abs(focalX - 1) <= NEARLY_ZERO) {
        base = multiply([-1, 0, 0, 1, 0, 0], multiply([1, 0, 0, 1, -1, 0], base))
        // Vello swaps r0 and r1; only r1 is read after.
        fr1 = fr0
        focalX = 0
        swapped = true
      }
      base = multiply(lineToLine([focalX, 0], [1, 0], [0, 0], [1, 0])!, base)
      const focalR1 = fr1 / Math.abs(1 - focalX)
      const onCircle = Math.abs(1 - focalR1) <= NEARLY_ZERO
      base = onCircle
        ? multiply([0.5, 0, 0, 0.5, 0, 0], base)
        : multiply([focalR1 / (focalR1 * focalR1 - 1), 0, 0, 1 / Math.sqrt(Math.abs(focalR1 * focalR1 - 1)), 0, 0], base)
      base = multiply([Math.abs(1 - focalX), 0, 0, Math.abs(1 - focalX), 0, 0], base)
      // RadialKind::focal (encode.rs 716-745), packed as vello_gpu's encode_radial_gradient packs it.
      const flipped = 1 - focalX < 0
      kind = onCircle ? RadialKind.FocalOnCircle
        : focalR1 > 1 ? RadialKind.WellBehaved
          : RadialKind.Focal | (swapped || flipped ? NEGATE_ROOT : 0)
      const sign = flipped ? -1 : 1
      const offset = Math.abs(focalX) <= NEARLY_ZERO ? 0 : focalX
      ;[scale, bias] = swapped ? [-sign, 1 - offset] : [sign, offset]
      param = 1 / focalR1
    }
  }
  return { radial: true, m: multiply(base, inverse), kind, param, scale, bias }
}

/** Vello's calculate_radial_gradient: [t, valid] at gradient-space (x, y). */
export function radialT(p: GradientParams, x: number, y: number): [number, boolean] {
  let t: number
  let valid = true
  switch (p.kind & 3) {
    case RadialKind.WellBehaved:
      t = Math.sqrt(x * x + y * y) - x * p.param
      break
    case RadialKind.Strip: {
      const p1 = p.param - y * y
      valid = p1 >= 0
      t = x + Math.sqrt(p1)
      break
    }
    case RadialKind.FocalOnCircle:
      t = x + y * y / x
      valid = t >= 0 && x !== 0
      break
    default: {
      const discriminant = x * x - y * y
      const root = Math.sqrt(discriminant)
      t = ((p.kind & NEGATE_ROOT) !== 0 ? -root : root) - x * p.param
      valid = discriminant >= 0 && t >= 0
    }
  }
  return [p.scale * t + p.bias, valid]
}

/** pdf.js's `[offset, "#rrggbb" | "transparent"]` pairs (W 27941-28000) as stops. */
export function parseStops(colorStops: readonly (readonly [number, string])[]): GradientStop[] {
  return colorStops.map(([t, colour]) => {
    if (colour === 'transparent') {
      return { t, rgba: 0 }
    }
    const rgb = parseInt(colour.slice(1), 16)
    return { t, rgba: ((rgb >>> 16) & 0xff | rgb & 0xff00 | (rgb & 0xff) << 16 | 0xff << 24) >>> 0 }
  })
}

/** The colour the shader computes at t: the last stop at or before t (a later one wins a tie; the first below it), straight interpolation to the next, premultiplied; [r, g, b, a] in 0..1. */
export function stopColour(stops: readonly GradientStop[], t: number): [number, number, number, number] {
  // The shader reads the offsets as f32.
  let lo = 0
  let hi = stops.length - 1
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1
    if (Math.fround(stops[mid]!.t) <= t) {
      lo = mid
    } else {
      hi = mid - 1
    }
  }
  const ca = stops[lo]!.rgba
  const straight = [ca & 0xff, (ca >>> 8) & 0xff, (ca >>> 16) & 0xff, ca >>> 24].map((byte) => byte / 255)
  if (lo + 1 < stops.length) {
    const ta = Math.fround(stops[lo]!.t)
    const cb = stops[lo + 1]!.rgba
    const k = Math.min(Math.max((t - ta) / Math.max(Math.fround(stops[lo + 1]!.t) - ta, 1e-30), 0), 1)
    // WGSL mix(a, b, k) = a (1 - k) + b k.
    for (let c = 0; c < 4; c += 1) {
      straight[c] = straight[c]! * (1 - k) + (((cb >>> (8 * c)) & 0xff) / 255) * k
    }
  }
  const alpha = straight[3]!
  return [straight[0]! * alpha, straight[1]! * alpha, straight[2]! * alpha, alpha]
}

/** pdf.js areConic (B 8988-8995): the circles do not contain each other, so pdf.js draws the reversed gradient first. */
export function areConic(p0: readonly [number, number], r0: number, p1: readonly [number, number], r1: number): boolean {
  const dist = Math.hypot(p0[0] - p1[0], p0[1] - p1[1])
  return dist + r1 > r0 && dist + r0 > r1
}

/** _createReversedGradient (B 9023-9044): the circles swapped and the stops mirrored. */
export function reversedStops(stops: readonly GradientStop[]): GradientStop[] {
  return stops.map(({ t, rgba }) => ({ t: 1 - t, rgba })).reverse()
}
