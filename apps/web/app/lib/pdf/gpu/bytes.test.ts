import { describe, expect, it } from 'vitest'
import { premultiplyRgba, readbackLayout, textureBytes, unpadRows } from './bytes'

describe('the read-back layout', () => {
  it('pads each row to a multiple of 256 bytes', () => {
    expect(readbackLayout(879, 1)).toEqual({ bytesPerRow: 3584, size: 3584 })
    expect(readbackLayout(1243, 1)).toEqual({ bytesPerRow: 5120, size: 5120 })
    expect(readbackLayout(64, 1)).toEqual({ bytesPerRow: 256, size: 256 })
    expect(readbackLayout(879, 1137).size).toBe(3584 * 1137)
  })
})

describe('unpadding the rows', () => {
  it('keeps every row whole, first and last byte included, and drops the padding', () => {
    const width = 3
    const height = 4
    const { bytesPerRow, size } = readbackLayout(width, height)
    const mapped = new Uint8Array(size).fill(0xee)
    for (let y = 0; y < height; y++) {
      for (let i = 0; i < 4 * width; i++) {
        mapped[y * bytesPerRow + i] = (y * 16 + i) & 0xff
      }
    }
    const pixels = unpadRows(mapped, width, height, bytesPerRow)
    expect(pixels).toBeInstanceOf(Uint8ClampedArray)
    expect(pixels.length).toBe(4 * width * height)
    for (let y = 0; y < height; y++) {
      expect(pixels[y * 4 * width]).toBe(y * 16)
      expect(pixels[(y + 1) * 4 * width - 1]).toBe(y * 16 + 4 * width - 1)
    }
    expect(pixels.includes(0xee)).toBe(false)
  })

  it('copies the rows in one piece when they need no padding', () => {
    const { bytesPerRow, size } = readbackLayout(64, 3)
    expect(bytesPerRow).toBe(256)
    const mapped = Uint8Array.from({ length: size }, (_, i) => (i * 7) & 0xff)
    expect(Array.from(unpadRows(mapped, 64, 3, bytesPerRow))).toEqual(Array.from(mapped))
  })
})

describe('premultiplying', () => {
  it('rounds each colour by its alpha and keeps the alpha', () => {
    expect(Array.from(premultiplyRgba(Uint8ClampedArray.of(0, 255, 0, 128)))).toEqual([0, 128, 0, 128])
    expect(Array.from(premultiplyRgba(Uint8Array.of(200, 100, 50, 255, 9, 9, 9, 0)))).toEqual([200, 100, 50, 255, 0, 0, 0, 0])
  })

  it('makes a new array', () => {
    const data = Uint8Array.of(10, 20, 30, 40)
    expect(premultiplyRgba(data)).not.toBe(data)
    expect(Array.from(data)).toEqual([10, 20, 30, 40])
  })
})

describe('texture bytes', () => {
  it('sums every mip level', () => {
    expect(textureBytes(4, 4, 3)).toBe((16 + 4 + 1) * 4)
    expect(textureBytes(8, 2, 4)).toBe((16 + 4 + 2 + 1) * 4)
  })
})
