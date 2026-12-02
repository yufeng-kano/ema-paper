/**
 * The WebGPU renderer's raster worker (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Stage 5: text, § Threads):
 * it keeps each page's scene by reading and the document's glyph outlines, draws the text that has no outline on
 * its own OffscreenCanvas, and turns a region job into the draw list the GPU side draws, one job at a time, in the
 * order the messages came.
 *
 * Its text painter ports pdf.js 6.5.438 `isFontSubpixelAAEnabled` (build/pdf.mjs 11223-11238), Apache-2.0,
 * Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 *
 * Static imports only: the build emits a worker as one script, and an `import()` inside it would fail the
 * build. The app's type check has the DOM library, not the worker one, so the worker's globals are reached
 * through the names both share: `addEventListener`, `postMessage`, `OffscreenCanvas`.
 */
import { DESKTOP_CANVAS_CAP } from './budget'
import { GlyphStore, glyphSlots } from './raster/glyphs'
import { fontString } from './raster/missing'
import { isRasterRequest, replyTransfer, type GlyphPainter, type RasterReply } from './raster/protocol'
import { runRegion, type RegionReading } from './raster/region'

/** StrokeParams' cap and join codes, as the canvas names them. */
const CAPS = ['butt', 'round', 'square'] as const
const JOINS = ['miter', 'round', 'bevel'] as const

/**
 * The text canvas is kept up to this many px a side, growing within it. A page of 10 pt Helvetica the PDF does not
 * embed asks for boxes of at most 114 x 130 px at 500 % and device pixel ratio 2. A larger box is drawn on the canvas
 * resized to it, and the canvas is set back after, so one wide box and one tall one never leave both.
 */
const KEPT_SIDE = 512

/** The one canvas the worker draws text on; a throw here stops the worker, and the renderer goes to Canvas 2D. */
function canvasPainter(): GlyphPainter {
  const probe = new OffscreenCanvas(10, 10).getContext('2d', { willReadFrequently: true })
  const canvas = new OffscreenCanvas(64, 64)
  const ctx = canvas.getContext('2d', { willReadFrequently: true })
  if (!probe || !ctx) {
    throw new Error('raster worker: no 2D context')
  }
  // pdf.js's probe: a glyph drawn under a fractional scale has partial alphas only where text is antialiased.
  probe.scale(1.5, 1)
  probe.fillText('I', 0, 10)
  const probed = probe.getImageData(0, 0, 10, 10).data
  let aa = false
  for (let at = 3; at < probed.length; at += 4) {
    if (probed[at]! > 0 && probed[at]! < 255) {
      aa = true
      break
    }
  }
  let coverage = new Uint8Array(canvas.width * canvas.height)
  return {
    aa,
    measure(text, css, size) {
      ctx.font = fontString(css, size)
      const metrics = ctx.measureText(text)
      return {
        width: metrics.width, left: metrics.actualBoundingBoxLeft, right: metrics.actualBoundingBoxRight,
        ascent: metrics.actualBoundingBoxAscent, descent: metrics.actualBoundingBoxDescent,
      }
    },
    draw(text, css, size, m, box, stroke) {
      const [x, y, w, h] = box
      // A canvas past this many px draws nothing on iOS Safari: the glyph is not drawn.
      if (w * h > DESKTOP_CANVAS_CAP) {
        return new Uint8Array(w * h)
      }
      // A resize reallocates the canvas and resets its state, which every call sets anew below.
      const large = w > KEPT_SIDE || h > KEPT_SIDE
      const keptWidth = canvas.width
      const keptHeight = canvas.height
      if (large) {
        canvas.width = w
        canvas.height = h
      } else {
        if (canvas.width < w) canvas.width = w
        if (canvas.height < h) canvas.height = h
      }
      ctx.setTransform(1, 0, 0, 1, 0, 0)
      ctx.clearRect(0, 0, w, h)
      ctx.setTransform(m[0], m[1], m[2], m[3], m[4] - x, m[5] - y)
      ctx.font = fontString(css, size)
      if (stroke === null) {
        ctx.fillStyle = '#000'
        ctx.fillText(text, 0, 0)
      } else {
        // A canvas keeps its previous value where it refuses one: a width of 0 or not finite, a miter limit of 0 or
        // less, a dash with a negative entry. pdf.js's canvas does the same, but its save and restore give each run
        // its own previous value; this one context serves every run, so the defaults come first and a refused value
        // leaves them, an invalid dash undashed, as strokeToFill draws it.
        ctx.lineWidth = 1
        ctx.miterLimit = 10
        ctx.setLineDash([])
        ctx.lineDashOffset = 0
        ctx.lineWidth = stroke.width
        ctx.lineCap = CAPS[stroke.cap]
        ctx.lineJoin = JOINS[stroke.join]
        ctx.miterLimit = stroke.miter
        ctx.setLineDash([...stroke.dash])
        ctx.lineDashOffset = stroke.phase
        ctx.strokeStyle = '#000'
        ctx.strokeText(text, 0, 0)
      }
      const pixels = ctx.getImageData(0, 0, w, h).data
      // Kept like the canvas: a large box's coverage is its own.
      let alpha = coverage
      if (large) {
        alpha = new Uint8Array(w * h)
        canvas.width = keptWidth
        canvas.height = keptHeight
      } else if (coverage.length < w * h) {
        coverage = new Uint8Array(w * h)
        alpha = coverage
      }
      for (let k = 0; k < w * h; k++) {
        alpha[k] = pixels[4 * k + 3]!
      }
      return alpha.subarray(0, w * h)
    },
  }
}

let store = new GlyphStore()
const painter = canvasPainter()
const readings = new Map<number, RegionReading>()

function reply(message: RasterReply): void {
  postMessage(message, { transfer: replyTransfer(message) })
}

addEventListener('message', (event: MessageEvent<unknown>) => {
  const request = event.data
  if (!isRasterRequest(request)) {
    // A lost or malformed request would leave text undrawn without a trace; the renderer's error listener
    // switches the document to Canvas 2D instead.
    throw new Error('raster worker: a message that is not a raster request')
  }
  switch (request.type) {
    case 'glyphs':
      // A rejected request throws here too, with the same outcome.
      store.add(request.ids, request.offsets, request.paths)
      return
    case 'scene':
      // The scene's glyphs came in the `glyphs` request just before it, so the store holds them now.
      readings.set(request.reading, {
        scene: request.scene, ocVisible: request.ocVisible, inlineSizes: request.inlineSizes, slots: glyphSlots(request.scene, store),
      })
      return
    case 'drop':
      readings.delete(request.reading)
      return
    case 'forget':
      // A scene's slots are the old store's, so the scenes go with it.
      readings.clear()
      store = new GlyphStore()
      return
    case 'region': {
      const { width, height, transform, dpr } = request
      let message: RasterReply
      try {
        // A job comes before its reading's drop or not at all: the viewer cancels a page's job before it drops
        // the reading, and a job cancelled before it was posted is never posted. So the reading is here.
        const reading = readings.get(request.reading)!
        message = { type: 'drawn', job: request.job, ...runRegion(reading, store, painter, { width, height, transform, dpr }) }
      } catch (error) {
        // The errors are the rasteriser's own invariant checks, which carry no PDF text.
        message = { type: 'failed', job: request.job, message: String(error) }
      }
      reply(message)
    }
  }
})
