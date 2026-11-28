/**
 * One job of the raster worker (docs/pdf-viewer.md § Stage 4: the WebGPU core): the page tree walked in paint
 * order into one target's draw list, each row either drawn as pdf.js's Canvas 2D draws it or recorded as not drawn.
 *
 * Ported from pdf.js 6.5.438 (build/pdf.mjs 9604-9638, 10180-10255, 11609-11640, 12100-12148, 12256-12338:
 * `drawImageAtIntegerCoords`, `_createMaskCanvas`, `beginGroup`, `paintInlineImageXObject`, `getScaleForStroking` and
 * `rescaleAndStroke`), Apache-2.0, Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: pdf.js's image and mask placement, group-in-place rule and stroke width floor applied to scene rows, not a
 * canvas; a translucent group is drawn in place only when it holds one paint.
 */
import { boxThrough, IDENTITY, invert, maxScale, multiply, type Mat6 } from '../scene/matrix.ts'
import { DRAW_OPS } from '../scene/ops.ts'
import { ClipKind, Flag, isContainer, Kind, PaintKind, type PageScene } from '../scene/scene.ts'
import { Lines, PathBuffer } from './buffers.ts'
import { ClipCache, intersectStrips, type StripRun } from './clip.ts'
import { ListBuilder, premulRgba8 } from './encode.ts'
import { flattenFill, TOLERANCE } from './flatten.ts'
import { Filter, INSTANCE_WORDS, NO_SLOT, NotDrawn, PAINT_TYPE_SHIFT, PaintType, type DrawList, type RegionStats } from './protocol.ts'
import { mipLevel, smoothing, textureSize } from './sampling.ts'
import { renderStrips, Strips } from './strips.ts'
import { strokeScale, strokeToFill, type StrokeParams } from './stroke.ts'
import { makeTiles, sortTiles, Tiles } from './tiles.ts'

export interface RegionJob { width: number; height: number; transform: Readonly<Mat6>; dpr: number }
export interface RegionResult { list: DrawList; notDrawn: Int32Array<ArrayBuffer>; stats: RegionStats }

/** A row whose box under the job's transform misses the target by more than this is not walked: pdf.js's one-device-pixel line floor reaches past a hairline's box. */
const CULL_MARGIN = 2

const UNIT_SQUARE = [DRAW_OPS.moveTo, 0, 0, DRAW_OPS.lineTo, 1, 0, DRAW_OPS.lineTo, 1, 1, DRAW_OPS.lineTo, 0, 1,
  DRAW_OPS.closePath]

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

/** Draws scene rows [0, treeEnd) into a width x height target. Throws on a broken invariant (more than 2^24 tiles, MAX_DATA_ROWS). */
export function runRegion(scene: PageScene, ocVisible: Uint8Array, inlineSizes: Uint32Array, job: RegionJob): RegionResult {
  const started = performance.now()
  const { width, height, transform, dpr } = job
  const { kind, flags, end, bbox, clip, xform, fill, stroke, style, comp, d0, d1 } = scene.obj
  const { paints, styles, comps, clips, pathData } = scene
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

  const x = scene.xforms
  const matrixOf = (id: number): Mat6 =>
    multiply(transform, [x[6 * id]!, x[6 * id + 1]!, x[6 * id + 2]!, x[6 * id + 3]!, x[6 * id + 4]!, x[6 * id + 5]!])

  /** The strips of path[start, end) under `m`, appended to `out`; null when there are none. */
  const rasterise = (path: ArrayLike<number>, start: number, stop: number, m: Readonly<Mat6>, evenOdd: boolean,
    out: Strips): StripRun | null => {
    flattenFill(path, start, stop, m, width, height, lines)
    makeTiles(lines, width, height, tiles)
    sortTiles(tiles)
    tileCount += tiles.count
    const first = out.count
    renderStrips(tiles, lines, evenOdd, out)
    stripCount += out.count - first
    return out.count > first ? { store: out, start: first, end: out.count } : null
  }

  // A scene path's d0 and d1 are its offset and length in pathData.
  const clipCache = new ClipCache(scene, (offset, length, id, evenOdd, out) =>
    rasterise(pathData, offset, offset + length, matrixOf(id), evenOdd, out))

  // Interning adds a clip's parent before the clip, so one pass in id order sees every parent first.
  const underText = new Uint8Array(clips.kind.length)
  for (let id = 0; id < underText.length; id += 1) {
    const parent = clips.parent[id]!
    underText[id] = clips.kind[id] === ClipKind.Text || (parent >= 0 && underText[parent] === 1) ? 1 : 0
  }

  // The translucent groups drawn in place: where each ends, and the product of the alphas open there. It only ever
  // multiplies: dividing an alpha back out would leave a rounding error behind it.
  const groupEnds: number[] = []
  const groupProducts: number[] = []
  let groupAlpha = 1

  let row = 0
  while (row < scene.treeEnd) {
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

    if (k === Kind.Group) {
      const alpha = comps.fillAlpha[c]!
      if ((f & (Flag.Knockout | Flag.Gray)) !== 0 || comps.blend[c] !== 0 || comps.mask[c]! >= 0) {
        notDrawn.push(row, NotDrawn.GroupLayer)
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
      // A layer holding one paint, composited at alpha a, is that paint at alpha a.
      let count = 0
      for (let q = row + 1; q < end[row]! && count < 2;) {
        const kq = kind[q]!
        if (kq === Kind.SoftMask) {
          q = end[q]!
          continue
        }
        if (kq === Kind.Path) {
          count += ((flags[q]! & Flag.Fill) !== 0 ? 1 : 0) + ((flags[q]! & Flag.Stroke) !== 0 ? 1 : 0)
        } else if (kq === Kind.Image || kq === Kind.ImageMask || kq === Kind.Text || kq === Kind.Shading) {
          count += 1
        }
        q += 1
      }
      if (count !== 1) {
        notDrawn.push(row, NotDrawn.GroupLayer)
        row = end[row]!
        continue
      }
      groupAlpha *= alpha
      groupEnds.push(end[row]!)
      groupProducts.push(groupAlpha)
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
      notDrawn.push(leaf, NotDrawn.Blend)
      continue
    }
    if (comps.mask[c]! >= 0) {
      notDrawn.push(leaf, NotDrawn.SoftMask)
      continue
    }
    if (comps.transfer[c]! >= 0) {
      notDrawn.push(leaf, NotDrawn.Transfer)
      continue
    }
    const node = clip[leaf]!
    if (node >= 0 && underText[node] === 1) {
      notDrawn.push(leaf, NotDrawn.TextClip)
      continue
    }
    if (k === Kind.Text) {
      if ((f & (Flag.Invisible | Flag.ClipOnly)) === 0) {
        notDrawn.push(leaf, NotDrawn.Text)
      }
      continue
    }
    if (k === Kind.Shading) {
      notDrawn.push(leaf, NotDrawn.Shading)
      continue
    }
    if (k === Kind.Path && d0[leaf]! < 0) {
      continue
    }

    // The leaf's clip chain, built when it first draws something: undefined for no clip, null when it clips everything.
    let chain: StripRun | null | undefined
    let chainRead = false
    /** Clips the leaf's own strips and adds them to the list, with the paint's words. */
    const draw = (own: StripRun | null, payload: number, paint: number, slot: number, filter: number): void => {
      if (!chainRead) {
        chain = node >= 0 ? clipCache.get(node) : undefined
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
          notDrawn.push(leaf, reason)
        }
      }
      return null
    }
    const m = matrixOf(xform[leaf]!)

    if (k === Kind.Path) {
      const start = d0[leaf]!
      const stop = start + d1[leaf]!
      const fillColour = (f & Flag.Fill) !== 0 ? solid(fill[leaf]!, comps.fillAlpha[c]! * groupAlpha) : null
      if (fillColour !== null) {
        shapes.clear()
        draw(rasterise(pathData, start, stop, m, (f & Flag.EvenOdd) !== 0, shapes), fillColour, 0, NO_SLOT, Filter.Nearest)
      }
      const strokeColour = (f & Flag.Stroke) !== 0 ? solid(stroke[leaf]!, comps.strokeAlpha[c]! * groupAlpha) : null
      if (strokeColour !== null) {
        const s = style[leaf]!
        const lineWidth = styles.width[s]!
        const dashStart = styles.dashStart[s]!
        const params: StrokeParams = {
          width: 0,
          cap: styles.cap[s] as StrokeParams['cap'],
          join: styles.join[s] as StrokeParams['join'],
          miter: styles.miter[s]!,
          dash: Array.from(scene.dashes.subarray(dashStart, dashStart + styles.dashCount[s]!)),
          phase: styles.dashPhase[s]!,
        }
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
      z = Math.round(comps.fillAlpha[c]! * groupAlpha * 255)
      const snapped = integerPlacement(deviceFromImage, 0, -h, w, h)
      placement = snapped ?? multiply(m, [1, 0, 0, -1, 0, 1])
      if (snapped !== null) {
        rect = [snapped[4], snapped[5], snapped[4] + snapped[0] + snapped[2], snapped[5] + snapped[1] + snapped[3]]
      }
    } else {
      const colour = solid(fill[leaf]!, comps.fillAlpha[c]! * groupAlpha)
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
    },
  }
}
