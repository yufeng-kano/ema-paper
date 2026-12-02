/**
 * The messages between the viewer and the raster worker, and the draw list the worker hands the GPU
 * side (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Stage 5: text, § Stage 6: paints and layers). Shared by the
 * worker, the renderer and the tests.
 */
import type { Mat6 } from '../scene/matrix.ts'
import { SCENE_VERSION, type PageScene } from '../scene/scene.ts'
import type { StrokeParams } from './stroke.ts'

/** A strip instance is Vello's 24-byte `GpuStrip`: 6 u32 words. */
export const INSTANCE_WORDS = 6
/** Both data textures are rgba32uint, this many texels wide (the shader's DATA_WIDTH_BITS = 12). */
export const DATA_TEXTURE_WIDTH = 4096
/** Bytes in one row of a data texture: 4096 texels of 16 bytes. */
export const DATA_ROW_BYTES = 65_536
/** At most this many rows per data texture (256 MiB); a job that needs more fails. */
export const MAX_DATA_ROWS = 4096
/** A slot, mask or backdrop word that names nothing; as a frame word, the target. */
export const NO_SLOT = 0xffff_ffff
/** The WebGPU default `maxTextureDimension2D`; the device asks for no limits, so this is the limit. */
export const MAX_TEXTURE_SIDE = 8192

/** Instance word 4: `type << PAINT_TYPE_SHIFT | texel`. 2 and 3 are Vello's gradient types, 6 and 7 its image types (7 is ours: a mask). */
export const PaintType = { Solid: 0, LinearGradient: 2, RadialGradient: 3, Image: 6, Mask: 7 } as const
export type PaintType = (typeof PaintType)[keyof typeof PaintType]
export const PAINT_TYPE_SHIFT = 26
export const PAINT_TEXEL_MASK = 0x00ff_ffff
/** A Draw's filter word: bit 0 linear, bit 1 repeat addressing. Linear | Repeat = 3. */
export const Filter = { Nearest: 0, Linear: 1, Repeat: 2 } as const

/** Command words: `Op` first. Draw [0, first, count, slot, filter, mask, mode, backdrop]; Frame [1, frame, 0…];
 * Copy [2, from, to, x, y, w, h, dx | dy << 16]; Mesh [3, first vertex, vertex count, 0…]. */
export const Op = { Draw: 0, Frame: 1, Copy: 2, Mesh: 3 } as const
export const COMMAND_WORDS = 8
/** A frame, slot, mask or backdrop word at or above this names layer `word - LAYER_SLOT`; NO_SLOT is the target
 * (as a frame) or none. Image slots stay below it. */
export const LAYER_SLOT = 0x4000_0000
/** A Draw's mode word: 0 source-over, 1-15 `BLEND_MODES` (scene/scene.ts), then knockout's two. */
export const Mode = { SourceOver: 0, Erase: 16, Restore: 17 } as const
/** Comp texel 0's low byte. One of the two masks, or neither; the gray bits may be or-ed in. */
export const Comp = { AlphaMask: 1, LuminosityMask: 2, GrayMask: 4, GrayPaint: 8 } as const
/** Texels per paint record in `paints`. */
export const IMAGE_TEXELS = 2
export const GRADIENT_TEXELS = 4
export const COMP_TEXELS = 2
/** A transfer table: 256 words, word i = R[i] | G[i] << 8 | B[i] << 16 | A[i] << 24. */
export const TABLE_TEXELS = 64
/** A mesh vertex: x and y as f32 bits in its layer's px, then rgba8 (r low, a 255). */
export const MESH_WORDS = 3
/** A job's layers hold at most LAYER_FACTOR times its target's bytes: three, and one for the layer a page with a blend mode is drawn into (docs/pdf-viewer.md § Stage 6). */
export const LAYER_FACTOR = 4
/** Render passes per job, at most: Frame commands. */
export const MAX_PASSES = 256
/** The smallest scale a layer is drawn at under the bound. */
export const MIN_LAYER_SCALE = 1 / 8

/**
 * Why a row of the page tree is drawn as nothing (docs/pdf-viewer.md § Stage 4, § Stage 5, § Stage 6). A value is
 * never reused. From stage 6 the codes are reached only at the job's bounds.
 */
export const NotDrawn = { Shading: 2, Tiling: 3, Blend: 4, SoftMask: 5, GroupLayer: 7, Transfer: 8 } as const
export type NotDrawn = (typeof NotDrawn)[keyof typeof NotDrawn]

/** What the GPU side draws into one target. Each array has an ArrayBuffer of its own, which the reply transfers (postMessage refuses a buffer listed twice). */
export interface DrawList {
  /** The target's size in device px, 1..MAX_TEXTURE_SIDE each. */
  width: number
  height: number
  /** INSTANCE_WORDS per instance; word 5 is 0, or 1 + the first texel of the instance's comp pair. */
  instances: Uint32Array<ArrayBuffer>
  /** The alpha texture's bytes: whole DATA_ROW_BYTES rows, at least one. */
  alphas: Uint8Array<ArrayBuffer>
  /** Paint records, gradient stops, transfer tables and comp pairs, 4 words a texel, whole rows, at least one. */
  paints: Uint32Array<ArrayBuffer>
  /** COMMAND_WORDS per command, in drawing order (docs/pdf-viewer.md § The WebGPU renderer, *Paints and layers*). */
  commands: Uint32Array<ArrayBuffer>
  /** Width and height per layer index, each 1..MAX_TEXTURE_SIDE. */
  layers: Uint32Array<ArrayBuffer>
  /** MESH_WORDS per vertex. */
  mesh: Uint32Array<ArrayBuffer>
}

/** The worker's own figures for one job, for the console report. */
export interface RegionStats {
  ms: number
  rows: number
  tiles: number
  strips: number
  instances: number
  alphaBytes: number
  /**
   * Glyphs drawn, of every kind: an outline glyph with a slot and a paint, a glyph with no outline that passed its
   * cull, each glyph of an invented font's run, and each Type 3 glyph whose procedure was walked.
   */
  glyphs: number
  /** Layers in `layers`, backdrops included. */
  layers: number
  /** Their bytes, 4 × w × h each: what the job's draw allocates until its GPU work is done. */
  layerBytes: number
  /** Layers drawn below full resolution under the bound. */
  reduced: number
  /** Frame commands. */
  passes: number
  /** Copy commands. */
  copies: number
}

/**
 * The outlines of a page's glyphs that the worker does not hold yet, posted at most once per reading and just
 * before its `scene`. Outline k is paths[offsets[k], offsets[k + 1]), in pdf.js's DrawOPS encoding, in em units
 * with the font matrix applied, y up. `ids` are commonObjs ids, `<loadedName>_path_<fontChar>`. Both arrays are
 * transferred.
 */
export interface GlyphsRequest { type: 'glyphs'; ids: string[]; offsets: Uint32Array<ArrayBuffer>; paths: Float32Array<ArrayBuffer> }

export type RasterRequest =
  | GlyphsRequest
  /** Posted once per reading; a structured clone, not a transfer. */
  | { type: 'scene'; reading: number; scene: PageScene; ocVisible: Uint8Array; inlineSizes: Uint32Array }
  /** `transform` maps page space (scene.view) to the target's px; `dpr` is devicePixelRatio, for smoothing. */
  | { type: 'region'; job: number; reading: number; width: number; height: number; transform: Mat6; dpr: number }
  | { type: 'drop'; reading: number }
  /** Every outline and every scene goes: the outlines posted met their bound (glyphs.ts `OUTLINE_BYTES`). */
  | { type: 'forget' }

/** A text's extent as the painter's canvas measures it, in font px at the size asked: measureText's `width` and its `actualBoundingBox*` values. */
export interface GlyphMetrics { width: number; left: number; right: number; ascent: number; descent: number }

/**
 * Draws text the way the raster worker's OffscreenCanvas does (docs/pdf-viewer.md § The WebGPU renderer, *Text*).
 * The worker's own painter is the only one in the app; `raster/missing.ts` has the stand-in that tests and hashes use.
 */
export interface GlyphPainter {
  /** pdf.js `isFontSubpixelAAEnabled` (B 11223-11238), probed on this painter's canvas. */
  readonly aa: boolean
  /** `css` is a scene font's string without its size (scene/text.ts `missingFontCss`). */
  measure(text: string, css: string, size: number): GlyphMetrics
  /**
   * `m` maps font px (the text's origin at 0, y down, at `size` px) to target px; `box` is [x, y, w, h] in whole
   * target px. Fills when `stroke` is null, else strokes, in an opaque colour, and returns w·h coverage bytes
   * (row-major). The array is the painter's and is valid until its next call.
   */
  draw(text: string, css: string, size: number, m: Readonly<Mat6>, box: readonly [number, number, number, number],
    stroke: StrokeParams | null): Uint8Array
}

export type RasterReply =
  /** `notDrawn` is pairs of (row, NotDrawn). Every typed array here is transferred. */
  | { type: 'drawn'; job: number; list: DrawList; notDrawn: Int32Array<ArrayBuffer>; stats: RegionStats }
  | { type: 'failed'; job: number; message: string }

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null
}

function isId(value: unknown): boolean {
  return Number.isSafeInteger(value) && (value as number) >= 0
}

function isSide(value: unknown): boolean {
  return Number.isInteger(value) && (value as number) >= 1 && (value as number) <= MAX_TEXTURE_SIDE
}

/** Shape only: the scene's contents are never read here, and the order of a glyphs request's offsets is GlyphStore.add's to check. */
export function isRasterRequest(value: unknown): value is RasterRequest {
  if (!isRecord(value)) {
    return false
  }
  // These two belong to the document, not to a reading, so they are checked before `reading` is.
  if (value.type === 'forget') {
    return true
  }
  if (value.type === 'glyphs') {
    const { ids, offsets, paths } = value
    return Array.isArray(ids) && ids.every((id) => typeof id === 'string')
      && offsets instanceof Uint32Array && paths instanceof Float32Array
      && offsets.length === ids.length + 1 && offsets[ids.length] === paths.length
  }
  if (!isId(value.reading)) {
    return false
  }
  switch (value.type) {
    case 'scene':
      return isRecord(value.scene) && value.scene.version === SCENE_VERSION
        && value.ocVisible instanceof Uint8Array
        && value.inlineSizes instanceof Uint32Array && value.inlineSizes.length % 2 === 0
    case 'region':
      return isId(value.job) && isSide(value.width) && isSide(value.height)
        && Array.isArray(value.transform) && value.transform.length === 6
        && value.transform.every((entry) => Number.isFinite(entry))
        && Number.isFinite(value.dpr) && (value.dpr as number) > 0
    case 'drop':
      return true
    default:
      return false
  }
}

export function isRasterReply(value: unknown): value is RasterReply {
  if (!isRecord(value) || !isId(value.job)) {
    return false
  }
  switch (value.type) {
    case 'drawn': {
      const list = value.list
      return isRecord(list)
        && list.instances instanceof Uint32Array && list.alphas instanceof Uint8Array
        && list.paints instanceof Uint32Array && list.commands instanceof Uint32Array
        && list.layers instanceof Uint32Array && list.mesh instanceof Uint32Array
        && value.notDrawn instanceof Int32Array && isRecord(value.stats)
    }
    case 'failed':
      return typeof value.message === 'string'
    default:
      return false
  }
}

/** The buffers a reply moves: the seven of 'drawn', none otherwise. */
export function replyTransfer(reply: RasterReply): ArrayBuffer[] {
  if (reply.type !== 'drawn') {
    return []
  }
  const { instances, alphas, paints, commands, layers, mesh } = reply.list
  return [instances.buffer, alphas.buffer, paints.buffer, commands.buffer, layers.buffer, mesh.buffer, reply.notDrawn.buffer]
}

/**
 * Null when the GPU side can encode `list` as it stands; otherwise the first broken rule, in English, for the job line.
 * Structure only, in one pass: the pass count and the layer bytes are the worker's to keep.
 */
export function commandsError(list: DrawList): string | null {
  const { width, height, commands, layers, mesh } = list
  if (commands.length % COMMAND_WORDS !== 0 || layers.length % 2 !== 0 || mesh.length % MESH_WORDS !== 0) {
    return `the arrays are not whole: ${commands.length} command words, ${layers.length} layer words, ${mesh.length} mesh words`
  }
  // encodeFrame makes each data texture byteLength / DATA_ROW_BYTES rows high: a part row or none is no texture.
  for (const [name, bytes] of [['alphas', list.alphas.byteLength], ['paints', list.paints.byteLength]] as const) {
    if (bytes === 0 || bytes % DATA_ROW_BYTES !== 0 || bytes > MAX_DATA_ROWS * DATA_ROW_BYTES) {
      return `${name} holds ${bytes} bytes, not 1..${MAX_DATA_ROWS} rows of ${DATA_ROW_BYTES}`
    }
  }
  if (list.instances.length % INSTANCE_WORDS !== 0) {
    return `the instances are not whole: ${list.instances.length} words`
  }
  for (let k = 0; k < layers.length; k += 2) {
    if (!isSide(layers[k]) || !isSide(layers[k + 1])) {
      return `layer ${k / 2} is ${layers[k]}x${layers[k + 1]}, outside 1..${MAX_TEXTURE_SIDE}`
    }
  }
  const layerCount = layers.length / 2
  const isLayer = (word: number) => word >= LAYER_SLOT && word - LAYER_SLOT < layerCount
  const instanceCount = list.instances.length / INSTANCE_WORDS
  // The frame of the open pass, or null where none is open: at the start and after a Copy.
  let frame: number | null = null
  let targetFramed = false
  for (let i = 0; i < commands.length / COMMAND_WORDS; i += 1) {
    const at = COMMAND_WORDS * i
    const op = commands[at]!
    const a = commands[at + 1]!
    const b = commands[at + 2]!
    if (op > Op.Mesh) {
      return `command ${i}: op ${op} is not a Draw, Frame, Copy or Mesh`
    }
    if ((op === Op.Draw || op === Op.Mesh) && frame === null) {
      return `command ${i}: ${op === Op.Draw ? 'Draw' : 'Mesh'} outside a pass, with no Frame before it`
    }
    if (op === Op.Frame) {
      if (a !== NO_SLOT && !isLayer(a)) {
        return `command ${i}: Frame ${a} is neither the target nor a layer`
      }
      frame = a
      targetFramed ||= a === NO_SLOT
    } else if (op === Op.Draw) {
      const slot = commands[at + 3]!
      const filter = commands[at + 4]!
      const mask = commands[at + 5]!
      const mode = commands[at + 6]!
      const backdrop = commands[at + 7]!
      if (a + b > instanceCount || filter > (Filter.Linear | Filter.Repeat) || mode > Mode.Restore) {
        return `command ${i}: Draw of instances ${a}..${a + b} of ${instanceCount}, filter ${filter}, mode ${mode}`
      }
      if (slot >= LAYER_SLOT && slot !== NO_SLOT && !isLayer(slot)) {
        return `command ${i}: Draw's slot ${slot} names no layer`
      }
      // A blend or a restore reads its backdrop at each pixel it covers, so it has one; no other mode binds one.
      // That the backdrop reaches those pixels is the worker's to keep: the coverage that decides them is not read here.
      const reads = (mode >= 1 && mode < Mode.Erase) || mode === Mode.Restore
      if ((mask !== NO_SLOT && !isLayer(mask)) || (reads ? !isLayer(backdrop) : backdrop !== NO_SLOT)) {
        return `command ${i}: Draw of mode ${mode} with mask ${mask} and backdrop ${backdrop}`
      }
      // WebGPU forbids one texture as the pass's attachment and as a binding of the same pass.
      if (frame !== NO_SLOT && (slot === frame || mask === frame || backdrop === frame)) {
        return `command ${i}: Draw samples its own frame`
      }
    } else if (op === Op.Copy) {
      frame = null
      if (a === b || (a !== NO_SLOT && !isLayer(a)) || !isLayer(b)) {
        return `command ${i}: Copy from ${a} to ${b}, which must be the target or a layer, into another layer`
      }
      const x = commands[at + 3]!
      const y = commands[at + 4]!
      const w = commands[at + 5]!
      const h = commands[at + 6]!
      const dx = commands[at + 7]! & 0xffff
      const dy = commands[at + 7]! >>> 16
      const fromWidth = a === NO_SLOT ? width : layers[2 * (a - LAYER_SLOT)]!
      const fromHeight = a === NO_SLOT ? height : layers[2 * (a - LAYER_SLOT) + 1]!
      if (x + w > fromWidth || y + h > fromHeight
        || dx + w > layers[2 * (b - LAYER_SLOT)]! || dy + h > layers[2 * (b - LAYER_SLOT) + 1]!) {
        return `command ${i}: Copy of ${w}x${h} from (${x}, ${y}) to (${dx}, ${dy}) passes a frame's edge`
      }
    } else {
      if (a + b > mesh.length / MESH_WORDS) {
        return `command ${i}: Mesh of vertices ${a}..${a + b} of ${mesh.length / MESH_WORDS}`
      }
      if (frame === NO_SLOT) {
        return `command ${i}: Mesh into the target, not a layer`
      }
    }
  }
  return targetFramed ? null : 'the target is never framed'
}
