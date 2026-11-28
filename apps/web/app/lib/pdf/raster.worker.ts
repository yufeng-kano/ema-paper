/**
 * The WebGPU renderer's raster worker (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Threads): it keeps
 * each page's scene by reading and turns a region job into the draw list the GPU side draws, one job at a
 * time, in the order the messages came.
 *
 * Static imports only: the build emits a worker as one script, and an `import()` inside it would fail the
 * build. The app's type check has the DOM library, not the worker one, so the worker's globals are reached
 * through the names both share: `addEventListener`, `postMessage`.
 */
import { isRasterRequest, replyTransfer, type RasterReply } from './raster/protocol'
import { runRegion } from './raster/region'
import { REPORT_PREFIX } from './renderer'
import type { PageScene } from './scene/scene'

const readings = new Map<number, { scene: PageScene; ocVisible: Uint8Array; inlineSizes: Uint32Array }>()
let warned = false

function reply(message: RasterReply): void {
  postMessage(message, { transfer: replyTransfer(message) })
}

addEventListener('message', (event: MessageEvent<unknown>) => {
  const request = event.data
  if (!isRasterRequest(request)) {
    if (!warned) {
      warned = true
      console.warn(`${REPORT_PREFIX} raster worker: ignored a message that is not a raster request`)
    }
    return
  }
  switch (request.type) {
    case 'scene':
      readings.set(request.reading, { scene: request.scene, ocVisible: request.ocVisible, inlineSizes: request.inlineSizes })
      return
    case 'drop':
      readings.delete(request.reading)
      return
    case 'region': {
      const { width, height, transform, dpr } = request
      let message: RasterReply
      try {
        // A job comes before its reading's drop or not at all: the viewer cancels a page's job before it drops
        // the reading, and a job cancelled before it was posted is never posted. So the reading is here.
        const { scene, ocVisible, inlineSizes } = readings.get(request.reading)!
        message = { type: 'drawn', job: request.job, ...runRegion(scene, ocVisible, inlineSizes, { width, height, transform, dpr }) }
      } catch (error) {
        // The errors are the rasteriser's own invariant checks, which carry no PDF text.
        message = { type: 'failed', job: request.job, message: String(error) }
      }
      reply(message)
    }
  }
})
