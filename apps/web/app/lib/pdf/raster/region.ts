/**
 * One job of the raster worker (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Stage 5: text, § The WebGPU renderer,
 * *Paints and layers*): the page tree walked in paint order into one target's draw list, each row either drawn as
 * pdf.js's Canvas 2D draws it or recorded as not drawn.
 *
 * Ported from pdf.js 6.5.438 (build/pdf.mjs 8973-9111, 9226-9306, 9327-9563, 9604-9638, 9678-9692, 9837-9870,
 * 10180-10255, 10395-10490, 10521-10700, 11030-11060, 11150-11222, 11247-11478, 11609-11833, 12100-12148,
 * 12246-12338: `RadialAxialShadingPattern`, `MeshShadingPattern`, `TilingPattern`, `drawImageAtIntegerCoords`,
 * `getPathBoundingBox`, `TransferMapsFallback`, `_createMaskCanvas`, `_prepareSMaskCanvas`, the knockout elements,
 * `endText`, `paintChar`, `showText`, `showType3Text`, `beginGroup`, `endGroup`, `paintInlineImageXObject`,
 * `getSinglePixelWidth`, `getScaleForStroking` and `rescaleAndStroke`), Apache-2.0, Copyright 2024 Mozilla
 * Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: pdf.js's image and mask placement, group-in-place rule and stroke width floor applied to scene rows, not a
 * canvas; a translucent group holding one paint is drawn in place; glyphs are filled, stroked and clipped as paths
 * from the document's outline store, a glyph with no outline is drawn by a painter whose coverage becomes strips, and
 * a Type 3 glyph's rows are walked under its matrix in the state of the text that shows it; layers are offscreen
 * frames of one draw list, each frame's pass emitted when something reads it; meshes drawn at device resolution; no
 * pattern canvas cap; a blended text run's fills, then its strokes, are each drawn as one shape.
 */
import { boxThrough, IDENTITY, invert, maxScale, multiply, type Box4, type Mat6 } from '../scene/matrix.ts'
import { DRAW_OPS } from '../scene/ops.ts'
import { ClipKind, CompInherit, Flag, GlyphFlag, isContainer, Kind, PaintKind, StyleInherit, type PageScene } from '../scene/scene.ts'
import { missingEmBox } from '../scene/text.ts'
import { Lines, PathBuffer } from './buffers.ts'
import { ClipCache, intersectStrips, PASS, type ClipRaster, type StripRun } from './clip.ts'
import { ListBuilder, premulRgba8 } from './encode.ts'
import { flattenFill, TOLERANCE } from './flatten.ts'
import type { GlyphStore } from './glyphs.ts'
import { areConic, gradientParams, parseStops, reversedStops, type GradientParams, type GradientStop } from './gradient.ts'
import { coverageStrips, inkBox, missingPlacement } from './missing.ts'
import { Comp, Filter, INSTANCE_WORDS, LAYER_SLOT, MAX_TEXTURE_SIDE, MIN_LAYER_SCALE, Mode, NO_SLOT, NotDrawn,
  PAINT_TYPE_SHIFT, PaintType, type DrawList, type GlyphPainter, type RegionStats } from './protocol.ts'
import { mipLevel, singularValues, smoothing, textureSize } from './sampling.ts'
import { Stream } from './stream.ts'
import { renderStrips, Strips } from './strips.ts'
import { strokeScale, strokeToFill, type StrokeParams } from './stroke.ts'
import { makeTiles, sortTiles, Tiles } from './tiles.ts'

export interface RegionJob { width: number; height: number; transform: Readonly<Mat6>; dpr: number }
export interface RegionResult { list: DrawList; notDrawn: Int32Array<ArrayBuffer>; stats: RegionStats }
/** A reading as the worker holds it: its scene, what its optional content shows, its inline image sizes and its glyphs' outline slots. */
export interface RegionReading { scene: PageScene; ocVisible: Uint8Array; inlineSizes: Uint32Array; slots: Int32Array }

/** A row whose box under the job's transform misses the target by more than this is not walked: pdf.js's one-device-pixel line floor reaches past a hairline's box. */
const CULL_MARGIN = 2

/** The scales a layer is tried at, largest first (docs/pdf-viewer.md § Stage 6: paints and layers). */
const LAYER_SCALES = [1, 1 / 2, 1 / 4, MIN_LAYER_SCALE] as const

/** pdf.js DummyShadingPattern's colour (build/pdf.mjs 9307-9311). */
const HOT_PINK = 0xff69b4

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
  /** The showing text's SoftMask row (-1 for none) and blend mode, for the rows whose procedure set none (build/pdf.mjs 11458-11466). */
  mask: number
  blend: number
  /** The space of `row`'s clip nodes (page space, or a tiling cell's) to the current frame's px; re-based at each layer entered. */
  clipBase: Readonly<Mat6>
  /** The pattern space of `fill` and of `stroke` to the current frame's px, re-based likewise. */
  fillBase: Readonly<Mat6>
  strokeBase: Readonly<Mat6>
}

/** A soft mask drawn into one frame: its layer (or NO_SLOT when its box misses the frame) and what its comps read. */
interface MaskRecord { layer: number; kind: number; oob: number; table: number; bc: number; x0: number; y0: number; scale: number }

/** A comp pair as an instance's word 5 and its Draw's mask word. */
interface CompRef { comp: number; mask: number }
const NO_COMP: CompRef = Object.freeze({ comp: 0, mask: NO_SLOT })

/** A Draw held for its knockout element (build/pdf.mjs 10632-10700) until the element ends. */
interface ElementDraw { first: number; count: number; slot: number; filter: number; mask: number; mode: number; box: Box4 }

/** The target, or a layer being drawn: everything the walk keeps per frame. */
interface Frame {
  /** Page space to this frame's px: the job's transform for the target. */
  page: Mat6
  /** Clip cache for page-tree rows in this frame's px. */
  pageClips: ClipCache
  /** Set in a knockout group's layer: its backdrop (LAYER_SLOT + k), or NO_SLOT for an isolated knockout group. */
  knockout: { backdrop: number } | null
  /** pdf.js #knockoutGroupLevel (build/pdf.mjs 11667-11672), carried per frame. */
  knockoutLevel: number
  /** SoftMask row -> its mask in this frame; null when it fits at no scale, so the rows it masks draw nothing. */
  masks: Map<string, MaskRecord | null>
  /** `${mask}|${transfer}|${grayPaint}|${mode}` -> its comp pair. */
  comps: Map<string, CompRef>
  /** The Draws of the knockout element being drawn, or null outside one. */
  element: ElementDraw[] | null
}

/** A paint as the strips draw it. `cut` is the paint's own box, which its strips are cut by first; `solid` paints carry no transfer in their comp. */
interface Drawn { payload: number; paint: number; slot: number; filter: number; cut: StripRun | null; solid: boolean; raster: boolean }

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

/** pdf.js's singular values as its Float32Array holds them (build/pdf.mjs 9386-9391, 9682). */
function f32Scales(m: Readonly<Mat6>): [number, number] {
  const [sx, sy] = singularValues(m)
  return [Math.fround(sx), Math.fround(sy)]
}

function rectPath(x0: number, y0: number, x1: number, y1: number): number[] {
  return [DRAW_OPS.moveTo, x0, y0, DRAW_OPS.lineTo, x1, y0, DRAW_OPS.lineTo, x1, y1, DRAW_OPS.lineTo, x0, y1,
    DRAW_OPS.closePath]
}

/** Draws scene rows [0, treeEnd) into a width x height target. Throws on a broken invariant (more than 2^24 tiles, MAX_DATA_ROWS). */
export function runRegion(reading: RegionReading, store: GlyphStore, painter: GlyphPainter, job: RegionJob): RegionResult {
  const started = performance.now()
  const { scene, ocVisible, inlineSizes, slots } = reading
  const { dpr } = job
  const { kind, flags, parent, end, bbox, clip, xform, fill, stroke, style, comp, d0, d1, fontSize } = scene.obj
  const { paints, styles, comps, clips, pathData, glyphs, clipRows } = scene
  const lines = new Lines()
  const tiles = new Tiles()
  const outline = new PathBuffer()
  // A stroke's path divided by pdf.js's per-axis stroke scale.
  let scaled = new Float64Array(1024)
  // A leaf's own strips, the same cut by its paint's box, and then by its clip chain; all live for one paint only.
  const shapes = new Strips()
  const boxed = new Strips()
  const clipped = new Strips()
  const builder = new ListBuilder()
  const stream = new Stream(job.width, job.height)
  const notDrawn: number[] = []
  let rows = 0
  let tileCount = 0
  let stripCount = 0
  let glyphCount = 0
  let reduced = 0

  const x = scene.xforms
  const local = (id: number): Mat6 => [x[6 * id]!, x[6 * id + 1]!, x[6 * id + 2]!, x[6 * id + 3]!, x[6 * id + 4]!, x[6 * id + 5]!]
  /** Glyph g of a run under `rowXform` (em, or glyph space, to page; no translation) at its own origin, to frame px. */
  const glyphMatrix = (transform: Readonly<Mat6>, rowXform: number, g: number): Mat6 =>
    multiply(transform, [x[6 * rowXform]!, x[6 * rowXform + 1]!, x[6 * rowXform + 2]!, x[6 * rowXform + 3]!, glyphs.x[g]!, glyphs.y[g]!])

  // Every size below is the current frame's: the target's, or a layer's while its rows are walked.
  /** The strips of `lines`, appended to `out`; null when there are none. */
  const strips = (evenOdd: boolean, out: Strips): StripRun | null => {
    makeTiles(lines, stream.width, stream.height, tiles)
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
    flattenFill(path, start, stop, m, stream.width, stream.height, lines)
    return strips(evenOdd, out)
  }
  /** A rectangle in space `m` as strips of their own, kept for as long as the paint it cuts. */
  const rectStrips = (r: Readonly<Box4>, m: Readonly<Mat6>): StripRun | null => {
    const path = rectPath(r[0], r[1], r[2], r[3])
    return rasterise(path, 0, path.length, m, false, new Strips())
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
          flattenFill(store.data, from, from + store.lengths[slot]!, glyphMatrix(transform, xform[r]!, g), stream.width,
            stream.height, lines)
        }
      }
    }
    // No lines with something pushed is a clip of nothing: strips answers null.
    return pushed ? strips(false, out) : PASS
  }
  const frames: Frame[] = [{ page: [...job.transform], pageClips: new ClipCache(scene, clipRaster(job.transform)), knockout: null,
    knockoutLevel: 0, masks: new Map(), comps: new Map(), element: null }]
  // One per Type 3 depth, re-aimed at each glyph drawn there.
  const innerClips: ClipCache[] = []

  /** A w x h layer as the current frame until `leave`, `page` mapping page space to its px. */
  const open = (w: number, h: number, init: readonly [number, number] | null, page: Mat6, knockout: Frame['knockout'],
    level: number, scale: number): number => {
    const layer = stream.open(w, h, init)
    frames.push({ page, pageClips: new ClipCache(scene, clipRaster(page)), knockout, knockoutLevel: level, masks: new Map(),
      comps: new Map(), element: null })
    reduced += scale < 1 ? 1 : 0
    return layer
  }
  /**
   * A layer over `box` ([x, y, w, h] in the current frame's px) at the largest scale at which it takes no more than
   * half of the job's layer bytes still free, so the layers after it are drawn smaller rather than not at all; null
   * at none. A copy-backed layer (`init`, a knockout group) is full resolution or nothing, since a copy cannot
   * scale, and may take all that is free.
   */
  const enter = (box: Readonly<Box4>, init: boolean, knockout: Frame['knockout'], level: number, copyBacked: boolean):
    { layer: number; scale: number; w: number; h: number; map: Mat6 } | null => {
    for (const s of copyBacked ? [1] : LAYER_SCALES) {
      const w = Math.ceil(box[2] * s)
      const h = Math.ceil(box[3] * s)
      if (w <= MAX_TEXTURE_SIDE && h <= MAX_TEXTURE_SIDE && stream.fits((copyBacked ? 4 : 8) * w * h, 2)) {
        const map: Mat6 = [s, 0, 0, s, -box[0] * s, -box[1] * s]
        const layer = open(w, h, init ? [box[0], box[1]] : null, multiply(map, frames.at(-1)!.page), knockout, level, s)
        return { layer, scale: s, w, h, map }
      }
    }
    return null
  }
  const leave = (): void => {
    stream.close()
    frames.pop()
  }
  /**
   * The px rect [x0, y0, x1, y1] of the current frame a box paints in, whole px, or null when it paints nowhere. A
   * NaN bound, from an unbounded box (a shading in a glyph procedure with no clip) under a matrix with a zero, is
   * the frame's edge.
   */
  const paintedRect = (box: Readonly<Box4>): Box4 | null => {
    const x0 = box[0] > 0 ? Math.floor(box[0]) : 0
    const y0 = box[1] > 0 ? Math.floor(box[1]) : 0
    const x1 = box[2] < stream.width ? Math.ceil(box[2]) : stream.width
    const y1 = box[3] < stream.height ? Math.ceil(box[3]) : stream.height
    return x1 > x0 && y1 > y0 ? [x0, y0, x1, y1] : null
  }
  /** The current frame's box [x, y, w, h] of a row, floored and ceiled as pdf.js beginGroup does (B 11645-11658), cut to the frame. */
  const frameBox = (row: number, transform: Readonly<Mat6>): Box4 | null => {
    // pdf.js takes the box into a Float32Array (F32_BBOX_INIT) before it rounds it.
    const r = paintedRect(boxThrough(transform, [bbox[4 * row]!, bbox[4 * row + 1]!, bbox[4 * row + 2]!, bbox[4 * row + 3]!])
      .map(Math.fround) as Box4)
    return r === null ? null : [r[0], r[1], r[2] - r[0], r[3] - r[1]]
  }
  /** A cache for rows under `t` in the current frame; inside a Type 3 glyph, cut by the showing text's chain there. */
  const frameCache = (t: Readonly<Mat6>, use: Use | null): ClipCache => {
    const cache = new ClipCache(scene, clipRaster(t))
    if (use !== null) {
      cache.reset(clipRaster(t), new ClipCache(scene, clipRaster(use.clipBase)).get(clip[use.row]!))
    }
    return cache
  }
  /** `use` inside a layer entered through `map`. */
  const rebased = (use: Use | null, map: Readonly<Mat6>): Use | null =>
    use === null ? null : { ...use, clipBase: multiply(map, use.clipBase), fillBase: multiply(map, use.fillBase),
      strokeBase: multiply(map, use.strokeBase) }
  /** pdf.js TransferMapsFallback.applyToColor (B 9844-9852): a solid colour mapped before it is premultiplied. */
  const mapRgb = (rgb: number, transfer: number): number => {
    if (transfer < 0) {
      return rgb
    }
    const t = scene.transfers
    return t[1024 * transfer + ((rgb >>> 16) & 0xff)]! << 16 | t[1024 * transfer + 256 + ((rgb >>> 8) & 0xff)]! << 8
      | t[1024 * transfer + 512 + (rgb & 0xff)]!
  }
  /** The layer `layer` (at `box`'s origin, `scale`, w x h) read as an image paint from the current frame's px. */
  const layerPaint = (layer: number, box: Readonly<Box4>, scale: number, w: number, h: number, alpha: number): Drawn => ({
    payload: 0,
    paint: (PaintType.Image << PAINT_TYPE_SHIFT | builder.imagePaint([scale / w, 0, 0, scale / h, -box[0] * scale / w,
      -box[1] * scale / h], Math.round(alpha * 255), 0)) >>> 0,
    slot: LAYER_SLOT + layer,
    filter: scale < 1 ? Filter.Linear : Filter.Nearest,
    cut: null,
    solid: false,
    raster: false,
  })
  const solidPaint = (rgb: number, alpha: number): Drawn =>
    ({ payload: premulRgba8(rgb, alpha), paint: 0, slot: NO_SLOT, filter: Filter.Nearest, cut: null, solid: true, raster: false })

  /** A Draw into the current frame, held for its knockout element when one is open. False when a blend does not fit. */
  const emit = (d: ElementDraw): boolean => {
    const frame = frames.at(-1)!
    if (frame.element !== null) {
      frame.element.push(d)
      return true
    }
    if (d.mode === Mode.SourceOver) {
      stream.draw(d.first, d.count, d.slot, d.filter, d.mask, d.mode, NO_SLOT, d.box)
      return true
    }
    return stream.blend(d.first, d.count, d.slot, d.filter, d.mask, d.mode, d.box)
  }
  /**
   * pdf.js #endKnockoutElement (B 10655-10700): the element's shape taken out of the knockout group's layer, the
   * group's backdrop put back under it when the group is not isolated, then the element drawn, all over the same
   * instances. False when the element's own blend does not fit: nothing of it is drawn then, its erase included.
   */
  const endElement = (): boolean => {
    const frame = frames.at(-1)!
    const element = frame.element!
    frame.element = null
    const blended = element.filter((d) => d.mode !== Mode.SourceOver)
    if (blended.length > 0 && !stream.canBlend(blended.map((d) => d.box))) {
      return false
    }
    for (const d of element) {
      stream.draw(d.first, d.count, d.slot, d.filter, d.mask, Mode.Erase, NO_SLOT, d.box)
    }
    if (frame.knockout!.backdrop !== NO_SLOT) {
      for (const d of element) {
        stream.draw(d.first, d.count, d.slot, d.filter, d.mask, Mode.Restore, frame.knockout!.backdrop, d.box)
      }
    }
    for (const d of element) {
      emit(d)
    }
    return true
  }

  /** Whether a SoftMask row is defined under hidden optional content: pdf.js's beginGroup returns there and `SMask` finds no mask (B 11610, 10333). */
  const hiddenMask = (m: number): boolean => {
    for (let p = parent[m]!; p >= 0; p = parent[p]!) {
      if (kind[p] === Kind.OptionalContent && ocVisible[d0[p]!] === 0) {
        return true
      }
    }
    return false
  }
  /** pdf.js beginGroup{smask} … endGroup and _prepareSMaskCanvas (B 11609-11833, 10395-10413): the mask's rows drawn into a layer of the current frame, once per frame. */
  const maskOf = (m: number, transform: Readonly<Mat6>, use: Use | null, paintBase: Readonly<Mat6>,
    inheritRgb: number): MaskRecord | null => {
    const frame = frames.at(-1)!
    // A mask of the page tree is drawn once per frame. One set in a Type 3 procedure or a tiling cell is drawn under
    // each glyph's or period's own transform, so its layer serves only the rows under that transform.
    const id = m < scene.treeEnd ? `${m}` : `${m}|${transform.join()}`
    const known = frame.masks.get(id)
    if (known !== undefined) {
      return known
    }
    const luminosity = d0[m] === 1
    const tr = comps.transfer[comp[m]!]!
    const bc = d1[m]!
    // Outside the mask's canvas: the luminosity of BC, or 0, through its TR (the R map, scene/scene.ts).
    const inner = luminosity ? Math.round(0.3 * ((bc >>> 16) & 0xff) + 0.59 * ((bc >>> 8) & 0xff) + 0.11 * (bc & 0xff)) : 0
    const shared = { kind: (luminosity ? Comp.LuminosityMask : Comp.AlphaMask) | ((flags[m]! & Flag.Gray) !== 0 ? Comp.GrayMask : 0),
      oob: tr >= 0 ? scene.transfers[1024 * tr + inner]! : inner, table: tr >= 0 ? builder.table(scene.transfers, tr) : -1, bc }
    const box = frameBox(m, transform)
    let record: MaskRecord | null
    if (box === null) {
      // No layer: an origin past every frame puts each pixel outside the mask, where it takes `oob`.
      record = { ...shared, layer: NO_SLOT, x0: MAX_TEXTURE_SIDE, y0: MAX_TEXTURE_SIDE, scale: 1 }
    } else {
      const entered = enter(box, false, null, 0, false)
      if (entered === null) {
        record = null
      } else {
        const t = multiply(entered.map, transform)
        const inUse = rebased(use, entered.map)
        walk(m + 1, end[m]!, t, inUse, use === null && m < scene.treeEnd ? frames.at(-1)!.pageClips : frameCache(t, inUse),
          multiply(entered.map, paintBase), inheritRgb, true)
        leave()
        record = { ...shared, layer: LAYER_SLOT + entered.layer, x0: box[0], y0: box[1], scale: entered.scale }
      }
    }
    frame.masks.set(id, record)
    return record
  }
  /**
   * The comp pair of a soft mask, a textured paint's transfer, a gray group's composite and a blend mode, once per
   * frame; NO_COMP when there is none of these, null when the mask fits at no scale.
   */
  const compOf = (maskRow: number, transfer: number, grayPaint: boolean, mode: number, transform: Readonly<Mat6>,
    use: Use | null, paintBase: Readonly<Mat6>, inheritRgb: number): CompRef | null => {
    const m = maskRow >= 0 && !hiddenMask(maskRow) ? maskRow : -1
    if (m < 0 && transfer < 0 && !grayPaint && mode === 0) {
      return NO_COMP
    }
    // A page-tree mask used from inside a Type 3 glyph is in page space, as it was set there.
    const page = m < scene.treeEnd
    const key = `${m}|${transfer}|${grayPaint}|${mode}|${page ? '' : transform.join()}`
    const frame = frames.at(-1)!
    const known = frame.comps.get(key)
    if (known !== undefined) {
      return known
    }
    let record: MaskRecord | null = null
    if (m >= 0) {
      record = maskOf(m, page ? frame.page : transform, page ? null : use, page ? frame.page : paintBase, inheritRgb)
      if (record === null) {
        return null
      }
    }
    const texel = builder.comp((record?.kind ?? 0) | (grayPaint ? Comp.GrayPaint : 0), record?.oob ?? 0, mode, record?.bc ?? 0,
      record?.x0 ?? 0, record?.y0 ?? 0, record?.scale ?? 1, transfer >= 0 ? builder.table(scene.transfers, transfer) : -1,
      record?.table ?? -1)
    const made = { comp: texel + 1, mask: record?.layer ?? NO_SLOT }
    frame.comps.set(key, made)
    return made
  }

  /**
   * pdf.js RadialAxialShadingPattern, MeshShadingPattern and DummyShadingPattern (B 8973-9111, 9226-9311) under
   * `device` (shading space to frame px), for a row painted in `rect`: the paints drawn, in order; null when it
   * paints nothing. `isSh` is the `sh` operator, whose BBox is in the row's CTM and whose mesh takes no Background.
   */
  const shadingPaint = (index: number, device: Readonly<Mat6>, alpha: number, rect: Readonly<Box4>, user: Readonly<Mat6>,
    isSh: boolean, transfer: number, owner: number): Drawn[] | null => {
    const ir = scene.shadings[index] as unknown[]
    if (ir[0] === 'Dummy') {
      // "hotpink" is no "#" colour, which applyToColor leaves alone (B 9844-9847).
      return [solidPaint(HOT_PINK, alpha)]
    }
    if (ir[0] === 'RadialAxial') {
      const [, type, box, colorStops, p0, p1, r0, r1] = ir as ['RadialAxial', 'axial' | 'radial', number[] | null,
        [number, string][], [number, number], [number, number], number, number]
      if (colorStops.length === 0) {
        return null
      }
      // The BBox: sh clips to it in its CTM (B 9101-9110); a fill or stroke only on the raster pattern path
      // (B 9045-9072, 9096), in the paint's own space, and not on the origin-based path (B 9076-9093), which a
      // transfer function also turns off (B 9074-9076).
      let raster = isSh
      if (!isSh) {
        const originBased = p0[0] === 0 && p0[1] === 0 && (type !== 'radial' || p1[0] === 0 && p1[1] === 0)
        const inverse = invert(user)
        let direct = false
        if (originBased && transfer < 0 && inverse !== null) {
          const t = multiply(inverse, device)
          const n1 = Math.hypot(t[0], t[1])
          const n2 = Math.hypot(t[2], t[3])
          const ps = (t[0] * t[2] + t[1] * t[3]) / (n1 * n2)
          direct = Math.abs(ps) < 1e-3 && (type !== 'radial' || Math.abs(n1 - n2) < 1e-3)
        }
        raster = !direct
      }
      let cut: StripRun | null = null
      if (raster && box) {
        cut = rectStrips(box as Box4, device)
        if (cut === null) {
          return null
        }
      }
      const stops = parseStops(colorStops)
      /** The gradients under `to`, in pdf.js's order: the reversed one first where the circles do not contain each other (B 9060-9063, 9100-9105). */
      const gradients = (to: Readonly<Mat6>, opacity: number): Drawn[] => {
        const drawn: Drawn[] = []
        const add = (q: GradientParams | null, ordered: readonly GradientStop[]): void => {
          if (q !== null) {
            const texel = builder.gradientPaint(q.m, opacity, q.kind, q.param, q.scale, q.bias, ordered)
            drawn.push({ payload: 0, paint: ((q.radial ? PaintType.RadialGradient : PaintType.LinearGradient) << PAINT_TYPE_SHIFT
              | texel) >>> 0, slot: NO_SLOT, filter: Filter.Nearest, cut, solid: false, raster: raster && !isSh })
          }
        }
        if (conic) {
          add(gradientParams('radial', p1, p0, r1, r0, to), reversedStops(stops))
        }
        add(gradientParams(type, p0, p1, r0 ?? 0, r1 ?? 0, to), stops)
        return drawn
      }
      const conic = type === 'radial' && areConic(p0, r0, p1, r1)
      // pdf.js's raster pattern holds both gradients in one canvas, which is then one paint at the alpha, the blend
      // and the mask (B 9049-9072); an sh under a transfer function is rastered too (B 9092). Elsewhere an sh draws
      // the two one after the other (B 9094-9101).
      if (!conic || !(isSh ? transfer >= 0 : raster)) {
        return gradients(device, Math.round(alpha * 255))
      }
      const layerBox: Box4 = [rect[0], rect[1], rect[2] - rect[0], rect[3] - rect[1]]
      const entered = enter(layerBox, false, null, 0, false)
      if (entered === null) {
        notDrawn.push(owner, NotDrawn.Shading)
        return []
      }
      const inLayer = multiply(entered.map, device)
      const shape = box ? rectStrips(box as Box4, inLayer) : rectStrips([0, 0, entered.w, entered.h], IDENTITY)
      if (shape !== null) {
        for (const d of gradients(inLayer, 255)) {
          const added = builder.strips(shape.store, shape.start, shape.end, 0, d.paint, 0, stream.width, stream.height)
          if (added !== null) {
            stream.draw(added.first, added.count, NO_SLOT, Filter.Nearest, NO_SLOT, Mode.SourceOver, NO_SLOT, added.box)
          }
        }
      }
      leave()
      return [{ ...layerPaint(entered.layer, layerBox, entered.scale, entered.w, entered.h, alpha), raster: !isSh }]
    }
    // A mesh: ["Mesh", type, positions, colours, count, bounds, bbox, background] (W 28750-28757), drawn into a layer
    // over the painted part of the mesh's bounds. Its paint is cut to that part: pdf.js's pattern does not repeat, so
    // it paints nothing past the bounds, where a layer drawn at a lower resolution would repeat its edge texel.
    const [, , pos, col, count, bounds, meshBox, background] = ir as [string, number, Float32Array, Uint8Array, number,
      Box4, number[] | null, number[] | null]
    const mb = boxThrough(device, bounds)
    const r = paintedRect([Math.max(rect[0], mb[0]), Math.max(rect[1], mb[1]), Math.min(rect[2], mb[2]), Math.min(rect[3], mb[3])])
    if (r === null) {
      return null
    }
    let cut = rectStrips(r, IDENTITY)!
    // Its BBox clips in the op's user space, for sh and fills alike (B 9280).
    if (meshBox) {
      const inBox = rectStrips(meshBox as Box4, user)
      const both = new Strips()
      if (inBox !== null) {
        intersectStrips(cut, inBox, both)
      }
      if (both.count === 0) {
        return null
      }
      cut = { store: both, start: 0, end: both.count }
    }
    const layerBox: Box4 = [r[0], r[1], r[2] - r[0], r[3] - r[1]]
    const entered = enter(layerBox, false, null, 0, false)
    if (entered === null) {
      notDrawn.push(owner, NotDrawn.Shading)
      return []
    }
    // Shading space to layer px, and the vertices snapped to 1/256 px, as a GPU's 8 sub-pixel bits hold them.
    const toLayer = multiply(entered.map, device)
    const snap = (v: number): number => Math.round(v * 256) / 256
    // A Background fills the mesh's bounds for a fill pattern only (B 9298): two triangles first.
    const quad = !isSh && background ? 6 : 0
    const xy = new Float64Array(2 * (quad + count))
    const rgba = new Uint8Array(4 * (quad + count))
    if (quad > 0) {
      const corners = [[bounds[0], bounds[1]], [bounds[2], bounds[1]], [bounds[2], bounds[3]], [bounds[0], bounds[1]],
        [bounds[2], bounds[3]], [bounds[0], bounds[3]]] as const
      for (const [v, [px, py]] of corners.entries()) {
        xy[2 * v] = snap(toLayer[0] * px + toLayer[2] * py + toLayer[4])
        xy[2 * v + 1] = snap(toLayer[1] * px + toLayer[3] * py + toLayer[5])
        rgba.set([background![0]!, background![1]!, background![2]!, 255], 4 * v)
      }
    }
    for (let v = 0; v < count; v += 1) {
      const px = pos[2 * v]!
      const py = pos[2 * v + 1]!
      xy[2 * (quad + v)] = snap(toLayer[0] * px + toLayer[2] * py + toLayer[4])
      xy[2 * (quad + v) + 1] = snap(toLayer[1] * px + toLayer[3] * py + toLayer[5])
      for (let k = 0; k < 4; k += 1) {
        rgba[4 * (quad + v) + k] = col[4 * v + k]!
      }
    }
    stream.mesh(builder.vertices(xy, rgba, quad + count), quad + count)
    leave()
    return [{ ...layerPaint(entered.layer, layerBox, entered.scale, entered.w, entered.h, alpha), cut }]
  }

  /**
   * pdf.js TilingPattern (B 9327-9563): the cell drawn into a layer at the scale pdf.js draws its pattern canvas with
   * (a whole number of px per step, B 9512-9523), with no 3000 px cap; the layer is one period, or the window of the
   * tiled plane the row paints when that is smaller, and is sampled bilinear with repeat addressing, as
   * `createPattern(canvas, "repeat")`. `P` maps the pattern's space to frame px. Null when it paints nothing.
   */
  const tilingPaint = (index: number, P: Readonly<Mat6>, alpha: number, rect: Readonly<Box4>, rgb: number,
    owner: number): Drawn | null => {
    const record = scene.tilings[index]!
    const [x0, y0, x1, y1] = record.bbox
    const xs = Math.abs(record.xstep)
    const ys = Math.abs(record.ystep)
    const frameFromCell = invert(P)
    if (frameFromCell === null) {
      return null
    }
    // pdf.js _getCombinedScales (B 9386-9391): the pattern matrix's and the base transform's f32 singular values.
    const matrix = record.matrix >= 0 ? local(record.matrix) : IDENTITY
    const [mx, my] = f32Scales(matrix)
    const [bx, by] = f32Scales(multiply(P, invert(matrix) ?? IDENTITY))
    for (const s of LAYER_SCALES) {
      const sx = mx * bx * s
      const sy = my * by * s
      const sizeX = Math.max(1, Math.ceil(xs * sx))
      const sizeY = Math.max(1, Math.ceil(ys * sy))
      const kx = sizeX / xs
      const ky = sizeY / ys
      // Cell space to the texel space of the whole tiled plane, and frame px to it.
      const cellToTexel: Mat6 = [kx, 0, 0, ky, -kx * x0, -ky * y0]
      const pxToTexel = multiply(cellToTexel, frameFromCell)
      // pdf.js createPatternCanvas (B 9446-9497): on an axis where a step is fewer px than the BBox, the cell is drawn
      // at the BBox's whole-px scale, ceil(width s) / width, then folded into a period of ceil(step s) px.
      const wide = Math.ceil((x1 - x0) * sx)
      const tall = Math.ceil((y1 - y0) * sy)
      const cx = sizeX < wide ? wide / (x1 - x0) : kx
      const cy = sizeY < tall ? tall / (y1 - y0) : ky
      const contentToTexel: Mat6 = [cx, 0, 0, cy, -cx * x0, -cy * y0]
      const tb = boxThrough(pxToTexel, rect)
      // The window: a whole period where the row spans one, else the texels it reaches and one of margin each side.
      let ox = 0
      let oy = 0
      let wx = sizeX
      let wy = sizeY
      if (tb[2] - tb[0] + 2 < sizeX) {
        ox = Math.floor(tb[0]) - 1
        wx = Math.ceil(tb[2]) + 1 - ox
      }
      if (tb[3] - tb[1] + 2 < sizeY) {
        oy = Math.floor(tb[1]) - 1
        wy = Math.ceil(tb[3]) + 1 - oy
      }
      // Half of the bytes still free at most, as `enter` keeps.
      if (wx > MAX_TEXTURE_SIDE || wy > MAX_TEXTURE_SIDE || !stream.fits(8 * wx * wy, 2)) {
        continue
      }
      const uv = multiply([1 / wx, 0, 0, 1 / wy, -ox / wx, -oy / wy], pxToTexel)
      const layer = open(wx, wy, null, multiply(multiply([1, 0, 0, 1, -ox, -oy], pxToTexel), frames.at(-1)!.page), null, 0, s)
      // Every period whose cell box meets the window, in pdf.js's fold order: x then y offsets ascending (B 9466-9490).
      const cellWidth = (x1 - x0) * cx
      const cellHeight = (y1 - y0) * cy
      for (let i = Math.floor((ox - cellWidth) / sizeX); i <= Math.ceil((ox + wx) / sizeX); i += 1) {
        for (let j = Math.floor((oy - cellHeight) / sizeY); j <= Math.ceil((oy + wy) / sizeY); j += 1) {
          const left = i * sizeX - ox
          const top = j * sizeY - oy
          if (left >= wx || top >= wy || left + cellWidth <= 0 || top + cellHeight <= 0) {
            continue
          }
          // The pattern space inside the cell is the cell's own (B 9378).
          const m = multiply([1, 0, 0, 1, left, top], contentToTexel)
          walk(record.cell + 1, end[record.cell]!, m, null, new ClipCache(scene, clipRaster(m)), m, rgb, true)
        }
      }
      leave()
      return {
        payload: 0, paint: (PaintType.Image << PAINT_TYPE_SHIFT | builder.imagePaint(uv, Math.round(alpha * 255), 0)) >>> 0,
        slot: LAYER_SLOT + layer, filter: Filter.Linear | Filter.Repeat, cut: null, solid: false, raster: false,
      }
    }
    notDrawn.push(owner, NotDrawn.Tiling)
    return null
  }

  /**
   * A paint id as what the strips draw with, for a row painted in `rect` (frame px) whose user space maps to frame px
   * by `user`; `base` maps the pattern space to frame px. A solid colour is mapped by `transfer` here. Null: nothing.
   */
  const paintOf = (paintId: number, alpha: number, rect: Readonly<Box4> | null, user: Readonly<Mat6>, base: Readonly<Mat6>,
    inheritRgb: number, transfer: number, owner: number): Drawn[] | null => {
    if (paintId < 0) {
      // An uncoloured cell's rows take the pattern's colour (B 9549).
      return inheritRgb >= 0 ? [solidPaint(mapRgb(inheritRgb, transfer), alpha)] : null
    }
    const pk = paints.kind[paintId]
    if (pk === PaintKind.Solid) {
      return [solidPaint(mapRgb(paints.rgb[paintId]!, transfer), alpha)]
    }
    if (pk === PaintKind.Transparent || rect === null) {
      return null
    }
    const device = multiply(base, local(paints.xform[paintId]!))
    if (pk === PaintKind.Shading) {
      return shadingPaint(paints.ref[paintId]!, device, alpha, rect, user, false, transfer, owner)
    }
    const record = scene.tilings[paints.ref[paintId]!]!
    if (record.cell < 0) {
      return null
    }
    const cell = tilingPaint(paints.ref[paintId]!, device, alpha, rect, record.paintType === 2 ? record.rgb : -1, owner)
    return cell === null ? null : [cell]
  }

  /**
   * pdf.js showType3Text (B 11422-11478): each glyph's procedure, its `Type3Glyph` rows out of the tree, walked under
   * the glyph's matrix in the showing text's state `inner`, its own clips cut by the text's clip chain.
   */
  const drawType3 = (row: number, transform: Readonly<Mat6>, inner: Use, cache: ClipCache, paintBase: Readonly<Mat6>,
    inheritRgb: number): void => {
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
      walk(container + 1, end[container]!, u, inner, glyphClips, paintBase, inheritRgb, false)
      glyphCount += 1
    }
  }

  /**
   * Rows [first, last) under `transform` (their space to the current frame's px), inside a Type 3 glyph when `use` is
   * set. `paintBase` maps the pattern space to frame px, `inheritRgb` is an uncoloured cell's colour (-1 for none),
   * and `layered` is set inside a layer, whose content starts at ca 1, no blend and no mask (B 11714). `plain` draws
   * one leaf into the layer made for it, without its mask and blend, which that layer's composite carries.
   */
  const walk = (first: number, last: number, transform: Readonly<Mat6>, use: Use | null, cache: ClipCache,
    paintBase: Readonly<Mat6>, inheritRgb: number, layered: boolean, plain = false): void => {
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
    // Where the outermost group drawn in place for a layer ends: inside it, as inside a layer, nothing takes a Type 3
    // glyph's showing text's alpha, mask or blend again.
    let layerEnd = -1

    /**
     * A group row (pdf.js beginGroup, endGroup): true when its rows are to be walked here, in place; otherwise it is
     * skipped, or drawn into a layer composited as one image.
     */
    const drawGroup = (row: number, f: number, c: number, alpha: number, owner: number): boolean => {
      const blend = comps.blend[c]!
      const groupMask = comps.mask[c]!
      const transfer = comps.transfer[c]!
      const knockout = (f & Flag.Knockout) !== 0
      const gray = (f & Flag.Gray) !== 0
      const isolated = (f & Flag.Isolated) !== 0
      const needsIsolation = (f & Flag.NeedsIsolation) !== 0
      const level = frames.at(-1)!.knockoutLevel
      const plain = !knockout && !gray && level === 0 && blend === 0 && groupMask < 0
      // In place (B 11622), or pdf.js's replaceBackdrop (B 11677-11683, 11815-11821): the backdrop copied in and the
      // layer copied back is the picture drawn in place.
      if (plain && alpha === 1 && (!needsIsolation || !isolated && (f & Flag.HasSoftMask) === 0 || !isolated && transfer < 0)) {
        return true
      }
      // A layer at alpha 0 adds nothing, outside a knockout group, where it would still take its shape out.
      if (alpha === 0 && level === 0) {
        return false
      }
      // A layer holding one paint, composited at alpha a, is that paint at alpha a. Each glyph's fill and stroke is a
      // paint of its own, which may overlap the next; a Type 3 run counts as two, so no glyph procedure is ever drawn
      // under a group's alpha.
      if (plain && !needsIsolation && transfer < 0) {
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
          } else if (kq === Kind.Image || kq === Kind.ImageMask) {
            count += 1
          } else if (kq === Kind.Shading) {
            // An sh of circles that do not contain each other draws two gradients (B 9094-9101).
            const ir = d0[q]! < 0 ? null : scene.shadings[d0[q]!] as unknown[]
            count += ir !== null && ir[0] === 'RadialAxial' && ir[1] === 'radial'
              && areConic(ir[4] as [number, number], ir[6] as number, ir[5] as [number, number], ir[7] as number) ? 2 : 1
          }
          q += 1
        }
        if (count === 1) {
          groupAlpha *= alpha
          groupEnds.push(end[row]!)
          groupProducts.push(groupAlpha)
          layerEnd = Math.max(layerEnd, end[row]!)
          return true
        }
      }
      const box = frameBox(row, transform)
      if (box === null) {
        return false
      }
      // The composite's comp first, so its mask layer is drawn in this frame before the group's layer opens.
      const groupComp = compOf(groupMask, transfer, gray, blend, transform, use, paintBase, inheritRgb)
      if (groupComp === null) {
        notDrawn.push(owner, NotDrawn.SoftMask)
        return false
      }
      // needsBackdropCopy while a soft mask is in force (B 11676-11683): the layer starts as the parent's box.
      const init = !isolated && needsIsolation && groupMask >= 0
      let backdrop = NO_SLOT
      if (knockout && !isolated) {
        // The backdrop's copy and the group's layer, which is as large: both fit, or neither is made.
        if (!stream.fits(8 * box[2] * box[3], 3)) {
          notDrawn.push(owner, NotDrawn.GroupLayer)
          return false
        }
        backdrop = LAYER_SLOT + stream.copyOut(box[0], box[1], box[2], box[3])
      }
      const entered = enter(box, init, knockout ? { backdrop } : null, knockout ? level + 1 : 0, init || knockout)
      if (entered === null) {
        notDrawn.push(owner, NotDrawn.GroupLayer)
        return false
      }
      const inner = multiply(entered.map, transform)
      const inUse = rebased(use, entered.map)
      // A page-tree row's transform is its frame's page transform, whose clips the frame already caches.
      walk(row + 1, end[row]!, inner, inUse, use === null && row < scene.treeEnd ? frames.at(-1)!.pageClips
        : frameCache(inner, inUse), multiply(entered.map, paintBase), inheritRgb, true)
      leave()
      // The composite: the layer as an image over its box, unclipped (its content was clipped by its own chains).
      const d = layerPaint(entered.layer, box, entered.scale, entered.w, entered.h, alpha)
      shapes.clear()
      const own = rasterise(rectPath(box[0], box[1], box[0] + box[2], box[1] + box[3]), 0, 13, IDENTITY, false, shapes)
      const added = own === null ? null
        : builder.strips(own.store, own.start, own.end, 0, d.paint, groupComp.comp, stream.width, stream.height)
      if (added === null) {
        return false
      }
      const frame = frames.at(-1)!
      const element = frame.knockout !== null && frame.element === null
      if (element) {
        frame.element = []
      }
      let fits = emit({ first: added.first, count: added.count, slot: d.slot, filter: d.filter, mask: groupComp.mask,
        mode: blend, box: added.box })
      if (element) {
        fits = endElement() && fits
      }
      if (!fits) {
        notDrawn.push(owner, NotDrawn.Blend)
      }
      return false
    }

    /** A leaf row (a path, text run, image, image mask or sh) drawn with its paints, mask, transfer and blend. */
    const drawLeaf = (leaf: number, k: number, f: number, c: number, inherits: boolean, owner: number,
      box: Readonly<Box4>): void => {
      const inherit = inherits ? comps.inherit[c]! : 0
      // Inside a Type 3 glyph, a procedure that set no mask or blend runs under the showing text's (B 11458-11466).
      const ownMask = comps.mask[c]! >= 0 ? comps.mask[c]! : inherits ? use!.mask : -1
      const leafMask = plain || ownMask < 0 || hiddenMask(ownMask) ? -1 : ownMask
      const leafBlend = plain ? 0 : comps.blend[c] !== 0 ? comps.blend[c]! : inherits ? use!.blend : 0
      const leafTransfer = comps.transfer[c]!
      if (k === Kind.Path && d0[leaf]! < 0) {
        return
      }
      // pdf.js composites what one operator paints once: through the soft mask after both the fill and the stroke
      // (compose, B 10702-10717, 10988-10994, 11417), and as one knockout element under its blend mode (B 10632-10700).
      // A leaf that paints the same px twice is drawn into a layer of its own, which is then the one paint.
      let twice = (f & Flag.Fill) !== 0 && (f & Flag.Stroke) !== 0
      if (k === Kind.Text) {
        twice &&= d1[leaf]! > 0 && scene.fonts[glyphs.font[d0[leaf]!]!]!.kind !== 'type3'
      } else if (k === Kind.Shading) {
        // An sh of circles that do not contain each other draws two gradients, unless a transfer makes it one raster.
        const ir = d0[leaf]! < 0 ? null : scene.shadings[d0[leaf]!] as unknown[]
        twice = ir !== null && leafTransfer < 0 && ir[0] === 'RadialAxial' && ir[1] === 'radial'
          && areConic(ir[4] as [number, number], ir[6] as number, ir[5] as [number, number], ir[7] as number)
      } else if (k !== Kind.Path) {
        twice = false
      }
      if (twice && (leafMask >= 0 || (leafBlend !== 0 && frames.at(-1)!.knockout !== null))) {
        const composite = compOf(leafMask, -1, false, leafBlend, transform, use, paintBase, inheritRgb)
        if (composite === null) {
          notDrawn.push(owner, NotDrawn.SoftMask)
          return
        }
        const layerBox = frameBox(leaf, transform)
        if (layerBox === null) {
          return
        }
        const entered = enter(layerBox, false, null, 0, false)
        if (entered === null) {
          notDrawn.push(owner, NotDrawn.GroupLayer)
          return
        }
        const inner = multiply(entered.map, transform)
        const inUse = rebased(use, entered.map)
        // The row is walked a second time, and counted once.
        rows -= 1
        walk(leaf, leaf + 1, inner, inUse, use === null && leaf < scene.treeEnd ? frames.at(-1)!.pageClips
          : frameCache(inner, inUse), multiply(entered.map, paintBase), inheritRgb, !inherits, true)
        leave()
        const d = layerPaint(entered.layer, layerBox, entered.scale, entered.w, entered.h, 1)
        shapes.clear()
        const own = rasterise(rectPath(layerBox[0], layerBox[1], layerBox[0] + layerBox[2], layerBox[1] + layerBox[3]), 0, 13,
          IDENTITY, false, shapes)
        const added = own === null ? null
          : builder.strips(own.store, own.start, own.end, 0, d.paint, composite.comp, stream.width, stream.height)
        if (added !== null && !emit({ first: added.first, count: added.count, slot: d.slot, filter: d.filter,
          mask: composite.mask, mode: leafBlend, box: added.box })) {
          notDrawn.push(owner, NotDrawn.Blend)
        }
        return
      }
      // A solid colour carries its transfer in itself; the mask, if any, is drawn here, before anything else.
      const solidComp = compOf(leafMask, -1, false, leafBlend, transform, use, paintBase, inheritRgb)
      if (solidComp === null) {
        notDrawn.push(owner, NotDrawn.SoftMask)
        return
      }

      // The leaf's clip chain, built when it first draws something: undefined for no clip, null when it clips
      // everything. Inside a Type 3 glyph, no clip of its own is the showing text's chain (the cache's base).
      let chain: StripRun | null | undefined
      let chainRead = false
      let refused = false
      /**
       * Cuts the leaf's own strips by the paint's box, then by the clip chain, and adds them to the list as one Draw,
       * with `comp` or the leaf's own comp for the paint.
       */
      const draw = (own: StripRun | null, d: Drawn, comp: CompRef | null = null): void => {
        if (own === null) {
          return
        }
        let run = own
        if (d.cut !== null) {
          boxed.clear()
          intersectStrips(own, d.cut, boxed)
          run = { store: boxed, start: 0, end: boxed.count }
        }
        if (!chainRead) {
          chain = cache.get(clip[leaf]!)
          chainRead = true
        }
        if (chain === null) {
          return
        }
        if (chain !== undefined) {
          clipped.clear()
          intersectStrips(run, chain, clipped)
          run = { store: clipped, start: 0, end: clipped.count }
        }
        // The leaf's mask is drawn by now (solidComp), so a textured paint's comp never opens a layer here.
        const pc = comp ?? (d.solid ? solidComp
          : compOf(leafMask, leafTransfer, false, leafBlend, transform, use, paintBase, inheritRgb)!)
        const added = builder.strips(run.store, run.start, run.end, d.payload, d.paint, pc.comp, stream.width, stream.height)
        if (added !== null && !emit({ first: added.first, count: added.count, slot: d.slot, filter: d.filter, mask: pc.mask,
          mode: leafBlend, box: added.box })) {
          refused = true
        }
      }
      const drawAll = (own: StripRun | null, drawn: readonly Drawn[]): void => {
        for (const d of drawn) {
          draw(own, d)
        }
      }

      // Inside a Type 3 glyph, a paint its procedure did not set (-1) and an alpha it left alone are the showing text's.
      const fillPaint = fill[leaf]! >= 0 ? fill[leaf]! : use?.fill ?? -1
      const strokePaint = stroke[leaf]! >= 0 ? stroke[leaf]! : use?.stroke ?? -1
      // The showing text's paint keeps the base it was set against; one the procedure set has the walk's.
      const fillBase = fill[leaf]! >= 0 || use === null ? paintBase : use.fillBase
      const strokeBase = stroke[leaf]! >= 0 || use === null ? paintBase : use.strokeBase
      const fillAlpha = (use !== null && (inherit & CompInherit.FillAlpha) !== 0 ? use.fillAlpha : comps.fillAlpha[c]!) * groupAlpha
      const strokeAlpha = (use !== null && (inherit & CompInherit.StrokeAlpha) !== 0 ? use.strokeAlpha : comps.strokeAlpha[c]!)
        * groupAlpha
      const user = matrixOf(xform[leaf]!)
      const rect = paintedRect(box)
      const paintFor = (paint: number, alpha: number, base: Readonly<Mat6>): Drawn[] | null =>
        paintOf(paint, alpha, rect, user, base, inheritRgb, leafTransfer, owner)

      if (k === Kind.Shading) {
        // pdf.js shadingFill (B 11549-11575): the whole frame under the clip, in the op's user space, at the fill alpha.
        if (d0[leaf]! < 0 || rect === null) {
          return
        }
        const drawn = shadingPaint(d0[leaf]!, user, fillAlpha, rect, user, true, leafTransfer, owner)
        if (drawn !== null) {
          shapes.clear()
          const full = rectPath(0, 0, stream.width, stream.height)
          drawAll(rasterise(full, 0, full.length, IDENTITY, false, shapes), drawn)
        }
      } else if (k === Kind.Text) {
        if ((f & (Flag.Invisible | Flag.ClipOnly)) !== 0 || d1[leaf] === 0) {
          return
        }
        const font = scene.fonts[glyphs.font[d0[leaf]!]!]!
        if (font.kind === 'type3') {
          // showType3Text leaves baseTransform alone (B 11422-11478), so a pattern a procedure sets is against the
          // showing text's base: the CTM of its nearest form or annotation, else the viewport's on the page and the
          // cell's own in a tiling cell. A glyph shown from inside a procedure keeps the outer text's.
          let base = paintBase
          if (use === null) {
            let p = parent[leaf]!
            while (p >= 0 && kind[p] !== Kind.Form && kind[p] !== Kind.Annotation) {
              p = parent[p]!
            }
            base = p >= 0 ? multiply(paintBase, local(xform[p]!)) : leaf < scene.treeEnd
              ? multiply(paintBase, scene.view.transform) : paintBase
          }
          drawType3(leaf, transform, { row: owner, fill: fillPaint, stroke: strokePaint, fillAlpha, strokeAlpha,
            ...strokeStyle(style[leaf]!), depth: (use?.depth ?? 0) + 1, mask: leafMask, blend: leafBlend,
            clipBase: use?.clipBase ?? transform, fillBase, strokeBase }, cache, base, inheritRgb)
          return
        }
        // `failed` rows carry Flag.NotDrawn and never get here.
        const fillDrawn = (f & Flag.Fill) !== 0 ? paintFor(fillPaint, fillAlpha, fillBase) : null
        // pdf.js strokes text with the fill alpha (B 10319-10326, 10898-10923).
        const strokeDrawn = (f & Flag.Stroke) !== 0 ? paintFor(strokePaint, fillAlpha, strokeBase) : null
        if (fillDrawn === null && strokeDrawn === null) {
          return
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
          const at = inkBox(metrics, matrix, 2, stream.width, stream.height)
          if (fillDrawn !== null && at !== null) {
            const alpha = painter.draw(text, font.css!, size, matrix, at, null)
            shapes.clear()
            drawAll(coverageStrips(alpha, at, stream.width, stream.height, shapes), fillDrawn)
          }
          glyphCount += d1[leaf]!
          return
        }
        // The style only matters to a stroke: a fill-only row has none.
        const params = strokeDrawn === null ? null : strokeStyle(style[leaf]!)
        // pdf.js paints each glyph's fill, then its stroke, before the next glyph (B 11169-11199), and puts the run
        // through its soft mask once (B 11417). A blended or masked run is drawn as all its fills, then all its
        // strokes, each one Draw of its glyphs' coverage made one shape (N11 in the docs): glyph by glyph, a px two
        // glyphs cover would be blended or masked twice.
        const blended = leafBlend !== 0 || leafMask >= 0
        const split = blended && fillDrawn !== null && strokeDrawn !== null
        for (const pass of split ? ['fill', 'stroke'] : ['both']) {
          const fills = pass !== 'stroke' ? fillDrawn : null
          const strokes = pass !== 'fill' ? strokeDrawn : null
          // A blended run's outlines are flattened into `lines` together; its painter glyphs' bytes are kept with their boxes.
          lines.clear()
          const painted: { alpha: Uint8Array; at: Box4 }[] = []
          const outlineShape = (path: ArrayLike<number>, start: number, stop: number, u: Readonly<Mat6>, drawn: readonly Drawn[]):
            void => {
            if (blended) {
              flattenFill(path, start, stop, u, stream.width, stream.height, lines)
              return
            }
            shapes.clear()
            drawAll(rasterise(path, start, stop, u, false, shapes), drawn)
          }
          const paintedShape = (alpha: Uint8Array, at: Box4, drawn: readonly Drawn[]): void => {
            if (blended) {
              painted.push({ alpha: alpha.slice(), at })
              return
            }
            shapes.clear()
            drawAll(coverageStrips(alpha, at, stream.width, stream.height, shapes), drawn)
          }
          for (let g = d0[leaf]!; g < d0[leaf]! + d1[leaf]!; g += 1) {
            const u = glyphMatrix(transform, xform[leaf]!, g)
            // pdf.js's width in em units, a width of 0 being one device px (B 11295-11301). Not finite, which a canvas
            // refuses as a lineWidth, the stroke is not drawn: neither its outline nor its painter box would be bounded.
            const strokeWidth = params === null ? 0 : params.width || singlePixel(u)
            const stroked = strokes !== null && Number.isFinite(strokeWidth)
            // pdf.js's canvas paints nothing under a singular matrix, where one device px is not finite either.
            if (u[0] * u[3] - u[1] * u[2] === 0 || (fills === null && !stroked)) {
              continue
            }
            const counted = pass !== 'stroke'
            if (font.kind === 'outline') {
              const slot = slots[g]!
              if (slot < 0) {
                continue
              }
              const start = store.starts[slot]!
              const stop = start + store.lengths[slot]!
              if (fills !== null) {
                outlineShape(store.data, start, stop, u, fills)
              }
              if (stroked) {
                // pdf.js strokes the em-unit outline under scale(size, -size) with lineWidth /= fontSize (B 11182-11194):
                // no 1 px floor and no rescale, unlike a path's stroke.
                strokeToFill(store.data, start, stop, { ...params!, width: strokeWidth }, TOLERANCE / maxScale(u), outline)
                outlineShape(outline.data, 0, outline.length, u, strokes)
              }
              glyphCount += counted ? 1 : 0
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
            if (glyphBox[0] > stream.width + pad || glyphBox[1] > stream.height + pad || glyphBox[2] < -pad || glyphBox[3] < -pad) {
              continue
            }
            const text = String.fromCodePoint(code)
            const css = font.css!
            const { matrix, size, metrics } = missingPlacement(u, fontSize[leaf]!, w, fm0, rotated, font.remeasure, painter, text,
              css)
            if (fills !== null) {
              const at = inkBox(metrics, matrix, 2, stream.width, stream.height)
              if (at !== null) {
                paintedShape(painter.draw(text, css, size, matrix, at, null), at, fills)
              }
            }
            if (stroked) {
              // The width in font px; the dashes are in the style's own numbers, which pdf.js reads in that same space.
              const sw = strokeWidth * size
              // The pad is in frame px, where the stroke's width is emWidthPx: `sw` is not, once the size is held.
              const at = inkBox(metrics, matrix, 2 + reach, stream.width, stream.height)
              if (at !== null) {
                paintedShape(painter.draw(text, css, size, matrix, at, { ...params!, width: sw }), at, strokes)
              }
            }
            glyphCount += counted ? 1 : 0
          }
          if (!blended) {
            continue
          }
          shapes.clear()
          if (painted.length === 0) {
            drawAll(strips(false, shapes), (fills ?? strokes)!)
            continue
          }
          // The painter glyphs' bytes over their boxes' union, each over the others as coverage composites.
          const x0 = Math.min(...painted.map(({ at }) => at[0]))
          const y0 = Math.min(...painted.map(({ at }) => at[1]))
          const w = Math.max(...painted.map(({ at }) => at[0] + at[2])) - x0
          const h = Math.max(...painted.map(({ at }) => at[1] + at[3])) - y0
          const merged = new Uint8Array(w * h)
          for (const { alpha, at } of painted) {
            for (let y = 0; y < at[3]; y += 1) {
              for (let x = 0; x < at[2]; x += 1) {
                const i = (at[1] - y0 + y) * w + at[0] - x0 + x
                merged[i] = Math.round(merged[i]! + alpha[y * at[2] + x]! * (1 - merged[i]! / 255))
              }
            }
          }
          drawAll(coverageStrips(merged, [x0, y0, w, h], stream.width, stream.height, shapes), (fills ?? strokes)!)
        }
      } else if (k === Kind.Path) {
        const m = user
        const start = d0[leaf]!
        const stop = start + d1[leaf]!
        const fillDrawn = (f & Flag.Fill) !== 0 ? paintFor(fillPaint, fillAlpha, fillBase) : null
        if (fillDrawn !== null) {
          shapes.clear()
          drawAll(rasterise(pathData, start, stop, m, (f & Flag.EvenOdd) !== 0, shapes), fillDrawn)
        }
        const strokeDrawn = (f & Flag.Stroke) !== 0 ? paintFor(strokePaint, strokeAlpha, strokeBase) : null
        if (strokeDrawn !== null) {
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
          // pdf.js's raster pattern for a stroke covers only getPathBoundingBox(STROKE) (B 9678-9692): the path's
          // device box padded by lineWidth / 2 times the f32 singular values, the larger on x and the smaller on y, so
          // a miter tip or a cap past that box is not painted. A gradient drawn through that raster is cut by it too.
          let painted: readonly Drawn[] = strokeDrawn
          if (strokeDrawn.some((d) => d.raster)) {
            let x0 = Infinity
            let y0 = Infinity
            let x1 = -Infinity
            let y1 = -Infinity
            for (let i = start; i < stop;) {
              const op = pathData[i]!
              i += 1
              const coordinates = op === DRAW_OPS.moveTo || op === DRAW_OPS.lineTo ? 2 : op === DRAW_OPS.curveTo ? 6
                : op === DRAW_OPS.quadraticCurveTo ? 4 : 0
              for (let j = 0; j < coordinates; j += 2) {
                const px = m[0] * pathData[i + j]! + m[2] * pathData[i + j + 1]! + m[4]
                const py = m[1] * pathData[i + j]! + m[3] * pathData[i + j + 1]! + m[5]
                x0 = Math.min(x0, px)
                y0 = Math.min(y0, py)
                x1 = Math.max(x1, px)
                y1 = Math.max(y1, py)
              }
              i += coordinates
            }
            const [sMax, sMin] = f32Scales(m)
            const padX = sMax * lineWidth / 2
            const padY = sMin * lineWidth / 2
            const strokeBox = rectStrips([x0 - padX, y0 - padY, x1 + padX, y1 + padY], IDENTITY)
            painted = strokeDrawn.flatMap((d) => {
              if (!d.raster) {
                return [d]
              }
              if (strokeBox === null) {
                return []
              }
              if (d.cut === null) {
                return [{ ...d, cut: strokeBox }]
              }
              const both = new Strips()
              intersectStrips(d.cut, strokeBox, both)
              return [{ ...d, cut: { store: both, start: 0, end: both.count } }]
            })
          }
          shapes.clear()
          drawAll(rasterise(outline.data, 0, outline.length, outlineMatrix, false, shapes), painted)
        }
      } else {
        // Image or ImageMask. pdf.js draws the image (w, h) at (0, -h) under T = M · scale(1/w, -1/h) (B 12100-12148).
        const m = user
        const inline = (f & Flag.Inline) !== 0
        const index = d0[leaf]!
        const slot = inline ? scene.images.length + index : index
        const w = inline ? inlineSizes[2 * index]! : scene.images[index]!.width
        const h = inline ? inlineSizes[2 * index + 1]! : scene.images[index]!.height
        const deviceFromImage = multiply(m, [1 / w, 0, 0, -1 / h, 0, 0])
        const filter = smoothing(deviceFromImage, (f & Flag.Interpolate) !== 0, dpr) ? Filter.Linear : Filter.Nearest
        const { width: tw, height: th } = textureSize(w, h)
        const lod = mipLevel(multiply(deviceFromImage, [w / tw, 0, 0, h / th, 0, 0]), tw, th)
        /** The image's strips: its unit square under `placement`, or the whole px `rect` pdf.js draws it into. */
        const imageStrips = (placement: Readonly<Mat6>, rect: Readonly<Box4> | null): StripRun | null => {
          shapes.clear()
          return rect === null
            ? rasterise(UNIT_SQUARE, 0, UNIT_SQUARE.length, placement, false, shapes)
            : rasterise(rectPath(rect[0], rect[1], rect[2], rect[3]), 0, 13, IDENTITY, false, shapes)
        }
        if (k === Kind.Image) {
          const snapped = integerPlacement(deviceFromImage, 0, -h, w, h)
          const placement = snapped ?? multiply(m, [1, 0, 0, -1, 0, 1])
          const uv = invert(placement)
          if (uv === null) {
            return
          }
          // The integer rectangle pdf.js draws into, as [x0, y0, x1, y1]; none when it draws the image antialiased.
          const rect = snapped === null ? null
            : [snapped[4], snapped[5], snapped[4] + snapped[0] + snapped[2], snapped[5] + snapped[1] + snapped[3]] as Box4
          const paint = (PaintType.Image << PAINT_TYPE_SHIFT | builder.imagePaint(uv, Math.round(fillAlpha * 255), lod)) >>> 0
          draw(imageStrips(placement, rect), { payload: 0, paint, slot, filter, cut: null, solid: false, raster: false })
          return
        }
        // pdf.js _createMaskCanvas (B 10180-10255): the mask is drawn into a canvas of its device box, at the box's
        // f32 corner, and that canvas is drawn at the corner rounded to a whole px.
        const toCanvas = multiply(deviceFromImage, [1, 0, 0, 1, 0, -h])
        const [minX, minY, maxX, maxY] = boxThrough(toCanvas, [0, 0, w, h]).map(Math.fround) as Box4
        const canvasWidth = Math.round(maxX - minX) || 1
        const canvasHeight = Math.round(maxY - minY) || 1
        const inCanvas = multiply([1, 0, 0, 1, -minX, -minY], toCanvas)
        const offsetX = Math.round(minX)
        const offsetY = Math.round(minY)
        const snapped = integerPlacement(inCanvas, 0, 0, w, h)
        const placement = multiply([1, 0, 0, 1, offsetX, offsetY], snapped ?? multiply(inCanvas, [w, 0, 0, h, 0, 0]))
        // The part of the integer rectangle inside the mask's canvas.
        const rect = snapped === null ? null : [
          offsetX + Math.max(Math.min(snapped[4], snapped[4] + snapped[0] + snapped[2]), 0),
          offsetY + Math.max(Math.min(snapped[5], snapped[5] + snapped[1] + snapped[3]), 0),
          offsetX + Math.min(Math.max(snapped[4], snapped[4] + snapped[0] + snapped[2]), canvasWidth),
          offsetY + Math.min(Math.max(snapped[5], snapped[5] + snapped[1] + snapped[3]), canvasHeight)] as Box4
        // A pattern is set on that canvas in its own px (B 10249), so it moves with the canvas by the rounding.
        const patterned = fillPaint >= 0 && (paints.kind[fillPaint] === PaintKind.Shading || paints.kind[fillPaint] === PaintKind.Tiling)
        const drawn = paintOf(fillPaint, fillAlpha, paintedRect(box), user,
          patterned ? multiply([1, 0, 0, 1, offsetX - minX, offsetY - minY], fillBase) : fillBase, inheritRgb, leafTransfer, owner)
        if (drawn === null || drawn.length === 0) {
          return
        }
        if (drawn.every((d) => d.solid)) {
          const uv = invert(placement)
          if (uv === null) {
            return
          }
          for (const d of drawn) {
            const paint = (PaintType.Mask << PAINT_TYPE_SHIFT | builder.imagePaint(uv, d.payload, lod)) >>> 0
            draw(imageStrips(placement, rect), { ...d, payload: 0, paint, slot, filter })
          }
          return
        }
        // A pattern fill: the mask drawn opaque into a layer of its canvas's box, then the pattern over that box with
        // the layer as its alpha mask, as pdf.js fills the mask canvas with `getPattern` under `source-in` (B 10247-10250).
        const maskBox = paintedRect([offsetX, offsetY, offsetX + canvasWidth, offsetY + canvasHeight])
        if (maskBox === null) {
          return
        }
        const layerBox: Box4 = [maskBox[0], maskBox[1], maskBox[2] - maskBox[0], maskBox[3] - maskBox[1]]
        const entered = enter(layerBox, false, null, 0, false)
        if (entered === null) {
          notDrawn.push(owner, paints.kind[fillPaint] === PaintKind.Tiling ? NotDrawn.Tiling : NotDrawn.Shading)
          return
        }
        const inLayer = multiply(entered.map, placement)
        const uv = invert(inLayer)
        if (uv !== null) {
          // The row's soft mask, if one is in force, applies inside the layer, in its own frame.
          const maskComp = compOf(leafMask, -1, false, 0, multiply(entered.map, transform), use, multiply(entered.map, paintBase),
            inheritRgb)
          const paint = (PaintType.Mask << PAINT_TYPE_SHIFT | builder.imagePaint(uv, 0xffffffff, lod)) >>> 0
          shapes.clear()
          const own = rect === null
            ? rasterise(UNIT_SQUARE, 0, UNIT_SQUARE.length, inLayer, false, shapes)
            : rasterise(rectPath(rect[0], rect[1], rect[2], rect[3]), 0, 13, entered.map, false, shapes)
          if (maskComp === null) {
            notDrawn.push(owner, NotDrawn.SoftMask)
          } else {
            const added = own === null ? null
              : builder.strips(own.store, own.start, own.end, 0, paint, maskComp.comp, stream.width, stream.height)
            if (added !== null) {
              stream.draw(added.first, added.count, slot, filter, maskComp.mask, Mode.SourceOver, NO_SLOT, added.box)
            }
          }
        }
        leave()
        const layerComp: CompRef = {
          comp: 1 + builder.comp(Comp.AlphaMask, 0, leafBlend, 0, layerBox[0], layerBox[1], entered.scale,
            leafTransfer >= 0 ? builder.table(scene.transfers, leafTransfer) : -1, -1),
          mask: LAYER_SLOT + entered.layer,
        }
        shapes.clear()
        // pdf.js's fillRect covers the mask's own unit square, antialiased, and source-in clears the canvas outside it
        // (B 10247-10250): where the canvas's whole px pass the square's edge, the pattern is cut by its coverage.
        const boxStrips = rasterise(UNIT_SQUARE, 0, UNIT_SQUARE.length,
          multiply([1, 0, 0, 1, offsetX, offsetY], multiply(inCanvas, [w, 0, 0, h, 0, 0])), false, shapes)
        for (const d of drawn) {
          // The mask's canvas samples a pattern's canvas with the smoothing it set for the mask (B 10240), so an
          // upscaled mask reads a cell or mesh layer nearest.
          draw(boxStrips, filter === Filter.Linear ? d : { ...d, filter: d.filter & Filter.Repeat }, layerComp)
        }
      }
      if (refused) {
        notDrawn.push(owner, NotDrawn.Blend)
      }
    }

    // Where each form inside a glyph procedure ends, and the pattern base in force before it.
    const formEnds: number[] = []
    const formBases: Readonly<Mat6>[] = []
    let row = first
    while (row < last) {
      while (groupEnds.length > 0 && row >= groupEnds.at(-1)!) {
        groupEnds.pop()
        groupProducts.pop()
        groupAlpha = groupProducts.at(-1) ?? 1
      }
      while (formEnds.length > 0 && row >= formEnds.at(-1)!) {
        formEnds.pop()
        paintBase = formBases.pop()!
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
      if (box[0] > stream.width + CULL_MARGIN || box[1] > stream.height + CULL_MARGIN || box[2] < -CULL_MARGIN
        || box[3] < -CULL_MARGIN) {
        row = end[row]!
        continue
      }
      const c = comp[row]!
      // Inside a Type 3 glyph, everything not drawn is the showing text's.
      const owner = use?.row ?? row
      const inherits = use !== null && !layered && row >= layerEnd

      if (k === Kind.Group) {
        // pdf.js decides on the context's globalAlpha (B 11622), which a procedure that set none has from the text.
        const alpha = inherits && (comps.inherit[c]! & CompInherit.FillAlpha) !== 0 ? use!.fillAlpha : comps.fillAlpha[c]!
        row = drawGroup(row, f, c, alpha, owner) ? row + 1 : end[row]!
        continue
      }
      // Forms, annotations and shown optional content are walked into: their clips are in their children's chains.
      if (isContainer(k)) {
        // A form sets the pattern base to the CTM it began under (B 11587-11591), which the scene has already folded
        // into its patterns' matrices; inside a glyph procedure that CTM is in the procedure's space, so its patterns
        // map to frame px through the glyph's transform and no longer through the showing text's base.
        if (k === Kind.Form && use !== null) {
          formEnds.push(end[row]!)
          formBases.push(paintBase)
          paintBase = transform
        }
        row += 1
        continue
      }
      const frame = frames.at(-1)!
      const element = frame.knockout !== null && frame.element === null
      if (element) {
        frame.element = []
      }
      drawLeaf(row, k, f, c, inherits, owner, box)
      if (element && !endElement()) {
        notDrawn.push(owner, NotDrawn.Blend)
      }
      row += 1
    }
  }

  // pdf.js draws a page whose resources name a blend mode on a transparent canvas and puts that over white at the end
  // (W 34349; B 9958-9964, 10051-10056), so a blend over bare paper has no backdrop and is its source. A blend mode in
  // an annotation alone does not count: hasBlendModes reads the page's resources.
  let blends = false
  for (let row = 0; row < scene.treeEnd && !blends;) {
    if (kind[row] === Kind.Annotation) {
      row = end[row]!
      continue
    }
    blends = comps.blend[comp[row]!] !== 0
    row += 1
  }
  // The first layer of the job, so it fits whole.
  const paper = blends ? enter([0, 0, job.width, job.height], false, null, 0, false)! : null
  // A notDrawn entry from inside a Type 3 glyph is recorded once per glyph drawn, against the showing Text row.
  walk(0, scene.treeEnd, job.transform, null, frames.at(-1)!.pageClips, job.transform, -1, false)
  if (paper !== null) {
    leave()
    const d = layerPaint(paper.layer, [0, 0, job.width, job.height], 1, job.width, job.height, 1)
    shapes.clear()
    const own = rasterise(rectPath(0, 0, job.width, job.height), 0, 13, IDENTITY, false, shapes)!
    const added = builder.strips(own.store, own.start, own.end, 0, d.paint, 0, job.width, job.height)!
    stream.draw(added.first, added.count, d.slot, d.filter, NO_SLOT, Mode.SourceOver, NO_SLOT, added.box)
  }

  const { commands, layers } = stream.finish()
  const list = builder.finish(commands, layers, job.width, job.height)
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
      layers: stream.layers,
      layerBytes: stream.layerBytes,
      reduced,
      passes: stream.passes,
      copies: stream.copies,
    },
  }
}
