/**
 * Glyphs with no outline (docs/pdf-viewer.md § The WebGPU renderer, *Text*): the CSS font and the placement the
 * raster worker's painter draws one with, the box it reads back, that coverage as strips, and the stand-in painter
 * the tests and the hash script draw with.
 *
 * Ported from pdf.js 6.5.438 (build/pdf.mjs 9575-9576, 11099-11110, 11303-11306, 11348-11386: `setFont`'s CSS string
 * and canvas font size, the Tf size clamped to 16-100 px, and `showText`'s scale by fontSizeScale, rotated-glyph
 * centring and remeasuring), Apache-2.0, Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: the placement is a matrix for a canvas the worker reads back, not drawn on the page's canvas.
 */
import { apply, invert, multiply, type Mat6 } from '../scene/matrix.ts'
import type { StripRun } from './clip.ts'
import type { GlyphMetrics, GlyphPainter } from './protocol.ts'
import { SENTINEL_X, type Strips } from './strips.ts'

/** pdf.js MIN_FONT_SIZE and MAX_FONT_SIZE (B setFont, 11108), the canvas font sizes it draws text at. */
export const MIN_FONT_PX = 16
export const MAX_FONT_PX = 100

/** pdf.js's CSS font string with its size: `${size}px` after the string's second token (B 11110). */
export function fontString(css: string, size: number): string {
  // The style and the weight are single tokens; the family list after them may hold spaces.
  const at = css.indexOf(' ', css.indexOf(' ') + 1)
  return `${css.slice(0, at)} ${size}px${css.slice(at)}`
}

export interface MissingPlacement { matrix: Mat6; size: number; metrics: GlyphMetrics }

/**
 * Where the painter draws a glyph that has no outline. `u` maps the glyph's em space (y up, the origin at the
 * glyph's origin) to target px; `fontSize` is the row's `obj.fontSize`, `glyphWidth` the scene's `glyphs.width` and
 * `fm0` the font matrix's a. Measures once, always, at the returned size.
 */
export function missingPlacement(u: Readonly<Mat6>, fontSize: number, glyphWidth: number, fm0: number, rotated: boolean,
  remeasure: boolean, painter: GlyphPainter, text: string, css: string): MissingPlacement {
  // Em, y down: canvas text space at 1 px per em.
  let d = multiply(u, [1, 0, 0, -1, 0, 0])
  // setFont's browserFontSize (B 11108): the canvas font is at the Tf size held to 16-100 px, whatever the device em.
  // Dividing d by it below is showText's scale(fontSizeScale) (B 11303-11306).
  const size = Math.min(Math.max(fontSize, MIN_FONT_PX), MAX_FONT_PX)
  const metrics = painter.measure(text, css, size)
  if (rotated) {
    // B 11355-11365 with fontSizeScale folded away: rotate(π/2) about the origin, centred on the vertical
    // advance, 880 and 1000 being pdf.js's DEFAULT_VERTICAL_ORIGIN_Y and DEFAULT_VERTICAL_ADVANCE.
    const half = glyphWidth * fm0 / 2
    d = multiply(d, [0, 1, -1, 0, half - (metrics.ascent - metrics.descent) / (2 * size), -(880 - 1000 / 2) * fm0 - half])
  }
  if ((remeasure || rotated) && glyphWidth > 0) {
    // B 11370-11386: the glyph's own width in thousandths of an em against the system font's.
    const measured = metrics.width * 1000 / size
    if (glyphWidth < measured && painter.aa) {
      d = multiply(d, [glyphWidth / measured, 0, 0, 1, 0, 0])
    } else if (glyphWidth !== measured) {
      d = multiply(d, [1, 0, 0, 1, (glyphWidth - measured) / 2000, 0])
    }
  }
  return { matrix: [d[0] / size, d[1] / size, d[2] / size, d[3] / size, d[4], d[5]], size, metrics }
}

/** The whole px [x, y, w, h] that holds the measured ink under `m`, grown by `pad` px and cut to the target; null when it misses it. */
export function inkBox(metrics: GlyphMetrics, m: Readonly<Mat6>, pad: number, width: number, height: number):
  [number, number, number, number] | null {
  // measureText's bounding box distances are positive away from the origin: left and up are negative here.
  const corners = [
    apply(m, -metrics.left, -metrics.ascent), apply(m, metrics.right, -metrics.ascent),
    apply(m, -metrics.left, metrics.descent), apply(m, metrics.right, metrics.descent),
  ]
  const x0 = Math.max(0, Math.floor(Math.min(...corners.map(([x]) => x)) - pad))
  const y0 = Math.max(0, Math.floor(Math.min(...corners.map(([, y]) => y)) - pad))
  const x1 = Math.min(width, Math.ceil(Math.max(...corners.map(([x]) => x)) + pad))
  const y1 = Math.min(height, Math.ceil(Math.max(...corners.map(([, y]) => y)) + pad))
  // Written so that a NaN corner misses too.
  if (!(x0 < x1 && y0 < y1)) {
    return null
  }
  return [x0, y0, x1 - x0, y1 - y0]
}

/**
 * Coverage bytes (w·h, row-major) at `box` as strips of whole 4×4 tiles, appended to `out`: one strip per tile row,
 * from its first to its last tile column holding coverage, and then one sentinel at the last strip's y, as
 * renderStrips ends its output. Null when no byte is non-zero.
 */
export function coverageStrips(alpha: Uint8Array, box: readonly [number, number, number, number], width: number,
  height: number, out: Strips): StripRun | null {
  const [bx, by, w, h] = box
  const start = out.count
  const tx0 = Math.max(0, Math.floor(bx / 4))
  const tx1 = Math.min(Math.ceil(width / 4), Math.ceil((bx + w) / 4))
  const ty0 = Math.max(0, Math.floor(by / 4))
  const ty1 = Math.min(Math.ceil(height / 4), Math.ceil((by + h) / 4))
  let lastY = -1
  for (let ty = ty0; ty < ty1; ty++) {
    let first = -1
    let last = -1
    for (let tx = tx0; tx < tx1; tx++) {
      for (let k = 0; k < 16 && first !== tx; k++) {
        const px = 4 * tx + (k >> 2) - bx
        const py = 4 * ty + (k & 3) - by
        if (px >= 0 && px < w && py >= 0 && py < h && alpha[py * w + px]! !== 0) {
          if (first < 0) first = tx
          last = tx
          break
        }
      }
    }
    if (first < 0) continue
    // Reserved before `out.alphas` is read: the reservation may replace it with a larger copy.
    const at = out.reserveAlphas(16 * (last - first + 1))
    const a = out.alphas
    for (let tx = first; tx <= last; tx++) {
      // Column-major within a tile, as the strips store their coverage (strips.ts `Strips`).
      for (let col = 0; col < 4; col++) {
        for (let row = 0; row < 4; row++) {
          const px = 4 * tx + col - bx
          const py = 4 * ty + row - by
          a[at + 16 * (tx - first) + 4 * col + row] = px >= 0 && px < w && py >= 0 && py < h ? alpha[py * w + px]! : 0
        }
      }
    }
    out.push(4 * first, 4 * ty, at, false)
    lastY = 4 * ty
  }
  if (lastY < 0) {
    return null
  }
  // Its alpha index closes the last strip's width, and intersectStrips takes its row as the run's last.
  out.push(SENTINEL_X, lastY, out.alphaCount, false)
  return { store: out, start, end: out.count }
}

/** The tests' and the hash script's painter. Its metrics: width 0.6·size per code point, ascent 0.7·size, descent 0.2·size, left 0, right = width. It draws 255 at each px centre inside that box under `m`, and ignores the font and the stroke. aa is true. */
export const boxPainter: GlyphPainter = {
  aa: true,
  measure(text, _css, size) {
    const width = 0.6 * size * [...text].length
    return { width, left: 0, right: width, ascent: 0.7 * size, descent: 0.2 * size }
  },
  draw(text, css, size, m, box) {
    const [bx, by, w, h] = box
    const out = new Uint8Array(w * h)
    const back = invert(m)
    if (back === null) {
      return out
    }
    const { left, right, ascent, descent } = this.measure(text, css, size)
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const [p, q] = apply(back, bx + x + 0.5, by + y + 0.5)
        if (p >= -left && p < right && q >= -ascent && q < descent) out[y * w + x] = 255
      }
    }
    return out
  },
}
