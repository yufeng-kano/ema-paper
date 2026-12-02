/**
 * The Canvas 2D drawing half of a page in the Original view (docs/pdf-viewer.md § Stage 1: the
 * Canvas 2D viewer, *Render budget*): the base canvas and a capped page's detail canvas, drawn by
 * pdf.js's `page.render`. The text and link layers are `PageView`'s.
 */

import type { PageViewport, PDFPageProxy, RenderTask } from 'pdfjs-dist'
import { backingSize, CANVAS_2D_BYTES_PER_PIXEL, containsRect, detailCanvas } from './budget'
import { CSS_UNITS, type Rect } from './layout'
import type { DrawOutcome, DrawView, PageRenderer, PageSurface, SurfaceOptions } from './page-view'
import { pdfFailure } from './pdfjs'

/** What the base canvas was last drawn for. */
interface BaseState {
  scale: number
  dpr: number
  width: number
  height: number
  capped: boolean
}

export function isCancel(error: unknown): boolean {
  const name = typeof error === 'object' && error !== null ? (error as { name?: unknown }).name : undefined
  return name === 'RenderingCancelledException' || name === 'AbortException'
}

export function newCanvas(): HTMLCanvasElement {
  const canvas = document.createElement('canvas')
  canvas.className = 'pdf-canvas'
  // The page's accessible content is its text layer and links; the picture says nothing more.
  canvas.setAttribute('aria-hidden', 'true')
  return canvas
}

/** Lets a canvas's memory go now rather than when the collector gets to it, as pdf.js does. */
export function zero(canvas: HTMLCanvasElement | null): void {
  if (canvas) {
    canvas.width = 0
    canvas.height = 0
    canvas.remove()
  }
}

export class Canvas2DSurface implements PageSurface {
  readonly #options: SurfaceOptions
  readonly #host: HTMLElement
  readonly #page: PDFPageProxy
  #base: HTMLCanvasElement | null = null
  #baseState: BaseState | null = null
  #detail: HTMLCanvasElement | null = null
  /** The part of the page the detail canvas covers, for the base it was drawn over. */
  #detailRect: Rect | null = null
  #detailFor: BaseState | null = null
  #tasks = new Set<RenderTask>()
  /** Bumped by every `draw`, `cancel` and `release`, so a draw that resumes late knows. */
  #generation = 0
  #painted = false
  #destroyed = false

  constructor(options: SurfaceOptions) {
    this.#options = options
    this.#host = options.host
    this.#page = options.page
    // Another renderer's base stays on screen until this surface's first draw swaps in its own.
    if (options.base) {
      this.#base = options.base
      this.#painted = true
    }
  }

  get painted(): boolean {
    return this.#painted
  }

  get bytes(): number {
    return CANVAS_2D_BYTES_PER_PIXEL
      * ((this.#base ? this.#base.width * this.#base.height : 0) + (this.#detail ? this.#detail.width * this.#detail.height : 0))
  }

  /** pdf.js holds a page's images, and the budget counts none of pdf.js's memory. */
  readonly imageBytes = 0

  /** The base; a detail canvas is a page in view's. */
  estimate(width: number, height: number, dpr: number): number {
    const { cap, maxDim } = this.#options.limits
    const backing = backingSize(width, height, dpr, cap, maxDim)
    return CANVAS_2D_BYTES_PER_PIXEL * backing.width * backing.height
  }

  /**
   * The base canvas when the scale, the resolution or the box changed (into a fresh canvas
   * swapped in when done, so the old, stretched picture stays meanwhile), then, on a capped page
   * once the pane has settled, the detail canvas over the visible part when the part it last
   * drew no longer covers it.
   */
  async draw(scale: number, dpr: number, view: DrawView): Promise<DrawOutcome> {
    const visible = view.settled ? view.visible : null
    if (this.#destroyed) {
      return 'cancelled'
    }
    const width = this.#host.clientWidth
    const height = this.#host.clientHeight
    this.cancel()
    const generation = this.#generation
    const viewport = this.#page.getViewport({ scale: scale * CSS_UNITS })
    const { cap, maxDim } = this.#options.limits
    let outcome: DrawOutcome = 'unchanged'

    const drawn = this.#baseState
    const current =
      drawn && drawn.scale === scale && drawn.dpr === dpr && drawn.width === width && drawn.height === height ? drawn : null
    let state = current
    if (!state) {
      const backing = backingSize(width, height, dpr, cap, maxDim)
      const canvas = newCanvas()
      canvas.width = backing.width
      canvas.height = backing.height
      // The viewport is in unrounded px and the box in whole ones: stretch the one over the
      // other, so the picture fills the canvas exactly whatever the rounding.
      const transform = [backing.width / viewport.width, 0, 0, backing.height / viewport.height, 0, 0]
      if (!(await this.#render(canvas, viewport, transform, generation))) {
        return 'cancelled'
      }
      if (this.#base) {
        this.#base.replaceWith(canvas)
        zero(this.#base)
      } else {
        this.#host.prepend(canvas)
      }
      this.#base = canvas
      state = { scale, dpr, width, height, capped: backing.capped }
      this.#baseState = state
      if (!state.capped) {
        zero(this.#detail)
        this.#detail = null
        this.#detailRect = null
        this.#detailFor = null
      }
      this.#painted = true
      outcome = 'drawn'
    }

    if (state.capped && visible && (this.#detailFor !== state || !this.#detailRect || !containsRect(this.#detailRect, visible))) {
      const detail = detailCanvas(visible, { width, height }, dpr, cap, maxDim)
      if (detail) {
        const canvas = newCanvas()
        canvas.classList.add('pdf-canvas-detail')
        canvas.width = detail.backing.width
        canvas.height = detail.backing.height
        // `detail.transform` maps CSS px to the detail's backing px; the viewport's px are not
        // quite CSS px (see above), so its scale takes their ratio too.
        const [sx, , , sy, dx, dy] = detail.transform
        const transform = [(sx * width) / viewport.width, 0, 0, (sy * height) / viewport.height, dx, dy]
        if (!(await this.#render(canvas, viewport, transform, generation))) {
          return 'cancelled'
        }
        Object.assign(canvas.style, {
          left: `${(100 * detail.left) / width}%`,
          top: `${(100 * detail.top) / height}%`,
          width: `${(100 * detail.width) / width}%`,
          height: `${(100 * detail.height) / height}%`,
        })
        if (this.#detail) {
          this.#detail.replaceWith(canvas)
          zero(this.#detail)
        } else if (this.#base) {
          this.#base.after(canvas)
        }
        this.#detail = canvas
        this.#detailRect = { left: detail.left, top: detail.top, width: detail.width, height: detail.height }
        this.#detailFor = state
        outcome = 'drawn'
      }
    }
    return outcome
  }

  cancel(): void {
    this.#generation++
    for (const task of this.#tasks) {
      task.cancel()
    }
    this.#tasks.clear()
  }

  /**
   * Gives the canvases' memory back, for the total budget or as the page leaves the render
   * window: cancels any draw, sets each canvas's size to 0, removes it and lets pdf.js free the
   * page's drawing data. The page is a white placeholder again until its next `draw`.
   */
  release(): void {
    this.cancel()
    zero(this.#base)
    zero(this.#detail)
    this.#base = null
    this.#detail = null
    this.#baseState = null
    this.#detailRect = null
    this.#detailFor = null
    this.#painted = false
    this.#page.cleanup()
  }

  takeBase(): HTMLCanvasElement | null {
    const base = this.#base
    this.#base = null
    this.#baseState = null
    return base
  }

  destroy(): void {
    if (this.#destroyed) {
      return
    }
    this.release()
    this.#destroyed = true
  }

  /** Renders into `canvas`; false when the render was cancelled or overtaken. */
  async #render(canvas: HTMLCanvasElement, viewport: PageViewport, transform: number[], generation: number): Promise<boolean> {
    const task = this.#page.render({ canvas, viewport, transform })
    this.#tasks.add(task)
    try {
      await task.promise
    } catch (error) {
      zero(canvas)
      if (isCancel(error) || generation !== this.#generation) {
        return false
      }
      throw pdfFailure(error)
    } finally {
      this.#tasks.delete(task)
    }
    if (generation !== this.#generation || this.#destroyed) {
      zero(canvas)
      return false
    }
    return true
  }
}

export const canvasRenderer: PageRenderer = { kind: 'canvas2d', surface: (options) => new Canvas2DSurface(options) }
