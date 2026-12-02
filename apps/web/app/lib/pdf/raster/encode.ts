/**
 * The draw list the GPU side draws (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The WebGPU renderer, *Paints and
 * layers*): strips as Vello's 24-byte strip instances, their coverage bytes, the paint records as data textures and the
 * mesh vertices (raster/protocol.ts `DrawList`).
 *
 * Ported from Vello 0.4.0 (vello_gpu, git 570f0c4): render/common/mod.rs 276-301, draw.rs 397-421, with the
 * segment visitor of vello_common strip.rs 116-196, Apache-2.0 OR MIT, Copyright 2025 the Vello Authors,
 * THIRD_PARTY_NOTICES § 8.
 * Changed: no rect strips; paint type 7 is an image mask; data textures always 4096 wide; gradient, table and comp
 * records; the commands are raster/stream.ts's.
 */
import type { Box4, Mat6 } from '../scene/matrix.ts'
import type { GradientStop } from './gradient.ts'
import {
  COMP_TEXELS, DATA_ROW_BYTES, DATA_TEXTURE_WIDTH, GRADIENT_TEXELS, IMAGE_TEXELS, INSTANCE_WORDS, MAX_DATA_ROWS,
  MESH_WORDS, PAINT_TYPE_SHIFT, PaintType, TABLE_TEXELS, type DrawList,
} from './protocol.ts'
import { FILL_GAP, type Strips } from './strips.ts'

/** Exact rounding of x / 255 for 0 <= x <= 65025. */
export function div255(x: number): number {
  return (x + 128 + ((x + 128) >> 8)) >> 8
}

/** Premultiplied RGBA8 with r in the low byte (`unpack4x8unorm` order), from `0xRRGGBB` and an alpha in [0, 1]. */
export function premulRgba8(rgb: number, alpha: number): number {
  const a8 = Math.round(alpha * 255)
  const r = div255(((rgb >>> 16) & 0xff) * a8)
  const g = div255(((rgb >>> 8) & 0xff) * a8)
  const b = div255((rgb & 0xff) * a8)
  return (r | g << 8 | b << 16 | a8 << 24) >>> 0
}

/** The rows of a data texture that holds `bytes`: whole DATA_ROW_BYTES rows, at least one. Throws above MAX_DATA_ROWS. */
export function dataRows(bytes: number): number {
  const rows = Math.max(1, Math.ceil(bytes / DATA_ROW_BYTES))
  if (rows > MAX_DATA_ROWS) {
    throw new Error(`the draw list needs ${rows} data texture rows, more than ${MAX_DATA_ROWS}`)
  }
  return rows
}

/** Grows by doubling: instances, alpha bytes, paint words, mesh vertices. `finish` returns exactly sized, fresh arrays. */
export class ListBuilder {
  #instances = new Uint32Array(INSTANCE_WORDS * 1024)
  #instanceCount = 0
  #alphas = new Uint8Array(DATA_ROW_BYTES)
  #alphaCount = 0
  // One buffer seen as words and as f32, for the paint texels' f32 bits; the same for the mesh vertices.
  #paintWords = new Uint32Array(4 * 1024)
  #paintFloats = new Float32Array(this.#paintWords.buffer)
  #paintCount = 0
  #meshWords = new Uint32Array(MESH_WORDS * 256)
  #meshFloats = new Float32Array(this.#meshWords.buffer)
  #vertexCount = 0
  // scene.transfers entry -> its table's first texel, so that a list holds each table once.
  #tables = new Map<number, number>()

  /**
   * One instance per alpha segment and per filled gap of s[start, end), clipped to a width × height frame. A
   * solid's payload is its colour; an Image or Mask paint takes each segment's `x | y << 16`; a gradient takes 0.
   * Word 5 is `comp` (0 or 1 + its texel). Returns the range added and the box, in frame px, of the px it covers at
   * all, or null when it covers none: a Draw changes no px its coverage is 0 on, in any mode, so the box is what the
   * stream compares to tell whether two Draws touch.
   */
  strips(s: Strips, start: number, end: number, payload: number, paint: number, comp: number, width: number,
    height: number): { first: number; count: number; box: Box4 } | null {
    const columns = Math.ceil(width / 4)
    const rows = Math.ceil(height / 4)
    const type = paint >>> PAINT_TYPE_SHIFT
    // The vertex shader maps an image's or a mask's own `x | y << 16` through the UV map; a gradient's comes from the position.
    const image = type === PaintType.Image || type === PaintType.Mask
    const solid = type === PaintType.Solid
    const first = this.#instanceCount
    const firstAlpha = this.#alphaCount
    const box: Box4 = [Infinity, Infinity, -Infinity, -Infinity]
    const data = s.data
    for (let i = start; i + 1 < end; i += 1) {
      const xy = data[2 * i]!
      const x = xy & 0xffff
      const y = xy >>> 16
      if (y >> 2 >= rows) {
        break
      }
      const alpha = data[2 * i + 1]! & ~FILL_GAP
      const nextXy = data[2 * i + 2]!
      const nextWord = data[2 * i + 3]!
      // `Strip::width_to`, in tiles: the columns of coverage bytes between this strip and the next.
      const tiles = Math.max(0, ((nextWord & ~FILL_GAP) >>> 2) - (alpha >>> 2)) >>> 2
      const tileX0 = x >>> 2
      const tileX1 = tileX0 + tiles
      const x1 = Math.min(tileX1, columns)
      if (tileX0 < x1) {
        const n = 16 * (x1 - tileX0)
        if (this.#alphaCount + n > this.#alphas.length) {
          let size = 2 * this.#alphas.length
          while (size < this.#alphaCount + n) {
            size *= 2
          }
          const grown = new Uint8Array(size)
          grown.set(this.#alphas.subarray(0, this.#alphaCount))
          this.#alphas = grown
        }
        this.#alphas.set(s.alphas.subarray(alpha, alpha + n), this.#alphaCount)
        this.#instance(4 * tileX0, y, 4 * (x1 - tileX0), 4 * (x1 - tileX0), this.#alphaCount / 4,
          image ? (4 * tileX0 | y << 16) : solid ? payload : 0, paint, comp)
        this.#alphaCount += n
        // The segment's bytes are 4 per px column, one per row; only px inside the frame are stored to.
        const lastColumn = Math.min(n / 4, width - 4 * tileX0)
        const lastRow = Math.min(4, height - y)
        for (let column = 0; column < lastColumn; column += 1) {
          for (let row = 0; row < lastRow; row += 1) {
            if (s.alphas[alpha + 4 * column + row] !== 0) {
              box[0] = Math.min(box[0], 4 * tileX0 + column)
              box[1] = Math.min(box[1], y + row)
              box[2] = Math.max(box[2], 4 * tileX0 + column + 1)
              box[3] = Math.max(box[3], y + row + 1)
            }
          }
        }
      }
      if ((nextWord & FILL_GAP) !== 0 && nextXy >>> 16 === y) {
        const gapEnd = Math.min((nextXy & 0xffff) >>> 2, columns)
        if (tileX1 < gapEnd) {
          this.#instance(4 * tileX1, y, 4 * (gapEnd - tileX1), 0, 0, image ? (4 * tileX1 | y << 16) : solid ? payload : 0,
            paint, comp)
          // A gap is covered whole.
          box[0] = Math.min(box[0], 4 * tileX1)
          box[1] = Math.min(box[1], y)
          box[2] = Math.max(box[2], Math.min(4 * gapEnd, width))
          box[3] = Math.max(box[3], Math.min(y + 4, height))
        }
      }
    }
    if (box[0] === Infinity) {
      this.#instanceCount = first
      this.#alphaCount = firstAlpha
      return null
    }
    return { first, count: this.#instanceCount - first, box }
  }

  /** Appends the two texels of an image or mask paint: the UV map's f32 bits, `z` and the level. Returns the first's index. */
  imagePaint(uv: Readonly<Mat6>, z: number, lod: number): number {
    const texel = this.#reserve(IMAGE_TEXELS)
    const at = 4 * texel
    this.#paintFloats.set(uv, at)
    this.#paintWords[at + 6] = z >>> 0
    this.#paintFloats[at + 7] = lod
    return texel
  }

  /**
   * The 4 texels of a gradient paint, then its stops' texels; returns the first's index. `opacity` is 0..255; `kind`,
   * `param`, `scale` and `bias` are a radial's (raster/gradient.ts), 0, 0, 1, 0 for a linear one.
   */
  gradientPaint(m: Readonly<Mat6>, opacity: number, kind: number, param: number, scale: number, bias: number,
    stops: readonly GradientStop[]): number {
    const texel = this.#reserve(GRADIENT_TEXELS + Math.ceil(stops.length / 2))
    const at = 4 * texel
    this.#paintFloats.set(m, at)
    this.#paintWords[at + 6] = opacity >>> 0
    this.#paintWords[at + 7] = texel + GRADIENT_TEXELS
    this.#paintWords[at + 8] = kind >>> 0
    this.#paintFloats[at + 9] = param
    this.#paintFloats[at + 10] = scale
    this.#paintFloats[at + 11] = bias
    this.#paintWords[at + 12] = stops.length
    for (const [i, stop] of stops.entries()) {
      this.#paintFloats[at + 4 * GRADIENT_TEXELS + 2 * i] = stop.t
      this.#paintWords[at + 4 * GRADIENT_TEXELS + 2 * i + 1] = stop.rgba >>> 0
    }
    return texel
  }

  /** 64 texels from scene.transfers entry `id`; once per id per list. Returns the first texel. */
  table(transfers: Uint8Array, id: number): number {
    const known = this.#tables.get(id)
    if (known !== undefined) {
      return known
    }
    const texel = this.#reserve(TABLE_TEXELS)
    // scene.transfers holds an entry's R, G, B and A maps one after another, 256 bytes each.
    const maps = transfers.subarray(1024 * id, 1024 * id + 1024)
    for (let i = 0; i < 256; i += 1) {
      this.#paintWords[4 * texel + i] = (maps[i]! | maps[256 + i]! << 8 | maps[512 + i]! << 16 | maps[768 + i]! << 24) >>> 0
    }
    this.#tables.set(id, texel)
    return texel
  }

  /**
   * The comp pair; returns the first texel. `bc` is the backdrop colour as `0xRRGGBB`; `transferTexel` and `maskTexel`
   * are tables' first texels, or -1 for none.
   */
  comp(kind: number, oob: number, mode: number, bc: number, originX: number, originY: number, scale: number,
    transferTexel: number, maskTexel: number): number {
    const texel = this.#reserve(COMP_TEXELS)
    const at = 4 * texel
    this.#paintWords[at] = (kind | oob << 8 | mode << 16) >>> 0
    // unpack4x8unorm's order: r in the low byte.
    this.#paintWords[at + 1] = ((bc >>> 16) & 0xff | bc & 0xff00 | (bc & 0xff) << 16 | 0xff << 24) >>> 0
    this.#paintFloats[at + 2] = originX
    this.#paintFloats[at + 3] = originY
    this.#paintFloats[at + 4] = scale
    this.#paintWords[at + 5] = transferTexel + 1
    this.#paintWords[at + 6] = maskTexel + 1
    return texel
  }

  /** Appends vertices: xy holds x, y in layer px per vertex, rgba 4 bytes per vertex of which r, g, b are read. Returns the first vertex index. */
  vertices(xy: ArrayLike<number>, rgba: ArrayLike<number>, count: number): number {
    if (MESH_WORDS * (this.#vertexCount + count) > this.#meshWords.length) {
      let size = 2 * this.#meshWords.length
      while (size < MESH_WORDS * (this.#vertexCount + count)) {
        size *= 2
      }
      const grown = new Uint32Array(size)
      grown.set(this.#meshWords.subarray(0, MESH_WORDS * this.#vertexCount))
      this.#meshWords = grown
      this.#meshFloats = new Float32Array(grown.buffer)
    }
    const first = this.#vertexCount
    for (let v = 0; v < count; v += 1) {
      const at = MESH_WORDS * (first + v)
      this.#meshFloats[at] = xy[2 * v]!
      this.#meshFloats[at + 1] = xy[2 * v + 1]!
      // The mesh shader's output is opaque, so the vertex alpha is 255 whatever pdf.js's fourth byte holds.
      this.#meshWords[at + 2] = (rgba[4 * v]! | rgba[4 * v + 1]! << 8 | rgba[4 * v + 2]! << 16 | 0xff << 24) >>> 0
    }
    this.#vertexCount += count
    return first
  }

  /** The data arrays, exactly sized; `commands` and `layers` come from Stream.finish. */
  finish(commands: Uint32Array<ArrayBuffer>, layers: Uint32Array<ArrayBuffer>, width: number, height: number): DrawList {
    const alphaRows = dataRows(this.#alphaCount)
    // A paint texel is 16 bytes.
    const paintRows = dataRows(16 * this.#paintCount)
    const alphas = new Uint8Array(alphaRows * DATA_ROW_BYTES)
    alphas.set(this.#alphas.subarray(0, this.#alphaCount))
    const paints = new Uint32Array(paintRows * 4 * DATA_TEXTURE_WIDTH)
    paints.set(this.#paintWords.subarray(0, 4 * this.#paintCount))
    return {
      width,
      height,
      instances: this.#instances.slice(0, INSTANCE_WORDS * this.#instanceCount),
      alphas,
      paints,
      commands,
      layers,
      mesh: this.#meshWords.slice(0, MESH_WORDS * this.#vertexCount),
    }
  }

  /** `texels` more paint texels, zeroed; returns the first's index. */
  #reserve(texels: number): number {
    if (4 * (this.#paintCount + texels) > this.#paintWords.length) {
      let size = 2 * this.#paintWords.length
      while (size < 4 * (this.#paintCount + texels)) {
        size *= 2
      }
      const grown = new Uint32Array(size)
      grown.set(this.#paintWords.subarray(0, 4 * this.#paintCount))
      this.#paintWords = grown
      this.#paintFloats = new Float32Array(grown.buffer)
    }
    const texel = this.#paintCount
    this.#paintCount += texels
    return texel
  }

  #instance(x: number, y: number, width: number, dense: number, column: number, payload: number, paint: number,
    comp: number): void {
    const at = INSTANCE_WORDS * this.#instanceCount
    if (at + INSTANCE_WORDS > this.#instances.length) {
      const grown = new Uint32Array(2 * this.#instances.length)
      grown.set(this.#instances)
      this.#instances = grown
    }
    const words = this.#instances
    words[at] = (x | y << 16) >>> 0
    words[at + 1] = (width | dense << 16) >>> 0
    words[at + 2] = column
    words[at + 3] = payload >>> 0
    words[at + 4] = paint >>> 0
    words[at + 5] = comp >>> 0
    this.#instanceCount += 1
  }
}
