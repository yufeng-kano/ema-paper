/**
 * The byte arithmetic of the GPU side (docs/pdf-viewer.md § Stage 4: the WebGPU core): the read-back layout
 * of a base, premultiplying an inline image, and what textures and canvases hold. Pure: no WebGPU global.
 */
import { div255 } from '../raster/encode'

/** A WebGPU canvas holds three surfaces of 4 bytes per pixel (docs/pdf-viewer.md § Safari). */
export const CANVAS_BYTES_PER_PIXEL = 12

/** copyTextureToBuffer's layout for an rgba8 width x height: bytesPerRow = ceil(4w / 256) * 256. */
export function readbackLayout(width: number, height: number): { bytesPerRow: number; size: number } {
  const bytesPerRow = Math.ceil((4 * width) / 256) * 256
  return { bytesPerRow, size: bytesPerRow * height }
}

/** The mapped rows without their padding, as ImageData wants them; one copy when 4w is a multiple of 256. */
export function unpadRows(mapped: Uint8Array, width: number, height: number,
  bytesPerRow: number): Uint8ClampedArray<ArrayBuffer> {
  const rowBytes = 4 * width
  const pixels = new Uint8ClampedArray(rowBytes * height)
  if (bytesPerRow === rowBytes) {
    pixels.set(mapped.subarray(0, rowBytes * height))
    return pixels
  }
  for (let y = 0; y < height; y++) {
    pixels.set(mapped.subarray(y * bytesPerRow, y * bytesPerRow + rowBytes), y * rowBytes)
  }
  return pixels
}

/** Straight to premultiplied: c' = div255(c * a); a new array. */
export function premultiplyRgba(data: Uint8Array | Uint8ClampedArray): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(data.length)
  for (let i = 0; i < data.length; i += 4) {
    const alpha = data[i + 3]!
    out[i] = div255(data[i]! * alpha)
    out[i + 1] = div255(data[i + 1]! * alpha)
    out[i + 2] = div255(data[i + 2]! * alpha)
    out[i + 3] = alpha
  }
  return out
}

/** Bytes of an rgba8 texture with `levels` mip levels. */
export function textureBytes(width: number, height: number, levels: number): number {
  let bytes = 0
  for (let level = 0; level < levels; level++) {
    bytes += Math.max(1, width >> level) * Math.max(1, height >> level) * 4
  }
  return bytes
}
