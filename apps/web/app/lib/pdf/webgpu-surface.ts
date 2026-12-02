/// <reference types="@webgpu/types" />

/**
 * One page drawn by WebGPU (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Canvases): its reading (the
 * operator list, the scene and its new glyph outlines posted to the raster worker, the image uploads), its base
 * 2D canvas read back from the GPU, and on a capped page its sharp WebGPU canvas over the visible part once the
 * pane settles.
 */

import type { PDFPageProxy } from 'pdfjs-dist'
import { backingSize, CANVAS_2D_BYTES_PER_PIXEL, WEBGPU_CANVAS_BYTES_PER_PIXEL, type CanvasLimits } from './budget'
import { newCanvas, zero } from './canvas-surface'
import { textureBytes } from './gpu/bytes'
import { createSharpCanvas, placeSharpCanvas, releaseSharpCanvas, type SharpCanvas } from './gpu/canvas'
import { drawBase, drawSharp, whenLayersIdle, type ImageTexture } from './gpu/frame'
import { uploadImages, type UploadSource } from './gpu/uploads'
import { eventLine, jobLine, notDrawnLine, readLine, type JobFigures, type ReadFigures } from './gpu-report'
import type { Size } from './layout'
import type { DrawOutcome, DrawView, PageSurface, SurfaceOptions } from './page-view'
import { pdfFailure } from './pdfjs'
import type { RasterReply } from './raster/protocol'
import { sceneBytes } from './scene/scene'
import { messageChannelClock, runSliced } from './scene/slice'
import { adaptPage } from './scene/adapter'
import { documentStamp, readOcVisibility, readPageInput } from './scene-input'
import {
  baseTransform,
  basePixels,
  keepsBase,
  pageShare,
  sharpCap,
  sharpDrawn,
  sharpRegion,
  sharpStyle,
  sharpTransform,
  shouldRedrawSharp,
  type SharpDrawn,
} from './sharp'
import type { SurfaceHost } from './webgpu-renderer'

type DrawnReply = Extract<RasterReply, { type: 'drawn' }>

/** A page read once: what the main thread keeps of its scene, which lives on in the worker. */
interface Reading {
  id: number
  view: Size
  notes: Uint8Array
  /** Resolves once the queue has run every upload. */
  textures: Promise<(ImageTexture | null)[]>
  /** The textures once uploaded, freed with the reading. */
  held: (ImageTexture | null)[] | null
  figures: ReadFigures
  /** The read line is printed with the reading's first drawn job. */
  reported: boolean
}

export class WebGpuSurface implements PageSurface {
  readonly #host: SurfaceHost
  readonly #options: SurfaceOptions
  readonly #el: HTMLElement
  readonly #page: PDFPageProxy
  readonly #limits: CanvasLimits
  /** Bumped by `cancel`, `release`, `destroy` and `lose`, so a draw that resumes late knows. */
  #generation = 0
  /** The current reading's, from its first await on; aborting it stops the reading and its uploads. */
  #abort: AbortController | null = null
  #reading: Reading | null = null
  #job: { cancel(): void } | null = null
  #base: HTMLCanvasElement | null = null
  #drawnBase: { width: number; height: number; capped: boolean } | null = null
  #sharp: SharpCanvas | null = null
  #drawnSharp: SharpDrawn | null = null
  /** The rect of the reading's last sharp job that failed, not asked for again while it would still serve the view. */
  #failedSharp: SharpDrawn | null = null
  /**
   * From asking pdf.js for the page until a reading has had it whole. pdf.js runs a cleanup asked
   * for meanwhile as the operator list lands, emptying `page.objs` under a later reading that
   * shares the list, so `release` leaves the cleanup to that reading.
   */
  #inputPending = false
  /** What the last reading's image textures weighed, or the viewer's figure for the page: the next reading uploads the same images. */
  #imageBytes: number
  #painted = false
  #destroyed = false

  constructor(host: SurfaceHost, options: SurfaceOptions) {
    this.#host = host
    this.#options = options
    this.#el = options.host
    this.#page = options.page
    this.#limits = options.limits
    this.#imageBytes = options.imageBytes
    // Another renderer's base stays on screen until this surface's first base replaces it.
    if (options.base) {
      this.#base = options.base
      this.#painted = true
    }
  }

  get painted(): boolean {
    return this.#painted
  }

  /**
   * The base's pixels, the sharp canvas's three surfaces and the image textures. A reading counts its images from
   * its start when an earlier one weighed them, so pages that read again are over the budget before they upload.
   */
  get bytes(): number {
    return (this.#base ? CANVAS_2D_BYTES_PER_PIXEL * this.#base.width * this.#base.height : 0)
      + (this.#sharp ? WEBGPU_CANVAS_BYTES_PER_PIXEL * this.#sharp.canvas.width * this.#sharp.canvas.height : 0)
      + (this.#reading ? this.#imageBytes : 0)
  }

  get imageBytes(): number {
    return this.#imageBytes
  }

  /** The base; a sharp canvas is a page in view's. */
  estimate(width: number, height: number, dpr: number): number {
    const backing = backingSize(width, height, dpr, basePixels(this.#limits), Math.min(this.#limits.maxDim, this.#host.gpu.maxDim))
    return CANVAS_2D_BYTES_PER_PIXEL * backing.width * backing.height
  }

  async draw(scale: number, dpr: number, view: DrawView): Promise<DrawOutcome> {
    if (this.#destroyed) {
      return 'cancelled'
    }
    if (this.#host.state !== 'ready') {
      return 'unchanged'
    }
    const box = { width: this.#el.clientWidth, height: this.#el.clientHeight }
    const generation = this.#generation
    const reading = this.#reading ?? (await this.#read(generation))
    if (!reading || generation !== this.#generation) {
      return 'cancelled'
    }
    let outcome: DrawOutcome = 'unchanged'

    const maxDim = Math.min(this.#limits.maxDim, this.#host.gpu.maxDim)
    const backing = backingSize(box.width, box.height, dpr, basePixels(this.#limits), maxDim)
    if (!keepsBase(this.#drawnBase, backing)) {
      const job = this.#host.job({
        reading: reading.id,
        width: backing.width,
        height: backing.height,
        transform: baseTransform(backing, reading.view),
        dpr,
      })
      this.#job = job
      let reply: DrawnReply | null
      let textures: (ImageTexture | null)[]
      try {
        ;[reply, textures] = await Promise.all([job.reply, reading.textures])
      } catch (error) {
        if (generation !== this.#generation) {
          return 'cancelled'
        }
        this.#job = null
        this.#host.log(eventLine('job failed', `p${this.#page.pageNumber} base: ${error instanceof Error ? error.message : String(error)}`))
        throw pdfFailure(error)
      }
      if (generation !== this.#generation || !reply) {
        return 'cancelled'
      }
      this.#job = null
      const gpu = this.#host.gpu
      const list = reply.list
      const images = textures
      let started = 0
      let mainMs = 0
      const draw = (): Promise<ImageData | null> | null => {
        // Cancelled while it waited for the GPU.
        if (generation !== this.#generation) {
          return null
        }
        started = performance.now()
        const drawing = drawBase(gpu, list, images)
        mainMs = performance.now() - started
        return drawing
      }
      // One job with layers on the GPU at a time.
      const pixels = await (list.layers.length > 0 ? whenLayersIdle(gpu, draw) : draw())
      const gpuMs = performance.now() - started - mainMs
      // Null: the device was lost meanwhile, and the loss keeps what shows.
      if (generation !== this.#generation || !pixels) {
        return 'cancelled'
      }
      const readStarted = performance.now()
      const canvas = newCanvas()
      canvas.width = backing.width
      canvas.height = backing.height
      canvas.getContext('2d', { alpha: false })!.putImageData(pixels, 0, 0)
      if (this.#base) {
        this.#base.replaceWith(canvas)
        zero(this.#base)
      } else {
        this.#el.prepend(canvas)
      }
      this.#base = canvas
      this.#drawnBase = { width: backing.width, height: backing.height, capped: backing.capped }
      this.#painted = true
      outcome = 'drawn'
      this.#report(reading, reply, {
        kind: 'base', width: backing.width, height: backing.height, zoom: scale, worker: reply.stats, mainMs, gpuMs,
        readbackMs: performance.now() - readStarted, resized: false, heldBytes: this.#host.heldBytes(),
      })
    }
    if (!backing.capped) {
      this.#releaseSharp()
      return outcome
    }

    if (!view.settled) {
      return outcome
    }
    if (view.visible === null) {
      this.#releaseSharp()
      return outcome
    }
    if (!shouldRedrawSharp(this.#drawnSharp, view.visible, scale, dpr, box)) {
      return outcome
    }
    // The same job would fail again; a zoom, a dpr change or a scroll past its rect asks anew.
    if (this.#failedSharp && !shouldRedrawSharp(this.#failedSharp, view.visible, scale, dpr, box)) {
      return outcome
    }
    const share = pageShare(sharpCap(this.#limits.cap, window.screen, dpr), view.visible, this.#options.pane())
    const region = sharpRegion(view.visible, box, dpr, share, maxDim)
    if (!region) {
      return outcome
    }
    const job = this.#host.job({
      reading: reading.id,
      width: region.width,
      height: region.height,
      transform: sharpTransform(region, box, reading.view),
      dpr,
    })
    this.#job = job
    let reply: DrawnReply | null
    let textures: (ImageTexture | null)[]
    try {
      ;[reply, textures] = await Promise.all([job.reply, reading.textures])
    } catch (error) {
      if (generation !== this.#generation) {
        return 'cancelled'
      }
      // A failed sharp redraw keeps the base: the page is still there, only less sharp.
      this.#job = null
      this.#releaseSharp()
      this.#failedSharp = sharpDrawn(region, scale, dpr)
      this.#host.log(eventLine('job failed', `p${this.#page.pageNumber} sharp: ${error instanceof Error ? error.message : String(error)}`))
      return outcome
    }
    if (generation !== this.#generation || !reply) {
      return 'cancelled'
    }
    this.#job = null
    const gpu = this.#host.gpu
    const list = reply.list
    const images = textures
    let started = 0
    // From the check to the submit in one task, so the canvas is resized, moved and drawn in the same frame.
    const draw = (): { resized: boolean } | null => {
      // Cancelled while it waited for the GPU.
      if (generation !== this.#generation) {
        return null
      }
      started = performance.now()
      let sharp = this.#sharp
      if (!sharp) {
        sharp = createSharpCanvas(gpu)
        this.#sharp = sharp
        this.#base?.after(sharp.canvas)
      }
      const resized = placeSharpCanvas(sharp, region.width, region.height, sharpStyle(region, box))
      drawSharp(gpu, sharp.context, list, images)
      return { resized }
    }
    // One job with layers on the GPU at a time.
    const drew = list.layers.length > 0 ? await whenLayersIdle(gpu, draw) : draw()
    if (!drew) {
      return 'cancelled'
    }
    const { resized } = drew
    this.#drawnSharp = sharpDrawn(region, scale, dpr)
    const mainMs = performance.now() - started
    const drawn = reply
    void gpu.device.queue.onSubmittedWorkDone().then(() => {
      // Released, lost or closed while the GPU ran it: nothing more is said for this page.
      if (generation !== this.#generation) {
        return
      }
      this.#report(reading, drawn, {
        kind: 'sharp', width: region.width, height: region.height, zoom: scale, worker: drawn.stats, mainMs,
        gpuMs: performance.now() - started - mainMs, readbackMs: null, resized, heldBytes: this.#host.heldBytes(),
      })
    })
    return 'drawn'
  }

  cancel(): void {
    this.#generation++
    this.#job?.cancel()
    this.#job = null
    // A reading cut short cannot resume: its uploads stopped with it.
    if (!this.#reading?.held) {
      this.#forgetReading()
    }
  }

  release(): void {
    this.cancel()
    this.#forgetReading()
    zero(this.#base)
    this.#base = null
    this.#drawnBase = null
    this.#painted = false
    this.#releaseSharp()
    if (!this.#inputPending) {
      this.#page.cleanup()
    }
  }

  takeBase(): HTMLCanvasElement | null {
    const base = this.#base
    this.#base = null
    this.#drawnBase = null
    return base
  }

  destroy(): void {
    if (this.#destroyed) {
      return
    }
    this.release()
    this.#destroyed = true
    this.#host.forget(this)
  }

  /** The raster worker forgot its outlines and scenes: the reading goes, and what shows stays. */
  dropReading(): void {
    if (this.#reading) {
      this.cancel()
      this.#forgetReading()
    }
  }

  /** The device is gone: the base and what it was drawn for stay, everything of the device goes. */
  lose(): void {
    this.#generation++
    this.#job?.cancel()
    this.#job = null
    this.#releaseSharp()
    this.#forgetReading()
  }

  /** Reads the page once: its operator list, the scene in slices, the scene posted, the uploads started. Null when overtaken. */
  async #read(generation: number): Promise<Reading | null> {
    const { proxy, pdfjs } = this.#options.document
    const abort = new AbortController()
    this.#abort = abort
    let figures: ReadFigures
    let posted: { id: number; view: Size; notes: Uint8Array; sources: UploadSource[]; slots: number }
    const clock = messageChannelClock()
    try {
      const opListStarted = performance.now()
      // Left set when the read is cut short: what pdf.js is still sending belongs to the page's next reading.
      this.#inputPending = true
      const input = await readPageInput(this.#page, documentStamp(proxy.fingerprints[0] ?? '', pdfjs.version, 'webgpu'), abort.signal)
      this.#inputPending = false
      const opListMs = performance.now() - opListStarted
      if (generation !== this.#generation) {
        return null
      }
      const read = await runSliced(adaptPage(input), clock, abort.signal)
      if (!read || generation !== this.#generation) {
        return null
      }
      const { scene, side } = read
      const ocVisible = await readOcVisibility(proxy, scene.ocProps)
      if (generation !== this.#generation) {
        return null
      }
      const inlineSizes = new Uint32Array(2 * side.inline.length)
      side.inline.forEach((object, k) => {
        // pdf.js gives every inline image and mask its size.
        const { width, height } = object as { width: number; height: number }
        inlineSizes[2 * k] = width
        inlineSizes[2 * k + 1] = height
      })
      const sources: UploadSource[] = scene.images.map(({ id }, slot) => {
        // `scene-input` has already waited for every image, so `get` does not wait; one pdf.js dropped is missing.
        const objs = id.startsWith('g_') ? this.#page.commonObjs : this.#page.objs
        return { slot, object: objs.has(id) ? objs.get(id) : null }
      })
      side.inline.forEach((object, k) => sources.push({ slot: scene.images.length + k, object }))
      const id = this.#host.nextReading()
      const bytes = sceneBytes(scene)
      // In the same task as the scene and just before it, so the worker holds the scene's outlines when it reads it.
      const outlines = this.#host.postGlyphs(id, this.#page.commonObjs, input.read.glyphBoxes.keys())
      const cloneStarted = performance.now()
      this.#host.post({ type: 'scene', reading: id, scene, ocVisible, inlineSizes })
      figures = {
        opListMs, adaptMs: read.stats.totalMs, slices: read.stats.slices, longestSliceMs: read.stats.longestMs,
        sceneBytes: bytes, cloneMs: performance.now() - cloneStarted, images: sources.length,
        uploadMs: 0, longestUploadSliceMs: 0, missing: 0,
        outlines: outlines.outlines, outlineBytes: outlines.bytes, outlineMs: outlines.ms,
      }
      posted = { id, view: { width: scene.view.width, height: scene.view.height }, notes: scene.notes.reason, sources, slots: sources.length }
    } catch (error) {
      if (generation !== this.#generation) {
        return null
      }
      throw pdfFailure(error)
    }
    const textures = uploadImages(this.#host.gpu, posted.sources, posted.slots, clock, abort.signal).then((uploaded) => {
      if (generation !== this.#generation) {
        for (const image of uploaded.textures) {
          image?.texture.destroy()
        }
        return uploaded.textures
      }
      // Only now: pdf.js closes its bitmaps on cleanup, and the queue has run the copies from them.
      this.#page.cleanup()
      reading.held = uploaded.textures
      this.#imageBytes = 0
      for (const image of uploaded.textures) {
        this.#imageBytes += image ? textureBytes(image.width, image.height, image.levels) : 0
      }
      figures.uploadMs = uploaded.ms
      figures.longestUploadSliceMs = uploaded.longestSliceMs
      figures.missing = uploaded.missing
      return uploaded.textures
    })
    const reading: Reading = { id: posted.id, view: posted.view, notes: posted.notes, textures, held: null, figures, reported: false }
    this.#reading = reading
    return reading
  }

  /** Frees the reading in the worker and its textures; one whose uploads still run frees them as they land. */
  #forgetReading(): void {
    this.#abort?.abort()
    this.#abort = null
    // release(), lose() and every new reading come through here, and each tries a failed sharp job again.
    this.#failedSharp = null
    const reading = this.#reading
    if (!reading) {
      return
    }
    this.#reading = null
    // A reading dropped before any of its jobs was drawn has still posted its new outlines: its line is printed now,
    // so every outline posted is counted once.
    if (!reading.reported && reading.figures.outlines > 0) {
      reading.reported = true
      this.#host.log(readLine(this.#page.pageNumber, reading.figures))
    }
    this.#host.post({ type: 'drop', reading: reading.id })
    for (const image of reading.held ?? []) {
      image?.texture.destroy()
    }
  }

  #releaseSharp(): void {
    if (this.#sharp) {
      releaseSharpCanvas(this.#sharp)
      this.#sharp = null
    }
    this.#drawnSharp = null
  }

  #report(reading: Reading, reply: DrawnReply, job: JobFigures): void {
    const page = this.#page.pageNumber
    if (!reading.reported) {
      reading.reported = true
      this.#host.log(readLine(page, reading.figures))
      const notDrawn = notDrawnLine(page, reply.notDrawn, reading.notes)
      if (notDrawn) {
        this.#host.log(notDrawn)
      }
    }
    this.#host.log(jobLine(page, job))
  }
}
