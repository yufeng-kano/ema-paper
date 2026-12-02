/**
 * The CPU reference compositor (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The WebGPU renderer, *Paints and
 * layers*): a draw list's command stream composited as the strip and mesh shaders and the GPU's blend do it, for the
 * tests and `pnpm raster:hashes` only, never for the page.
 *
 * Every frame is premultiplied RGBA8 and every store rounds once, as a float blend into an 8-bit frame does: the target
 * is cleared to opaque white and a layer to transparent at its first pass, unless a copy wrote into it first. Images
 * sample their mip chain, built as the GPU builds it, nearest or bilinear with 8-bit weights.
 *
 * Ported from Vello 0.4.0 (vello_gpu_shaders, git 570f0c4): shaders/helpers/blend.wesl 43-70, 137-272 and
 * shaders/blend.wesl 117-130, Apache-2.0 OR MIT, Copyright 2026 the Vello Authors, THIRD_PARTY_NOTICES § 8.
 * Changed: transcribed to TypeScript per pixel, f64.
 */
import { radialT, stopColour, type GradientParams, type GradientStop } from './gradient.ts'
import {
  Comp, COMMAND_WORDS, Filter, LAYER_SLOT, MESH_WORDS, Mode, NO_SLOT, Op, PAINT_TEXEL_MASK,
  PAINT_TYPE_SHIFT, PaintType, type DrawList,
} from './protocol.ts'
import { mipLevelCount } from './sampling.ts'
import { div255 } from './encode.ts'

/** Premultiplied RGBA8 level 0 of an image or mask; frames are clamped, as a unorm store is. */
export interface Texture { width: number; height: number; data: Uint8Array | Uint8ClampedArray }

/** Rec. 709, as pdf.js's gray group (build/pdf.mjs 11850-11857). */
const LUMA_709 = [0.2126, 0.7152, 0.0722] as const

/** WGSL `round`: a tie goes to the even neighbour, where Math.round takes it up. */
function roundEven(v: number): number {
  const floor = Math.floor(v)
  const rest = v - floor
  return rest > 0.5 || (rest === 0.5 && floor % 2 !== 0) ? floor + 1 : floor
}

/** A texel at (x, y), wrapped for the repeat address mode, else clamped to the edge. */
function fetch(t: Texture, x: number, y: number, channel: number, repeat: boolean): number {
  const tx = repeat ? ((x % t.width) + t.width) % t.width : Math.min(Math.max(x, 0), t.width - 1)
  const ty = repeat ? ((y % t.height) + t.height) % t.height : Math.min(Math.max(y, 0), t.height - 1)
  return t.data[4 * (ty * t.width + tx) + channel]!
}

/** Bilinear with the GPU's 8-bit weights at texel coordinate (x, y) (texel centres at whole numbers), unrounded; both neighbours wrap under repeat. */
function bilinear(t: Texture, x: number, y: number, channel: number, repeat: boolean): number {
  const x0 = Math.floor(x)
  const y0 = Math.floor(y)
  const fx = Math.round((x - x0) * 256)
  const fy = Math.round((y - y0) * 256)
  const upper = fetch(t, x0, y0, channel, repeat) * (256 - fx) + fetch(t, x0 + 1, y0, channel, repeat) * fx
  const lower = fetch(t, x0, y0 + 1, channel, repeat) * (256 - fx) + fetch(t, x0 + 1, y0 + 1, channel, repeat) * fx
  return (upper * (256 - fy) + lower * fy) / 65536
}

/** The mip chain the GPU builds at upload: level l from l - 1, bilinear at each destination texel centre, rounded to nearest. */
export function mipChain(level0: Texture): Texture[] {
  const chain = [level0]
  const levels = mipLevelCount(level0.width, level0.height)
  for (let level = 1; level < levels; level += 1) {
    const source = chain[level - 1]!
    const width = Math.max(1, level0.width >> level)
    const height = Math.max(1, level0.height >> level)
    const data = new Uint8Array(4 * width * height)
    for (let y = 0; y < height; y += 1) {
      for (let x = 0; x < width; x += 1) {
        const sx = ((x + 0.5) * source.width) / width - 0.5
        const sy = ((y + 0.5) * source.height) / height - 0.5
        for (let channel = 0; channel < 4; channel += 1) {
          data[4 * (y * width + x) + channel] = Math.round(bilinear(source, sx, sy, channel, false))
        }
      }
    }
    chain.push({ width, height, data })
  }
  return chain
}

// Vello helpers/blend.wesl 137-272: the mix modes 1-15 on unpremultiplied RGB.
const lum = (c: readonly number[]) => 0.3 * c[0]! + 0.59 * c[1]! + 0.11 * c[2]!
const sat = (c: readonly number[]) => Math.max(c[0]!, c[1]!, c[2]!) - Math.min(c[0]!, c[1]!, c[2]!)

function clipColor(c: number[]): number[] {
  const l = lum(c)
  const n = Math.min(c[0]!, c[1]!, c[2]!)
  const x = Math.max(c[0]!, c[1]!, c[2]!)
  let out = c
  if (n < 0 && l - n > 0) {
    out = out.map((v) => l + ((v - l) * l) / (l - n))
  }
  if (x > 1 && x - l > 0) {
    out = out.map((v) => l + ((v - l) * (1 - l)) / (x - l))
  }
  return out
}

const setLum = (c: readonly number[], l: number) => clipColor(c.map((v) => v + (l - lum(c))))

/** set_sat: set_sat_inner on the channels sorted as blend.wesl's branches sort them, a tie kept in channel order. */
function setSat(c: readonly number[], s: number): number[] {
  const [min, mid, max] = [0, 1, 2].sort((a, b) => c[a]! - c[b]! || a - b) as [number, number, number]
  const out = [0, 0, 0]
  if (c[max]! > c[min]!) {
    out[mid] = ((c[mid]! - c[min]!) * s) / (c[max]! - c[min]!)
    out[max] = s
  }
  return out
}

const screen = (b: number, s: number) => b + s - b * s
const hardLight = (b: number, s: number) => (s <= 0.5 ? b * 2 * s : screen(b, 2 * s - 1))
const colorDodge = (b: number, s: number) => (b === 0 ? 0 : s === 1 ? 1 : Math.min(1, b / (1 - s)))
const colorBurn = (b: number, s: number) => (b === 1 ? 1 : s === 0 ? 0 : 1 - Math.min(1, (1 - b) / s))

function softLight(b: number, s: number): number {
  const d = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : Math.sqrt(b)
  return s <= 0.5 ? b - (1 - 2 * s) * b * (1 - b) : b + (2 * s - 1) * (d - b)
}

/** blend_mix: mode 1-15 (scene/scene.ts BLEND_MODES) of backdrop `cb` and source `cs`, unpremultiplied; any other mode is the source. */
function blendMix(cb: readonly number[], cs: readonly number[], mode: number): number[] {
  const each = (f: (b: number, s: number) => number) => [f(cb[0]!, cs[0]!), f(cb[1]!, cs[1]!), f(cb[2]!, cs[2]!)]
  switch (mode) {
    case 1: return each((b, s) => b * s)
    case 2: return each(screen)
    case 3: return each((b, s) => hardLight(s, b))
    case 4: return each(Math.min)
    case 5: return each(Math.max)
    case 6: return each(colorDodge)
    case 7: return each(colorBurn)
    case 8: return each(hardLight)
    case 9: return each(softLight)
    case 10: return each((b, s) => Math.abs(b - s))
    case 11: return each((b, s) => b + s - 2 * b * s)
    case 12: return setLum(setSat(cs, sat(cb)), lum(cb))
    case 13: return setLum(setSat(cb, sat(cs)), lum(cb))
    case 14: return setLum(cs, lum(cb))
    case 15: return setLum(cb, lum(cs))
    default: return [cs[0]!, cs[1]!, cs[2]!]
  }
}

/** blend_over (blend.wesl 43-70 with COMPOSE_SRC_OVER): premultiplied backdrop and source in, premultiplied out. */
function blendMixCompose(backdrop: readonly number[], src: readonly number[], mode: number): number[] {
  const cs = [0, 1, 2].map((k) => src[k]! / Math.max(src[3]!, 1e-15))
  const cb = [0, 1, 2].map((k) => backdrop[k]! / Math.max(backdrop[3]!, 1e-15))
  const blended = blendMix(cb, cs, mode)
  // WGSL mix(a, b, t) = a (1 - t) + b t.
  const mixed = [0, 1, 2].map((k) => cs[k]! * (1 - backdrop[3]!) + blended[k]! * backdrop[3]!)
  return [...[0, 1, 2].map((k) => backdrop[k]! * (1 - src[3]!) + mixed[k]! * src[3]!), src[3]! + backdrop[3]! * (1 - src[3]!)]
}

/** Triangles of mesh vertices [first, first + count) into `frame`, as the mesh pipeline draws them: opaque, unblended. */
function drawMesh(frame: Texture, words: Uint32Array, floats: Float32Array, first: number, count: number): void {
  const { width, height, data } = frame
  // Positions at 1/256 px, as a GPU's 8 sub-pixel bits hold them, so the edge functions are exact integers and two
  // triangles sharing an edge never both miss, nor both cover, a pixel centre on it.
  const S = 256
  for (let v = first; v + 2 < first + count; v += 3) {
    let p = [0, 1, 2].map((k) => [Math.round(floats[MESH_WORDS * (v + k)]! * S), Math.round(floats[MESH_WORDS * (v + k) + 1]! * S)])
    let c = [0, 1, 2].map((k) => words[MESH_WORDS * (v + k) + 2]!)
    let area = (p[1]![0]! - p[0]![0]!) * (p[2]![1]! - p[0]![1]!) - (p[1]![1]! - p[0]![1]!) * (p[2]![0]! - p[0]![0]!)
    if (area === 0) {
      continue
    }
    if (area < 0) {
      p = [p[0]!, p[2]!, p[1]!]
      c = [c[0]!, c[2]!, c[1]!]
      area = -area
    }
    const [a, b, d] = p as [number[], number[], number[]]
    const edge = (from: number[], to: number[], x: number, y: number) => (to[0]! - from[0]!) * (y - from[1]!) - (to[1]! - from[1]!) * (x - from[0]!)
    // The top-left rule: of an edge's two directions exactly one counts, so a centre on a shared edge is drawn once.
    // With the area positive (y down), an edge going up is a left edge and one going right is a top edge.
    const topLeft = (from: number[], to: number[]) => to[1]! < from[1]! || (to[1] === from[1] && to[0]! > from[0]!)
    const owns = [topLeft(b, d), topLeft(d, a), topLeft(a, b)]
    const x0 = Math.max(0, Math.floor(Math.min(a[0]!, b[0]!, d[0]!) / S))
    const x1 = Math.min(width - 1, Math.ceil(Math.max(a[0]!, b[0]!, d[0]!) / S))
    const y0 = Math.max(0, Math.floor(Math.min(a[1]!, b[1]!, d[1]!) / S))
    const y1 = Math.min(height - 1, Math.ceil(Math.max(a[1]!, b[1]!, d[1]!) / S))
    for (let y = y0; y <= y1; y += 1) {
      for (let x = x0; x <= x1; x += 1) {
        const px = x * S + S / 2
        const py = y * S + S / 2
        const w = [edge(b, d, px, py), edge(d, a, px, py), edge(a, b, px, py)]
        if (w.some((e, k) => e < 0 || (e === 0 && !owns[k]))) {
          continue
        }
        const at = 4 * (y * width + x)
        for (let channel = 0; channel < 3; channel += 1) {
          // The colours interpolated at the centre, rounded once by the unorm store.
          data[at + channel] = Math.round((w[0]! * ((c[0]! >>> (8 * channel)) & 0xff) + w[1]! * ((c[1]! >>> (8 * channel)) & 0xff)
            + w[2]! * ((c[2]! >>> (8 * channel)) & 0xff)) / area)
        }
        data[at + 3] = 255
      }
    }
  }
}

/** The target as the GPU draws it, straight RGBA8 (alpha 255): the list's commands in order, one rounding per store. `textures` by slot. */
export function composeList(list: DrawList, textures: readonly (Texture[] | null)[]): Uint8Array {
  const { width, height, instances, alphas, paints, commands, layers, mesh } = list
  const floats = new Float32Array(paints.buffer, paints.byteOffset, paints.length)
  const meshFloats = new Float32Array(mesh.buffer, mesh.byteOffset, mesh.length)
  // Frame k is layer k, and the last one the target; a new texture is zero-filled, as WebGPU makes it.
  const count = layers.length / 2
  const frames: Texture[] = []
  for (let k = 0; k < count; k += 1) {
    frames.push({ width: layers[2 * k]!, height: layers[2 * k + 1]!, data: new Uint8ClampedArray(4 * layers[2 * k]! * layers[2 * k + 1]!) })
  }
  frames.push({ width, height, data: new Uint8ClampedArray(4 * width * height) })
  const frameOf = (word: number) => frames[word === NO_SLOT ? count : word - LAYER_SLOT]!
  // Written by a pass or a copy: a later pass loads it.
  const written = new Set<Texture>()
  // The 1×1 transparent texture bound where a Draw names no image, mask or backdrop.
  const blank: Texture = { width: 1, height: 1, data: new Uint8Array(4) }
  const stopsAt = new Map<number, GradientStop[]>()
  let frame: Texture | null = null
  const color = [0, 0, 0, 0]

  for (let i = 0; i < commands.length; i += COMMAND_WORDS) {
    const op = commands[i]!
    if (op === Op.Frame) {
      frame = frameOf(commands[i + 1]!)
      if (!written.has(frame)) {
        frame.data.fill(commands[i + 1] === NO_SLOT ? 255 : 0)
        written.add(frame)
      }
      continue
    }
    if (op === Op.Copy) {
      // A copy ends the pass.
      frame = null
      const from = frameOf(commands[i + 1]!)
      const to = frameOf(commands[i + 2]!)
      const [x, y, w, h, dxdy] = [commands[i + 3]!, commands[i + 4]!, commands[i + 5]!, commands[i + 6]!, commands[i + 7]!]
      const dx = dxdy & 0xffff
      const dy = dxdy >>> 16
      for (let row = 0; row < h; row += 1) {
        const at = 4 * ((y + row) * from.width + x)
        to.data.set(from.data.subarray(at, at + 4 * w), 4 * ((dy + row) * to.width + dx))
      }
      written.add(to)
      continue
    }
    if (frame === null) {
      throw new Error(`command ${i / COMMAND_WORDS}: a Draw or Mesh outside a pass`)
    }
    if (op === Op.Mesh) {
      drawMesh(frame, mesh, meshFloats, commands[i + 1]!, commands[i + 2]!)
      continue
    }

    const first = commands[i + 1]!
    const slot = commands[i + 3]!
    const filter = commands[i + 4]!
    const maskWord = commands[i + 5]!
    const mode = commands[i + 6]!
    const backdropWord = commands[i + 7]!
    const chain = slot === NO_SLOT ? [blank] : slot >= LAYER_SLOT ? [frameOf(slot)] : textures[slot] ?? null
    // The GPU side skips the Draws of a texture whose upload failed.
    if (chain === null) {
      continue
    }
    const maskTexture = maskWord === NO_SLOT ? blank : frameOf(maskWord)
    const backdrop = backdropWord === NO_SLOT ? blank : frameOf(backdropWord)
    const linear = (filter & Filter.Linear) !== 0
    const repeat = (filter & Filter.Repeat) !== 0
    const { width: fw, height: fh, data: dst } = frame
    for (let at = first; at < first + commands[i + 2]!; at += 1) {
      const x0 = instances[6 * at]! & 0xffff
      const y0 = instances[6 * at]! >>> 16
      const stripWidth = instances[6 * at + 1]! & 0xffff
      const dense = instances[6 * at + 1]! >>> 16
      const column = instances[6 * at + 2]!
      const payload = instances[6 * at + 3]!
      const paint = instances[6 * at + 4]!
      const comp = instances[6 * at + 5]!
      const type = paint >>> PAINT_TYPE_SHIFT
      const texel = 4 * (paint & PAINT_TEXEL_MASK)
      // The shader's textureSampleLevel clamps the level to the chain.
      const level = type === PaintType.Image || type === PaintType.Mask ? chain[Math.min(floats[texel + 7]!, chain.length - 1)]! : null
      let gradient: GradientParams | null = null
      let stops: GradientStop[] = []
      if (type === PaintType.LinearGradient || type === PaintType.RadialGradient) {
        gradient = { radial: type === PaintType.RadialGradient,
          m: [floats[texel]!, floats[texel + 1]!, floats[texel + 2]!, floats[texel + 3]!, floats[texel + 4]!, floats[texel + 5]!],
          kind: paints[texel + 8]!, param: floats[texel + 9]!, scale: floats[texel + 10]!, bias: floats[texel + 11]! }
        stops = stopsAt.get(texel) ?? []
        if (!stopsAt.has(texel)) {
          const at0 = 4 * paints[texel + 7]!
          for (let s = 0; s < paints[texel + 12]!; s += 1) {
            stops.push({ t: floats[at0 + 2 * s]!, rgba: paints[at0 + 2 * s + 1]! })
          }
          stopsAt.set(texel, stops)
        }
      }
      // The comp pair: [kind | oob << 8 | mode << 16, BC, origin x, origin y], [scale, transfer + 1, mask table + 1, 0].
      const c = 4 * (comp - 1)
      const kind = comp === 0 ? 0 : paints[c]! & 0xff
      const transferTable = comp === 0 ? 0 : paints[c + 5]!
      const blendMode = comp === 0 ? 0 : (paints[c]! >>> 16) & 0xff
      for (let row = 0; row < 4; row += 1) {
        const py = y0 + row
        if (py >= fh) {
          break
        }
        for (let col = 0; col < stripWidth; col += 1) {
          const px = x0 + col
          if (px >= fw) {
            break
          }
          let coverage = column + dense !== 0 ? alphas[4 * (column + col) + row]! / 255 : 1
          // The paint at the pixel centre, premultiplied, and its shape: its own alpha before its opacity.
          const cx = px + 0.5
          const cy = py + 0.5
          let shape = 0
          if (type === PaintType.Solid) {
            for (let k = 0; k < 4; k += 1) {
              color[k] = ((payload >>> (8 * k)) & 0xff) / 255
            }
            shape = color[3]! > 0 ? 1 : 0
          } else if (gradient !== null) {
            const gx = gradient.m[0] * cx + gradient.m[2] * cy + gradient.m[4]
            const gy = gradient.m[1] * cx + gradient.m[3] * cy + gradient.m[5]
            const [t, valid] = gradient.radial ? radialT(gradient, gx, gy) : [gx + 0.00001, true]
            const premultiplied = stopColour(stops, t)
            const opacity = (paints[texel + 6]! & 0xff) / 255
            for (let k = 0; k < 4; k += 1) {
              color[k] = valid ? opacity * premultiplied[k]! : 0
            }
            shape = valid ? premultiplied[3] : 0
          } else if (level !== null) {
            // The UV map at the pixel centre, from the f32 values the shader reads.
            const u = floats[texel]! * cx + floats[texel + 2]! * cy + floats[texel + 4]!
            const v = floats[texel + 1]! * cx + floats[texel + 3]! * cy + floats[texel + 5]!
            const z = paints[texel + 6]!
            for (let k = 0; k < 4; k += 1) {
              // A mask needs only the texel's alpha.
              const from = type === PaintType.Mask ? 3 : k
              const value = linear
                ? bilinear(level, u * level.width - 0.5, v * level.height - 0.5, from, repeat)
                : fetch(level, Math.floor(u * level.width), Math.floor(v * level.height), from, repeat)
              color[k] = type === PaintType.Mask ? (((z >>> (8 * k)) & 0xff) / 255) * (value / 255) : ((z & 0xff) / 255) * (value / 255)
              if (k === 3) {
                shape = value / 255
              }
            }
          } else {
            continue
          }
          if (comp !== 0) {
            // pdf.js endGroup: a gray group is made gray first (build/pdf.mjs 11744), then mapped (11764).
            if ((kind & Comp.GrayPaint) !== 0) {
              color[0] = color[1] = color[2] = LUMA_709[0] * color[0]! + LUMA_709[1] * color[1]! + LUMA_709[2] * color[2]!
            }
            if (transferTable !== 0 && color[3]! > 0) {
              const a = color[3]!
              for (let k = 0; k < 3; k += 1) {
                const index = roundEven(Math.min(Math.max(color[k]! / a, 0), 1) * 255)
                color[k] = (((paints[4 * (transferTable - 1) + index]! >>> (8 * k)) & 0xff) / 255) * a
              }
            }
            if ((kind & (Comp.AlphaMask | Comp.LuminosityMask)) !== 0) {
              const qx = Math.floor((cx - floats[c + 2]!) * floats[c + 4]!)
              const qy = Math.floor((cy - floats[c + 3]!) * floats[c + 4]!)
              let value: number
              if (qx < 0 || qy < 0 || qx >= maskTexture.width || qy >= maskTexture.height) {
                // Outside the mask's layer: the worker's value for its backdrop, already through the table.
                value = (paints[c]! >>> 8) & 0xff
              } else {
                const q = 4 * (qy * maskTexture.width + qx)
                const m = [0, 1, 2, 3].map((k) => maskTexture.data[q + k]! / 255)
                if ((kind & Comp.GrayMask) !== 0) {
                  m[0] = m[1] = m[2] = LUMA_709[0] * m[0]! + LUMA_709[1] * m[1]! + LUMA_709[2] * m[2]!
                }
                if ((kind & Comp.LuminosityMask) !== 0) {
                  // pdf.js build/pdf.mjs 10474-10480: the 8-bit composite over BC, then (0.3 r + 0.59 g + 0.11 b + 0.5) | 0.
                  const bc = paints[c + 1]!
                  const c8 = [0, 1, 2].map((k) => roundEven(255 * (m[k]! + (1 - m[3]!) * (((bc >>> (8 * k)) & 0xff) / 255))))
                  value = Math.floor(0.3 * c8[0]! + 0.59 * c8[1]! + 0.11 * c8[2]! + 0.5)
                } else {
                  value = roundEven(255 * m[3]!)
                }
                if (paints[c + 6] !== 0) {
                  // A soft mask's one map is the scene's R map (scene/scene.ts transfer); A is the identity.
                  value = paints[4 * (paints[c + 6]! - 1) + value]! & 0xff
                }
              }
              coverage *= value / 255
            }
          }
          shape *= coverage
          const d = 4 * (py * fw + px)
          if (mode === Mode.SourceOver) {
            const keep = 1 - coverage * color[3]!
            for (let k = 0; k < 4; k += 1) {
              dst[d + k] = Math.floor(255 * (coverage * color[k]! + (dst[d + k]! / 255) * keep) + 0.5)
            }
          } else if (mode === Mode.Erase) {
            for (let k = 0; k < 4; k += 1) {
              dst[d + k] = Math.floor(255 * ((dst[d + k]! / 255) * (1 - shape)) + 0.5)
            }
          } else {
            // textureLoad at the fragment's own pixel; out of the layer it reads 0.
            const inside = px < backdrop.width && py < backdrop.height
            const b = [0, 1, 2, 3].map((k) => inside ? backdrop.data[4 * (py * backdrop.width + px) + k]! / 255 : 0)
            if (mode === Mode.Restore) {
              const keep = 1 - dst[d + 3]! / 255
              for (let k = 0; k < 4; k += 1) {
                dst[d + k] = Math.floor(255 * (dst[d + k]! / 255 + shape * b[k]! * keep) + 0.5)
              }
            } else if (coverage !== 0) {
              // No blend state: the backdrop under this pixel, blended, mixed by the coverage (Vello blend.wesl 117-130);
              // a pixel with no coverage is discarded.
              const blended = blendMixCompose(b, color, blendMode)
              for (let k = 0; k < 4; k += 1) {
                dst[d + k] = Math.floor(255 * (b[k]! * (1 - coverage) + blended[k]! * coverage) + 0.5)
              }
            }
          }
        }
      }
    }
  }
  // The target is opaque, so its premultiplied bytes are its straight ones.
  return new Uint8Array(frames[count]!.data.buffer)
}

/** A deterministic premultiplied pattern standing in for an image's pixels (the fixtures store sizes only). */
export function patternTexture(width: number, height: number, seed: number): Texture {
  const data = new Uint8Array(4 * width * height)
  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      // Opaque, half and clear texels, so that premultiplying, opacity and masks all show in the pixels.
      const alpha = [255, 128, 255, 0, 255, 200][(x + 2 * y + seed) % 6]!
      const at = 4 * (y * width + x)
      data[at] = div255(((x * 37 + seed * 11) & 0xff) * alpha)
      data[at + 1] = div255(((y * 53 + seed * 7) & 0xff) * alpha)
      data[at + 2] = div255(((((x ^ y) * 29) + seed * 3) & 0xff) * alpha)
      data[at + 3] = alpha
    }
  }
  return { width, height, data }
}
