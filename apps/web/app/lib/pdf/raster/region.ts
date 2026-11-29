/**
 * One job of the raster worker (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Stage 5: text): the page tree walked
 * in paint order into one target's draw list, each row either drawn as pdf.js's Canvas 2D draws it or recorded as not
 * drawn.
 *
 * Ported from pdf.js 6.5.438 (build/pdf.mjs 9604-9638, 10180-10255, 11030-11060, 11150-11222, 11247-11478,
 * 11609-11640, 12100-12148, 12246-12338: `drawImageAtIntegerCoords`, `_createMaskCanvas`, `endText`, `paintChar`,
 * `showText`, `showType3Text`, `beginGroup`, `paintInlineImageXObject`, `getSinglePixelWidth`, `getScaleForStroking`
 * and `rescaleAndStroke`), Apache-2.0, Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: pdf.js's image and mask placement, group-in-place rule and stroke width floor applied to scene rows, not a
 * canvas; a translucent group is drawn in place only when it holds one paint; glyphs are filled, stroked and clipped
 * as paths from the document's outline store, a glyph with no outline is drawn by a painter whose coverage becomes
 * strips, and a Type 3 glyph's rows are walked under its matrix in the state of the text that shows it.
 */
import { boxThrough, IDENTITY, invert, maxScale, multiply, type Mat6 } from '../scene/matrix.ts'
import { DRAW_OPS } from '../scene/ops.ts'
import { ClipKind, CompInherit, Flag, GlyphFlag, isContainer, Kind, PaintKind, StyleInherit, type PageScene } from '../scene/scene.ts'
import { missingEmBox } from '../scene/text.ts'
import { Lines, PathBuffer } from './buffers.ts'
import { ClipCache, intersectStrips, PASS, type ClipRaster, type StripRun } from './clip.ts'
import { ListBuilder, premulRgba8 } from './encode.ts'
import { flattenFill, TOLERANCE } from './flatten.ts'
import type { GlyphStore } from './glyphs.ts'
import { coverageStrips, inkBox, missingPlacement } from './missing.ts'
import { Filter, INSTANCE_WORDS, NO_SLOT, NotDrawn, PAINT_TYPE_SHIFT, PaintType, type DrawList, type GlyphPainter,
  type RegionStats } from './protocol.ts'
import { mipLevel, smoothing, textureSize } from './sampling.ts'
import { renderStrips, Strips } from './strips.ts'
import { strokeScale, strokeToFill, type StrokeParams } from './stroke.ts'
import { makeTiles, sortTiles, Tiles } from './tiles.ts'

export interface RegionJob { width: number; height: number; transform: Readonly<Mat6>; dpr: number }
export interface RegionResult { list: DrawList; notDrawn: Int32Array<ArrayBuffer>; stats: RegionStats }
/** A reading as the worker holds it: its scene, what its optional content shows, its inline image sizes and its glyphs' outline slots. */
export interface RegionReading { scene: PageScene; ocVisible: Uint8Array; inlineSizes: Uint32Array; slots: Int32Array }

/** A row whose box under the job's transform misses the target by more than this is not walked: pdf.js's one-device-pixel line floor reaches past a hairline's box. */
const CULL_MARGIN = 2

const UNIT_SQUARE = [DRAW_OPS.moveTo, 0, 0, DRAW_OPS.lineTo, 1, 0, DRAW_OPS.lineTo, 1, 1, DRAW_OPS.lineTo, 0, 1,
  DRAW_OPS.closePath]

/** The showing text's state, for the rows of a Type 3 glyph's procedure. */
interface Use {
  /** The page-tree Text row every notDrawn entry inside the glyph is recorded against. */
  row: number
  /** Paint ids, -1 for none. */
  fill: number
  stroke: number
  /** Resolved: what a row inside takes for an inherited alpha (CompInherit) or stroke field (StyleInherit). */
  fillAlpha: number
  strokeAlpha: number
  width: number
  cap: StrokeParams['cap']
  join: StrokeParams['join']
  miter: number
  dash: readonly number[]
  phase: number
  depth: number
}

/**
 * pdf.js drawImageAtIntegerCoords (B 9604-9638), for an image drawn at (destX, destY, destW, destH) under `m`: when
 * `m` is axis-aligned or a quarter turn, the map from the image's unit square (row 0 at the top) onto the whole
 * device px rectangle pdf.js draws it into; null otherwise, where pdf.js draws it under `m` as it is.
 */
function integerPlacement(m: Readonly<Mat6>, destX: number, destY: number, destW: number, destH: number): Mat6 | null {
  const [a, b, c, d, tx, ty] = m
  if (b === 0 && c === 0) {
    const rTlX = Math.round(destX * a + tx)
    const rTlY = Math.round(destY * d + ty)
    const rWidth = Math.abs(Math.round((destX + destW) * a + tx) - rTlX) || 1
    const rHeight = Math.abs(Math.round((destY + destH) * d + ty) - rTlY) || 1
    return [Math.sign(a) * rWidth, 0, 0, Math.sign(d) * rHeight, rTlX, rTlY]
  }
  if (a === 0 && d === 0) {
    const rTlX = Math.round(destY * c + tx)
    const rTlY = Math.round(destX * b + ty)
    const rWidth = Math.abs(Math.round((destY + destH) * c + tx) - rTlX) || 1
    const rHeight = Math.abs(Math.round((destX + destW) * b + ty) - rTlY) || 1
    // The quarter turn: the image's x runs along the device's y, and its y along the device's x.
    return [0, Math.sign(b) * rHeight, Math.sign(c) * rWidth, 0, rTlX, rTlY]
  }
  return null
}

/** pdf.js getSinglePixelWidth (B 12246-12255) for an em-to-device matrix: one device px in em units. */
function singlePixel(m: Readonly<Mat6>): number {
  if (m[1] === 0 && m[2] === 0) {
    return 1 / Math.min(Math.abs(m[0]), Math.abs(m[3]))
  }
  const absDet = Math.abs(m[0] * m[3] - m[2] * m[1])
  return Math.max(Math.hypot(m[0], m[2]), Math.hypot(m[1], m[3])) / absDet
}

/** Draws scene rows [0, treeEnd) into a width x height target. Throws on a broken invariant (more than 2^24 tiles, MAX_DATA_ROWS). */
export function runRegion(reading: RegionReading, store: GlyphStore, painter: GlyphPainter, job: RegionJob): RegionResult {
  const started = performance.now()
  const { scene, ocVisible, inlineSizes, slots } = reading
  const { width, height, dpr } = job
  const { kind, flags, parent, end, bbox, clip, xform, fill, stroke, style, comp, d0, d1, fontSize } = scene.obj
  const { paints, styles, comps, clips, pathData, glyphs, clipRows } = scene
  const lines = new Lines()
  const tiles = new Tiles()
  const outline = new PathBuffer()
  // A stroke's path divided by pdf.js's per-axis stroke scale.
  let scaled = new Float64Array(1024)
  // A leaf's own strips, and the same intersected with its clip chain; both live for one paint only.
  const shapes = new Strips()
  const clipped = new Strips()
  const builder = new ListBuilder(width, height)
  const notDrawn: number[] = []
  let rows = 0
  let tileCount = 0
  let stripCount = 0
  let glyphCount = 0

  const x = scene.xforms
  const local = (id: number): Mat6 => [x[6 * id]!, x[6 * id + 1]!, x[6 * id + 2]!, x[6 * id + 3]!, x[6 * id + 4]!, x[6 * id + 5]!]
  /** Glyph g of a run under `rowXform` (em, or glyph space, to page; no translation) at its own origin, to target px. */
  const glyphMatrix = (transform: Readonly<Mat6>, rowXform: number, g: number): Mat6 =>
    multiply(transform, [x[6 * rowXform]!, x[6 * rowXform + 1]!, x[6 * rowXform + 2]!, x[6 * rowXform + 3]!, glyphs.x[g]!, glyphs.y[g]!])

  /** The strips of `lines`, appended to `out`; null when there are none. */
  const strips = (evenOdd: boolean, out: Strips): StripRun | null => {
    makeTiles(lines, width, height, tiles)
    sortTiles(tiles)
    tileCount += tiles.count
    const first = out.count
    renderStrips(tiles, lines, evenOdd, out)
    stripCount += out.count - first
    return out.count > first ? { store: out, start: first, end: out.count } : null
  }
  /** The strips of path[start, end) under `m`, appended to `out`; null when there are none. */
  const rasterise = (path: ArrayLike<number>, start: number, stop: number, m: Readonly<Mat6>, evenOdd: boolean,
    out: Strips): StripRun | null => {
    lines.clear()
    flattenFill(path, start, stop, m, width, height, lines)
    return strips(evenOdd, out)
  }

  /** The clip nodes' own strips in one coordinate frame: the page's, or a Type 3 glyph's under its matrix. */
  const clipRaster = (transform: Readonly<Mat6>): ClipRaster => (node, out) => {
    const start = clips.d0[node]!
    const stop = start + clips.d1[node]!
    if (clips.kind[node] === ClipKind.Path) {
      // A scene path's d0 and d1 are its offset and length in pathData.
      return rasterise(pathData, start, stop, multiply(transform, local(clips.xform[node]!)), clips.evenOdd[node] === 1, out)
    }
    // pdf.js endText (B 11030-11060): every glyph pushed in modes 4 to 7 is added to one Path2D, clipped nonzero; a
    // glyph with no outline is pushed without a path, and a text object that pushed nothing sets no clip.
    lines.clear()
    let pushed = false
    for (let k = start; k < stop; k += 1) {
      const r = clipRows[k]!
      // pdf.js pushes no glyph where its content is not visible (B 11369).
      let hidden = false
      for (let p = parent[r]!; p >= 0 && !hidden; p = parent[p]!) {
        hidden = kind[p] === Kind.OptionalContent && ocVisible[d0[p]!] === 0
      }
      if (hidden) {
        continue
      }
      for (let g = d0[r]!; g < d0[r]! + d1[r]!; g += 1) {
        if ((glyphs.flags[g]! & GlyphFlag.NotInFont) !== 0) {
          continue
        }
        pushed = true
        const slot = slots[g]!
        if (slot >= 0) {
          const from = store.starts[slot]!
          flattenFill(store.data, from, from + store.lengths[slot]!, glyphMatrix(transform, xform[r]!, g), width, height, lines)
        }
      }
    }
    // No lines with something pushed is a clip of nothing: strips answers null.
    return pushed ? strips(false, out) : PASS
  }
  const pageClips = new ClipCache(scene, clipRaster(job.transform))
  // One per Type 3 depth, re-aimed at each glyph drawn there.
  const innerClips: ClipCache[] = []

  /**
   * pdf.js showType3Text (B 11422-11478): each glyph's procedure, its `Type3Glyph` rows out of the tree, walked under
   * the glyph's matrix in the showing text's state `inner`, its own clips cut by the text's clip chain.
   */
  const drawType3 = (row: number, transform: Readonly<Mat6>, inner: Use, cache: ClipCache): void => {
    // pdf.js's worker refuses a Type 3 font inside itself; a scene that nests deeper draws nothing rather than fail.
    if (inner.depth > scene.fonts.length) {
      return
    }
    const outer = cache.get(clip[row]!)
    if (outer === null) {
      return
    }
    const font = scene.fonts[glyphs.font[d0[row]!]!]!
    const glyphClips = innerClips[inner.depth] ??= new ClipCache(scene, clipRaster(IDENTITY))
    for (let g = d0[row]!; g < d0[row]! + d1[row]!; g += 1) {
      const container = font.procs[scene.strings[glyphs.code[g]!]!]
      // A glyph with no procedure draws nothing, and the run's other glyphs still draw.
      if ((glyphs.flags[g]! & GlyphFlag.NotInFont) !== 0 || container === undefined) {
        continue
      }
      const u = glyphMatrix(transform, xform[row]!, g)
      glyphClips.reset(clipRaster(u), outer)
      walk(container + 1, end[container]!, u, inner, glyphClips)
      glyphCount += 1
    }
  }

  /** Rows [first, last) under `transform` (their space to target px), inside a Type 3 glyph when `use` is set. */
  const walk = (first: number, last: number, transform: Readonly<Mat6>, use: Use | null, cache: ClipCache): void => {
    const matrixOf = (id: number): Mat6 => multiply(transform, local(id))
    /** A row's stroke fields; inside a Type 3 glyph, the showing text's for each field its procedure left unset. */
    const strokeStyle = (s: number): StrokeParams => {
      const inherit = use === null ? 0 : styles.inherit[s]!
      const dashStart = styles.dashStart[s]!
      return {
        width: use !== null && (inherit & StyleInherit.Width) !== 0 ? use.width : styles.width[s]!,
        cap: use !== null && (inherit & StyleInherit.Cap) !== 0 ? use.cap : styles.cap[s] as StrokeParams['cap'],
        join: use !== null && (inherit & StyleInherit.Join) !== 0 ? use.join : styles.join[s] as StrokeParams['join'],
        miter: use !== null && (inherit & StyleInherit.Miter) !== 0 ? use.miter : styles.miter[s]!,
        dash: use !== null && (inherit & StyleInherit.Dash) !== 0 ? use.dash
          : Array.from(scene.dashes.subarray(dashStart, dashStart + styles.dashCount[s]!)),
        phase: use !== null && (inherit & StyleInherit.Dash) !== 0 ? use.phase : styles.dashPhase[s]!,
      }
    }

    // The translucent groups drawn in place: where each ends, and the product of the alphas open there. It only ever
    // multiplies: dividing an alpha back out would leave a rounding error behind it.
    const groupEnds: number[] = []
    const groupProducts: number[] = []
    let groupAlpha = 1
    // Where the outermost group drawn in place for a layer ends. pdf.js starts a layer's content at ca 1 CA 1, so
    // inside it nothing takes a Type 3 glyph's showing text's alpha again.
    let layerEnd = -1

    let row = first
    while (row < last) {
      while (groupEnds.length > 0 && row >= groupEnds.at(-1)!) {
        groupEnds.pop()
        groupProducts.pop()
        groupAlpha = groupProducts.at(-1) ?? 1
      }
      rows += 1
      const k = kind[row]!
      const f = flags[row]!
      // Skipped with the subtree and not recorded: an inactive row, hidden optional content (an index ocVisible lacks
      // is visible), a soft mask's content, which draws the mask and never the page, and a row the scene noted.
      if ((f & Flag.Active) === 0 || (k === Kind.OptionalContent && ocVisible[d0[row]!] === 0) || k === Kind.SoftMask
        || (f & Flag.NotDrawn) !== 0) {
        row = end[row]!
        continue
      }
      // Comparisons that a NaN box fails keep the row: a box made of infinities cannot be culled.
      const box = boxThrough(transform, [bbox[4 * row]!, bbox[4 * row + 1]!, bbox[4 * row + 2]!, bbox[4 * row + 3]!])
      if (box[0] > width + CULL_MARGIN || box[1] > height + CULL_MARGIN || box[2] < -CULL_MARGIN || box[3] < -CULL_MARGIN) {
        row = end[row]!
        continue
      }
      const c = comp[row]!
      // Inside a Type 3 glyph, everything not drawn is the showing text's.
      const owner = use?.row ?? row
      const inherit = use === null || row < layerEnd ? 0 : comps.inherit[c]!

      if (k === Kind.Group) {
        // pdf.js decides on the context's globalAlpha (B 11622), which a procedure that set none has from the text.
        const alpha = (inherit & CompInherit.FillAlpha) !== 0 ? use!.fillAlpha : comps.fillAlpha[c]!
        if ((f & (Flag.Knockout | Flag.Gray)) !== 0 || comps.blend[c] !== 0 || comps.mask[c]! >= 0) {
          notDrawn.push(owner, NotDrawn.GroupLayer)
          row = end[row]!
          continue
        }
        if (alpha === 1) {
          row += 1
          continue
        }
        if (alpha === 0) {
          row = end[row]!
          continue
        }
        // A layer holding one paint, composited at alpha a, is that paint at alpha a. Each glyph's fill and stroke
        // is a paint of its own, which may overlap the next; a Type 3 run counts as two, so no glyph procedure is
        // ever drawn under a group's alpha.
        let count = 0
        for (let q = row + 1; q < end[row]! && count < 2;) {
          const kq = kind[q]!
          if (kq === Kind.SoftMask) {
            q = end[q]!
            continue
          }
          if (kq === Kind.Path) {
            count += ((flags[q]! & Flag.Fill) !== 0 ? 1 : 0) + ((flags[q]! & Flag.Stroke) !== 0 ? 1 : 0)
          } else if (kq === Kind.Text) {
            if ((flags[q]! & (Flag.Invisible | Flag.ClipOnly)) === 0 && d1[q]! > 0) {
              const fontKind = scene.fonts[glyphs.font[d0[q]!]!]!.kind
              count += fontKind === 'type3' ? 2 : fontKind === 'invalid' ? 1
                : d1[q]! * (((flags[q]! & Flag.Fill) !== 0 ? 1 : 0) + ((flags[q]! & Flag.Stroke) !== 0 ? 1 : 0))
            }
          } else if (kq === Kind.Image || kq === Kind.ImageMask || kq === Kind.Shading) {
            count += 1
          }
          q += 1
        }
        if (count !== 1) {
          notDrawn.push(owner, NotDrawn.GroupLayer)
          row = end[row]!
          continue
        }
        groupAlpha *= alpha
        groupEnds.push(end[row]!)
        groupProducts.push(groupAlpha)
        layerEnd = Math.max(layerEnd, end[row]!)
        row += 1
        continue
      }
      // Forms, annotations and shown optional content are walked into: their clips are in their children's chains.
      if (isContainer(k)) {
        row += 1
        continue
      }

      const leaf = row
      row += 1
      if (comps.blend[c] !== 0) {
        notDrawn.push(owner, NotDrawn.Blend)
        continue
      }
      if (comps.mask[c]! >= 0) {
        notDrawn.push(owner, NotDrawn.SoftMask)
        continue
      }
      if (comps.transfer[c]! >= 0) {
        notDrawn.push(owner, NotDrawn.Transfer)
        continue
      }
      if (k === Kind.Shading) {
        notDrawn.push(owner, NotDrawn.Shading)
        continue
      }
      if (k === Kind.Path && d0[leaf]! < 0) {
        continue
      }

      // The leaf's clip chain, built when it first draws something: undefined for no clip, null when it clips
      // everything. Inside a Type 3 glyph, no clip of its own is the showing text's chain (the cache's base).
      let chain: StripRun | null | undefined
      let chainRead = false
      /** Clips the leaf's own strips and adds them to the list, with the paint's words. */
      const draw = (own: StripRun | null, payload: number, paint: number, slot: number, filter: number): void => {
        if (!chainRead) {
          chain = cache.get(clip[leaf]!)
          chainRead = true
        }
        if (own === null || chain === null) {
          return
        }
        if (chain === undefined) {
          builder.strips(own.store, own.start, own.end, payload, paint, slot, filter)
          return
        }
        clipped.clear()
        intersectStrips(own, chain, clipped)
        if (clipped.count > 0) {
          builder.strips(clipped, 0, clipped.count, payload, paint, slot, filter)
        }
      }
      // Shading and Tiling paints are recorded once per row, whichever of its paints have them.
      let patterns = 0
      /** The paint's premultiplied colour, or null when it draws nothing; records a pattern paint. */
      const solid = (paint: number, alpha: number): number | null => {
        const pk = paints.kind[paint]
        if (pk === PaintKind.Solid) {
          return premulRgba8(paints.rgb[paint]!, alpha)
        }
        if (pk === PaintKind.Shading || pk === PaintKind.Tiling) {
          const reason = pk === PaintKind.Shading ? NotDrawn.Shading : NotDrawn.Tiling
          if ((patterns & (1 << reason)) === 0) {
            patterns |= 1 << reason
            notDrawn.push(owner, reason)
          }
        }
        return null
      }
      // Inside a Type 3 glyph, a paint its procedure did not set (-1) and an alpha it left alone are the showing text's.
      const fillPaint = fill[leaf]! >= 0 ? fill[leaf]! : use?.fill ?? -1
      const strokePaint = stroke[leaf]! >= 0 ? stroke[leaf]! : use?.stroke ?? -1
      const fillAlpha = (use !== null && (inherit & CompInherit.FillAlpha) !== 0 ? use.fillAlpha : comps.fillAlpha[c]!) * groupAlpha
      const strokeAlpha = (use !== null && (inherit & CompInherit.StrokeAlpha) !== 0 ? use.strokeAlpha : comps.strokeAlpha[c]!)
        * groupAlpha

      if (k === Kind.Text) {
        if ((f & (Flag.Invisible | Flag.ClipOnly)) !== 0 || d1[leaf] === 0) {
          continue
        }
        const font = scene.fonts[glyphs.font[d0[leaf]!]!]!
        if (font.kind === 'type3') {
          drawType3(leaf, transform, { row: owner, fill: fillPaint, stroke: strokePaint, fillAlpha, strokeAlpha,
            ...strokeStyle(style[leaf]!), depth: (use?.depth ?? 0) + 1 }, cache)
          continue
        }
        // `failed` rows carry Flag.NotDrawn and never get here.
        const fillColour = (f & Flag.Fill) !== 0 && fillPaint >= 0 ? solid(fillPaint, fillAlpha) : null
        // pdf.js strokes text with the fill alpha (B 10319-10326, 10898-10923).
        const strokeColour = (f & Flag.Stroke) !== 0 && strokePaint >= 0 ? solid(strokePaint, fillAlpha) : null
        if (fillColour === null && strokeColour === null) {
          continue
        }
        const fm0 = font.fontMatrix[0]
        if (font.kind === 'invalid') {
          // pdf.js fills one fillText of the run's joined Unicode at the run's origin, in every mode (B 11314-11332).
          // Unlike pdf.js, which does not check contentVisible there, a run under hidden optional content is never
          // reached: the walk skips the hidden subtree whole.
          let text = ''
          for (let g = d0[leaf]!; g < d0[leaf]! + d1[leaf]!; g += 1) {
            text += glyphs.unicode[g]! >= 0 ? scene.strings[glyphs.unicode[g]!]! : ''
          }
          const { matrix, size, metrics } = missingPlacement(glyphMatrix(transform, xform[leaf]!, d0[leaf]!), fontSize[leaf]!, 0,
            fm0, false, false, painter, text, font.css!)
          const at = inkBox(metrics, matrix, 2, width, height)
          if (fillColour !== null && at !== null) {
            const alpha = painter.draw(text, font.css!, size, matrix, at, null)
            shapes.clear()
            draw(coverageStrips(alpha, at, width, height, shapes), fillColour, 0, NO_SLOT, Filter.Nearest)
          }
          glyphCount += d1[leaf]!
          continue
        }
        // The style only matters to a stroke: a fill-only row has none.
        const params = strokeColour === null ? null : strokeStyle(style[leaf]!)
        // pdf.js paints each glyph's fill, then its stroke, before the next glyph (B 11169-11199).
        for (let g = d0[leaf]!; g < d0[leaf]! + d1[leaf]!; g += 1) {
          const u = glyphMatrix(transform, xform[leaf]!, g)
          // pdf.js's width in em units, a width of 0 being one device px (B 11295-11301). Not finite, which a canvas
          // refuses as a lineWidth, the stroke is not drawn: neither its outline nor its painter box would be bounded.
          const strokeWidth = params === null ? 0 : params.width || singlePixel(u)
          const stroked = strokeColour !== null && Number.isFinite(strokeWidth)
          // pdf.js's canvas paints nothing under a singular matrix, where one device px is not finite either.
          if (u[0] * u[3] - u[1] * u[2] === 0 || (fillColour === null && !stroked)) {
            continue
          }
          if (font.kind === 'outline') {
            const slot = slots[g]!
            if (slot < 0) {
              continue
            }
            const start = store.starts[slot]!
            const stop = start + store.lengths[slot]!
            if (fillColour !== null) {
              shapes.clear()
              draw(rasterise(store.data, start, stop, u, false, shapes), fillColour, 0, NO_SLOT, Filter.Nearest)
            }
            if (stroked) {
              // pdf.js strokes the em-unit outline under scale(size, -size) with lineWidth /= fontSize (B 11182-11194):
              // no 1 px floor and no rescale, unlike a path's stroke.
              strokeToFill(store.data, start, stop, { ...params!, width: strokeWidth }, TOLERANCE / maxScale(u), outline)
              shapes.clear()
              draw(rasterise(outline.data, 0, outline.length, u, false, shapes), strokeColour!, 0, NO_SLOT, Filter.Nearest)
            }
            glyphCount += 1
            continue
          }
          // A font with no outline: drawn by the painter in pdf.js's CSS font (B 11336-11386).
          const code = glyphs.code[g]!
          if ((glyphs.flags[g]! & GlyphFlag.NotInFont) !== 0 || code === 0) {
            continue
          }
          const w = glyphs.width[g]!
          const rotated = (glyphs.flags[g]! & GlyphFlag.Rotated) !== 0
          // The box the row's own box was built from (scene/text.ts), so this cull never drops ink the row cull keeps;
          // it comes before any call to the painter, which is the cost it saves.
          const em = missingEmBox(font, w * fm0, rotated)
          if (font.remeasure && !rotated && w > 0) {
            em[2] += w / 2000
          }
          const emWidthPx = stroked ? strokeWidth * maxScale(u) : 0
          // How far a stroke reaches past the glyph's ink: its half width times the canvas's miter limit, which is the
          // canvas's default 10 where it refuses the row's (raster.worker.ts): 0 or less, or not finite.
          const miter = params !== null && params.miter > 0 && params.miter < Infinity ? Math.max(params.miter, 1) : 10
          const reach = emWidthPx / 2 * miter
          const pad = CULL_MARGIN + reach
          const glyphBox = boxThrough(u, em)
          if (glyphBox[0] > width + pad || glyphBox[1] > height + pad || glyphBox[2] < -pad || glyphBox[3] < -pad) {
            continue
          }
          const text = String.fromCodePoint(code)
          const css = font.css!
          const { matrix, size, metrics } = missingPlacement(u, fontSize[leaf]!, w, fm0, rotated, font.remeasure, painter, text,
            css)
          if (fillColour !== null) {
            const at = inkBox(metrics, matrix, 2, width, height)
            if (at !== null) {
              const alpha = painter.draw(text, css, size, matrix, at, null)
              shapes.clear()
              draw(coverageStrips(alpha, at, width, height, shapes), fillColour, 0, NO_SLOT, Filter.Nearest)
            }
          }
          if (stroked) {
            // The width in font px; the dashes are in the style's own numbers, which pdf.js reads in that same space.
            const sw = strokeWidth * size
            // The pad is in target px, where the stroke's width is emWidthPx: `sw` is not, once the size is held.
            const at = inkBox(metrics, matrix, 2 + reach, width, height)
            if (at !== null) {
              const alpha = painter.draw(text, css, size, matrix, at, { ...params!, width: sw })
              shapes.clear()
              draw(coverageStrips(alpha, at, width, height, shapes), strokeColour!, 0, NO_SLOT, Filter.Nearest)
            }
          }
          glyphCount += 1
        }
        continue
      }

      const m = matrixOf(xform[leaf]!)

      if (k === Kind.Path) {
        const start = d0[leaf]!
        const stop = start + d1[leaf]!
        const fillColour = (f & Flag.Fill) !== 0 ? solid(fillPaint, fillAlpha) : null
        if (fillColour !== null) {
          shapes.clear()
          draw(rasterise(pathData, start, stop, m, (f & Flag.EvenOdd) !== 0, shapes), fillColour, 0, NO_SLOT, Filter.Nearest)
        }
        const strokeColour = (f & Flag.Stroke) !== 0 ? solid(strokePaint, strokeAlpha) : null
        if (strokeColour !== null) {
          const params = strokeStyle(style[leaf]!)
          const lineWidth = params.width
          // pdf.js rescaleAndStroke (B 12305-12338): under one scale, the path is stroked as it is, widened; under
          // two, in the space divided by them, at its own width or 1, with the dashes over the larger scale.
          const [scaleX, scaleY] = strokeScale(m, lineWidth)
          let outlineMatrix: Readonly<Mat6> = m
          if (scaleX === scaleY) {
            params.width = (lineWidth || 1) * scaleX
            strokeToFill(pathData, start, stop, params, TOLERANCE / maxScale(m), outline)
          } else {
            if (scaled.length < stop - start) {
              scaled = new Float64Array(2 * (stop - start))
            }
            const inverseX = 1 / scaleX
            const inverseY = 1 / scaleY
            let n = 0
            for (let i = start; i < stop;) {
              const op = pathData[i]!
              scaled[n++] = op
              i += 1
              const coordinates = op === DRAW_OPS.moveTo || op === DRAW_OPS.lineTo ? 2 : op === DRAW_OPS.curveTo ? 6
                : op === DRAW_OPS.quadraticCurveTo ? 4 : 0
              for (let j = 0; j < coordinates; j += 2) {
                scaled[n++] = pathData[i + j]! * inverseX
                scaled[n++] = pathData[i + j + 1]! * inverseY
              }
              i += coordinates
            }
            const scale = Math.max(scaleX, scaleY)
            params.width = lineWidth || 1
            params.dash = params.dash.map((dash) => dash / scale)
            params.phase /= scale
            outlineMatrix = multiply(m, [scaleX, 0, 0, scaleY, 0, 0])
            strokeToFill(scaled, 0, n, params, TOLERANCE / maxScale(outlineMatrix), outline)
          }
          shapes.clear()
          draw(rasterise(outline.data, 0, outline.length, outlineMatrix, false, shapes), strokeColour, 0, NO_SLOT, Filter.Nearest)
        }
        continue
      }

      // Image or ImageMask. pdf.js draws the image (w, h) at (0, -h) under T = M · scale(1/w, -1/h) (B 12100-12148).
      const inline = (f & Flag.Inline) !== 0
      const index = d0[leaf]!
      const slot = inline ? scene.images.length + index : index
      const w = inline ? inlineSizes[2 * index]! : scene.images[index]!.width
      const h = inline ? inlineSizes[2 * index + 1]! : scene.images[index]!.height
      const deviceFromImage = multiply(m, [1 / w, 0, 0, -1 / h, 0, 0])
      let z: number
      let placement: Mat6
      // The integer rectangle pdf.js draws into, as [x0, y0, x1, y1]; null when it draws the image antialiased.
      let rect: [number, number, number, number] | null = null
      if (k === Kind.Image) {
        z = Math.round(fillAlpha * 255)
        const snapped = integerPlacement(deviceFromImage, 0, -h, w, h)
        placement = snapped ?? multiply(m, [1, 0, 0, -1, 0, 1])
        if (snapped !== null) {
          rect = [snapped[4], snapped[5], snapped[4] + snapped[0] + snapped[2], snapped[5] + snapped[1] + snapped[3]]
        }
      } else {
        const colour = solid(fillPaint, fillAlpha)
        if (colour === null) {
          continue
        }
        z = colour
        // pdf.js _createMaskCanvas (B 10180-10255): the mask is drawn into a canvas of its device box, at the box's
        // f32 corner, and that canvas is drawn at the corner rounded to a whole px.
        const toCanvas = multiply(deviceFromImage, [1, 0, 0, 1, 0, -h])
        const [minX, minY, maxX, maxY] = boxThrough(toCanvas, [0, 0, w, h]).map(Math.fround) as [number, number, number, number]
        const canvasWidth = Math.round(maxX - minX) || 1
        const canvasHeight = Math.round(maxY - minY) || 1
        const inCanvas = multiply([1, 0, 0, 1, -minX, -minY], toCanvas)
        const offsetX = Math.round(minX)
        const offsetY = Math.round(minY)
        const snapped = integerPlacement(inCanvas, 0, 0, w, h)
        placement = multiply([1, 0, 0, 1, offsetX, offsetY], snapped ?? multiply(inCanvas, [w, 0, 0, h, 0, 0]))
        if (snapped !== null) {
          // The part of the integer rectangle inside the mask's canvas.
          const x0 = snapped[4]
          const y0 = snapped[5]
          const x1 = x0 + snapped[0] + snapped[2]
          const y1 = y0 + snapped[1] + snapped[3]
          rect = [offsetX + Math.max(Math.min(x0, x1), 0), offsetY + Math.max(Math.min(y0, y1), 0),
            offsetX + Math.min(Math.max(x0, x1), canvasWidth), offsetY + Math.min(Math.max(y0, y1), canvasHeight)]
        }
      }
      const uv = invert(placement)
      if (uv === null) {
        continue
      }
      const { width: tw, height: th } = textureSize(w, h)
      const filter = smoothing(deviceFromImage, (f & Flag.Interpolate) !== 0, dpr) ? Filter.Linear : Filter.Nearest
      const lod = mipLevel(multiply(deviceFromImage, [w / tw, 0, 0, h / th, 0, 0]), tw, th)
      const type = k === Kind.Image ? PaintType.Image : PaintType.Mask
      const paint = (type << PAINT_TYPE_SHIFT | builder.imagePaint(uv, z, lod)) >>> 0
      shapes.clear()
      const own = rect === null
        ? rasterise(UNIT_SQUARE, 0, UNIT_SQUARE.length, placement, false, shapes)
        : rasterise([DRAW_OPS.moveTo, rect[0], rect[1], DRAW_OPS.lineTo, rect[2], rect[1], DRAW_OPS.lineTo, rect[2], rect[3],
          DRAW_OPS.lineTo, rect[0], rect[3], DRAW_OPS.closePath], 0, 13, IDENTITY, false, shapes)
      draw(own, 0, paint, slot, filter)
    }
  }

  // A notDrawn entry from inside a Type 3 glyph is recorded once per glyph drawn, against the showing Text row.
  walk(0, scene.treeEnd, job.transform, null, pageClips)

  const list = builder.finish()
  return {
    list,
    notDrawn: Int32Array.from(notDrawn),
    stats: {
      ms: performance.now() - started,
      rows,
      tiles: tileCount,
      strips: stripCount,
      instances: list.instances.length / INSTANCE_WORDS,
      alphaBytes: list.alphas.byteLength,
      glyphs: glyphCount,
    },
  }
}
