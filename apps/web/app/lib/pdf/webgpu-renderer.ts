/// <reference types="@webgpu/types" />

/**
 * The WebGPU renderer of one document (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The fallback, § Threads):
 * the device, the raster worker and the glyph outlines it was sent, the jobs between them, and the one rule for a
 * lost device and for a failure. Loaded through a dynamic import once a document has its device.
 */

import { MAX_CANVAS_DIM } from './budget'
import { acquireGpu, watchDevice, type Acquired, type Gpu } from './gpu/device'
import { createPipelines } from './gpu/pipelines'
import { within } from './gpu/wait'
import { deviceLine, eventLine } from './gpu-report'
import type { PageRenderer, SurfaceOptions } from './page-view'
import { forgetsOutlines, packGlyphs } from './raster/glyphs'
import { commandsError, isRasterReply, type RasterReply, type RasterRequest } from './raster/protocol'
import { WebGpuSurface } from './webgpu-surface'

type DrawnReply = Extract<RasterReply, { type: 'drawn' }>
type RegionRequest = Extract<RasterRequest, { type: 'region' }>

export interface WebGpuRenderer extends PageRenderer {
  readonly kind: 'webgpu'
  readonly state: 'ready' | 'lost' | 'failed' | 'disposed'
  /**
   * `recovered`: a new device after a loss. `failed`: no new device, or the worker died; the document goes to Canvas 2D.
   * `failed` is called at once when that happened before this call. Under `?pdfRenderer=webgpu` it installs the developer hook.
   */
  watch(handlers: { recovered(): void; failed(): void }): void
  /** Idempotent: ends the worker, destroys the device and every texture. */
  dispose(): void
}

/** What a page's surface asks of its renderer. */
export interface SurfaceHost {
  readonly gpu: Gpu
  readonly state: WebGpuRenderer['state']
  nextReading(): number
  post(request: RasterRequest): void
  /**
   * Posts the outlines of `ids` the worker does not hold yet, in one `glyphs` request with its buffers transferred.
   * Called by reading `reading` immediately before its `scene` post, in the same task.
   */
  postGlyphs(reading: number, objs: { has(id: string): boolean; get(id: string): unknown }, ids: Iterable<string>):
    { outlines: number; bytes: number; ms: number }
  /** Queues a region job, posted once the worker has answered the one before; `cancel` resolves `reply` to null at once. Rejects on 'failed'. */
  job(request: Omit<RegionRequest, 'type' | 'job'>): { reply: Promise<DrawnReply | null>; cancel(): void }
  log(line: string): void
  /** The job line's `held`, summed over live surfaces. */
  heldBytes(): number
  /** A destroyed surface leaves the renderer's set. */
  forget(surface: WebGpuSurface): void
}

/** The developer hook, typed here rather than on the global `Window`, since only `?pdfRenderer=webgpu` installs it. */
type HookedWindow = Window & { __pdfWebgpu?: { loseDevice(): void; dropOutlines(): void } }

class Renderer implements WebGpuRenderer, SurfaceHost {
  readonly kind = 'webgpu'
  state: WebGpuRenderer['state'] = 'ready'
  gpu: Gpu
  readonly #worker: Worker
  readonly #surfaces = new Set<WebGpuSurface>()
  readonly #pending = new Map<number, { resolve(reply: DrawnReply | null): void; reject(error: Error): void }>()
  /** Region jobs not yet posted, first in first out: the worker holds at most one job at a time. */
  readonly #queue: RegionRequest[] = []
  /**
   * The outlines the worker holds, each with its bytes: it keeps them through a device loss, until it is terminated
   * or `#forgetOutlines` empties both sides (docs/pdf-viewer.md § Threads).
   */
  readonly #sentGlyphs = new Map<string, number>()
  #sentGlyphBytes = 0
  /** The outline ids each reading the worker holds uses, for `forgetsOutlines`. */
  readonly #readingGlyphs = new Map<number, string[]>()
  /** `?pdfRenderer=webgpu`: the console report is printed and the hook installed. */
  readonly #developer: boolean
  /** The job the worker holds, until it answers, and the answer its timeout waits for. */
  #posted: { job: number; answered(): void } | null = null
  readonly #hook = { loseDevice: () => this.gpu.device.destroy(), dropOutlines: () => this.#forgetOutlines() }
  #handlers: { recovered(): void; failed(): void } | null = null
  #readings = 0
  #jobs = 0
  /** Set while the renderer destroys its own device, which is no loss. */
  #closing = false
  #lostOnce = false
  #gpuErrors = 0

  constructor(gpu: Gpu, worker: Worker, developer: boolean) {
    this.gpu = gpu
    this.#worker = worker
    this.#developer = developer
    worker.addEventListener('message', (event: MessageEvent<unknown>) => {
      const reply = event.data
      if (!isRasterReply(reply)) {
        return
      }
      if (reply.job === this.#posted?.job) {
        this.#posted.answered()
        this.#posted = null
        this.#postNext()
      }
      const pending = this.#pending.get(reply.job)
      // A job no longer pending was cancelled; its buffers are garbage.
      if (!pending) {
        return
      }
      this.#pending.delete(reply.job)
      if (reply.type !== 'drawn') {
        pending.reject(new Error(reply.message))
        return
      }
      // A list the GPU side cannot encode as it stands fails its job here, before anything reaches the GPU.
      const error = commandsError(reply.list)
      if (error === null) {
        pending.resolve(reply)
      } else {
        pending.reject(new Error(`draw list: ${error}`))
      }
    })
    worker.addEventListener('error', () => this.#fail('the raster worker stopped'))
    worker.addEventListener('messageerror', () => this.#fail('the raster worker stopped'))
    this.#watch(gpu.device)
  }

  surface(options: SurfaceOptions): WebGpuSurface {
    const surface = new WebGpuSurface(this, options)
    this.#surfaces.add(surface)
    return surface
  }

  watch(handlers: { recovered(): void; failed(): void }): void {
    this.#handlers = handlers
    // Installed here, for the renderer the pages take, not at construction: an opening that was overtaken
    // builds a renderer too, and its dispose would remove the live one's hook.
    if (this.#developer) {
      ;(window as HookedWindow).__pdfWebgpu = this.#hook
    }
    // A failure before the pages took the renderer (the worker script did not load, say) found no handlers.
    if (this.state === 'failed') {
      handlers.failed()
    }
  }

  nextReading(): number {
    return this.#readings++
  }

  post(request: RasterRequest): void {
    if (request.type === 'drop') {
      this.#readingGlyphs.delete(request.reading)
    }
    this.#worker.postMessage(request)
  }

  postGlyphs(reading: number, objs: { has(id: string): boolean; get(id: string): unknown }, ids: Iterable<string>):
    { outlines: number; bytes: number; ms: number } {
    const started = performance.now()
    const wanted = [...ids]
    const outline = (id: string) => (objs.has(id) ? (objs.get(id) as { path?: ArrayLike<number> }).path ?? null : null)
    let request = packGlyphs(wanted, outline, this.#sentGlyphs)
    if (request !== null && forgetsOutlines(this.#sentGlyphs, this.#sentGlyphBytes, request, [wanted, ...this.#readingGlyphs.values()])) {
      this.#forgetOutlines()
      request = packGlyphs(wanted, outline, this.#sentGlyphs)
    }
    this.#readingGlyphs.set(reading, wanted)
    // Read before the post: the transfer detaches the buffer, and its byteLength becomes 0.
    const bytes = request?.paths.byteLength ?? 0
    if (request !== null) {
      const { ids: posted, offsets } = request
      const sizes = posted.map((_, k) => Float32Array.BYTES_PER_ELEMENT * (offsets[k + 1]! - offsets[k]!))
      this.#worker.postMessage(request, [request.offsets.buffer, request.paths.buffer])
      // Only once posted: a post that threw sent nothing, and the next reading must send these again.
      posted.forEach((id, k) => this.#sentGlyphs.set(id, sizes[k]!))
      this.#sentGlyphBytes += bytes
    }
    return { outlines: request?.ids.length ?? 0, bytes, ms: performance.now() - started }
  }

  job(request: Omit<RegionRequest, 'type' | 'job'>): { reply: Promise<DrawnReply | null>; cancel(): void } {
    const job = this.#jobs++
    const reply = new Promise<DrawnReply | null>((resolve, reject) => this.#pending.set(job, { resolve, reject }))
    this.#queue.push({ type: 'region', job, ...request })
    this.#postNext()
    return { reply, cancel: () => this.#settle(job) }
  }

  log(line: string): void {
    if (this.#developer) {
      console.info(line)
    }
  }

  heldBytes(): number {
    let bytes = 0
    for (const surface of this.#surfaces) {
      bytes += surface.bytes
    }
    return bytes
  }

  forget(surface: WebGpuSurface): void {
    this.#surfaces.delete(surface)
  }

  dispose(): void {
    if (this.state === 'disposed') {
      return
    }
    this.#closing = true
    this.#settleAll()
    this.#worker.terminate()
    for (const surface of this.#surfaces) {
      surface.lose()
    }
    this.gpu.device.destroy()
    this.state = 'disposed'
    const hooked = window as HookedWindow
    if (hooked.__pdfWebgpu === this.#hook) {
      delete hooked.__pdfWebgpu
    }
  }

  /**
   * The worker forgets every outline and every scene, and the renderer what it sent. Every page with a reading
   * loses it and reads again when it next draws; what shows stays. In one task, so the worker reads the drops and
   * the `forget` before the next reading's outlines and scene.
   */
  #forgetOutlines(): void {
    if (this.state !== 'ready') {
      return
    }
    for (const surface of this.#surfaces) {
      surface.dropReading()
    }
    this.post({ type: 'forget' })
    this.log(eventLine('outlines dropped', `${this.#sentGlyphs.size} outlines, ${Math.round(this.#sentGlyphBytes / 1_000_000)} MB`))
    this.#sentGlyphs.clear()
    this.#sentGlyphBytes = 0
    this.#readingGlyphs.clear()
  }

  #watch(device: GPUDevice): void {
    watchDevice(device, () => this.#closing, (reason) => void this.#lost(reason), () => {
      // Printed once: a broken pass repeats its error on every frame.
      if (this.#gpuErrors++ === 0) {
        this.log(eventLine('gpu errors', 'an uncaptured WebGPU error; later ones are not printed'))
      }
    })
  }

  /** Bases stay on screen; one new device is asked for, once per document. */
  async #lost(reason: string): Promise<void> {
    if (this.state !== 'ready') {
      return
    }
    this.log(eventLine('lost', reason))
    if (this.#lostOnce) {
      this.#fail('a second device loss')
      return
    }
    this.#lostOnce = true
    this.state = 'lost'
    for (const surface of this.#surfaces) {
      surface.lose()
    }
    const started = performance.now()
    const acquired = await acquireGpu(this.#developer)
    if ('reason' in acquired) {
      this.#fail(`${acquired.reason} after a loss`)
      return
    }
    const { device } = acquired
    const format = navigator.gpu.getPreferredCanvasFormat()
    let pipelines
    try {
      pipelines = await createPipelines(device, format)
    } catch (error) {
      device.destroy()
      this.#fail(`no pipelines after a loss: ${error instanceof Error ? error.message : String(error)}`)
      return
    }
    // Disposed or failed while the device was asked for.
    if (this.state !== 'lost') {
      device.destroy()
      return
    }
    this.gpu = { device, format, pipelines, maxDim: Math.min(MAX_CANVAS_DIM, device.limits.maxTextureDimension2D),
      layerWork: Promise.resolve() }
    this.#watch(device)
    this.state = 'ready'
    this.log(eventLine('recovered', `${Math.round(performance.now() - started)} ms`))
    this.#handlers?.recovered()
  }

  /** The document goes to Canvas 2D on the same open document; every base stays on screen until then. */
  #fail(reason: string): void {
    if (this.state === 'failed' || this.state === 'disposed') {
      return
    }
    this.state = 'failed'
    this.#closing = true
    this.log(eventLine('canvas 2d', reason))
    this.#settleAll()
    this.#worker.terminate()
    for (const surface of this.#surfaces) {
      surface.lose()
    }
    this.gpu.device.destroy()
    this.#handlers?.failed()
  }

  /** Posts the oldest queued job once the worker has answered the one it holds. */
  #postNext(): void {
    if (this.#posted) {
      return
    }
    const request = this.#queue.shift()
    if (!request) {
      return
    }
    const answered = new Promise<void>((resolve) => {
      this.#posted = { job: request.job, answered: resolve }
    })
    this.post(request)
    // Timed from the post, not the queueing: a worker that answers nothing for this long is dead, and so is the
    // renderer. A cancelled job still runs to its end, so its answer is waited for too.
    within(answered).catch(() => this.#fail('a raster job timed out'))
  }

  /** Resolves a job to null at once; one still queued is never posted. */
  #settle(job: number): void {
    const queued = this.#queue.findIndex((request) => request.job === job)
    if (queued >= 0) {
      this.#queue.splice(queued, 1)
    }
    const pending = this.#pending.get(job)
    if (pending) {
      this.#pending.delete(job)
      pending.resolve(null)
    }
  }

  #settleAll(): void {
    for (const job of [...this.#pending.keys()]) {
      this.#settle(job)
    }
  }
}

/**
 * The pipelines and the raster worker for a device the document already has; a reason, with the device destroyed,
 * when either is not to be had. Never rejects. `developer`: `?pdfRenderer=webgpu` asked for it.
 */
export async function createWebGpuRenderer(acquired: Acquired, developer: boolean): Promise<WebGpuRenderer | { reason: string }> {
  const { device, info } = acquired
  const format = navigator.gpu.getPreferredCanvasFormat()
  let pipelines
  try {
    pipelines = await createPipelines(device, format)
  } catch (error) {
    device.destroy()
    return { reason: `no pipelines: ${error instanceof Error ? error.message : String(error)}` }
  }
  let worker: Worker
  try {
    worker = new Worker(new URL('./raster.worker.ts', import.meta.url), { type: 'module' })
  } catch (error) {
    device.destroy()
    return { reason: `no raster worker: ${error instanceof Error ? error.name : String(error)}` }
  }
  const renderer = new Renderer({ device, format, pipelines, maxDim: Math.min(MAX_CANVAS_DIM, device.limits.maxTextureDimension2D),
    layerWork: Promise.resolve() }, worker, developer)
  renderer.log(deviceLine(info))
  return renderer
}
