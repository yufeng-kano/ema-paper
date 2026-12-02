/**
 * One page's layers in the Original view (docs/pdf-viewer.md § Stage 1: the Canvas 2D viewer,
 * *Render budget*, *Text*, *Links*): the text layer and the link layer, inside the page's content
 * layer that the viewer provides, and its drawing half, Canvas 2D or WebGPU as the document was
 * opened (§ Stage 4: the WebGPU core).
 *
 * The viewer owns the page box, its size and the custom properties the layers are laid out
 * with (`--scale-factor` on the pane, `--user-unit` and `--total-scale-factor` on the page),
 * and decides when a page draws and when it lets go of its canvases. A zoom is CSS until `draw`
 * is called at the new scale, and the text and link layers are built once and never again.
 */

import type { PageViewport, PDFPageProxy, TextLayer } from 'pdfjs-dist'
import type { TextContent } from 'pdfjs-dist/types/src/display/api'
import type { CanvasLimits } from './budget'
import { isCancel } from './canvas-surface'
import { CSS_UNITS, type Rect, type Size } from './layout'
import { externalUrl, linkBoxes, namedActionPage } from './links'
import { pdfFailure, type PdfDestination, type PdfDocumentHandle } from './pdfjs'
import { bindTextLayer } from './text-selection'

/** What a link is called when the PDF gives it no text, in the reader's language. */
export interface PageViewLabels {
  /** An internal link to page `page` (from 1): *第 {page} 頁*. */
  page(page: number): string
  /** An external link, by its URL's host. */
  external(host: string): string
}

export interface PageViewOptions {
  /** The page's light-scheme content layer (`.pdf-page-content`), sized by the viewer. */
  host: HTMLElement
  document: PdfDocumentHandle
  page: PDFPageProxy
  /** `canvasLimits(navigator)`. */
  limits: CanvasLimits
  labels: PageViewLabels
  /** An internal link or a named action was followed. */
  onNavigate(target: PdfDestination): void
  /** The renderer the document was opened with, which makes the page's drawing half. */
  renderer: PageRenderer
  /** The pane's CSS size, for the sharp canvas's share of the cap. */
  pane(): Size
  /** What the page's image textures weighed when it was last read, 0 when it never was. */
  imageBytes: number
  /** The text layer is built: `textDivs` has the page's text from now on. */
  onText(): void
}

/** `drawn`: a canvas was swapped in or redrawn. `unchanged`: nothing needed drawing. `cancelled`: a
 *  later call, a `cancel`, a `release` or a `destroy` stopped it, which is not an error. */
export type DrawOutcome = 'drawn' | 'unchanged' | 'cancelled'

/** What the pane shows of the page: `visible` in box CSS px, already clipped to the box; `settled`: the pane has been still for SETTLE_MS. */
export interface DrawView { visible: Rect | null; settled: boolean }

export interface SurfaceOptions {
  /** The page's content layer (`.pdf-page-content`). */
  host: HTMLElement
  page: PDFPageProxy
  document: PdfDocumentHandle
  /** `canvasLimits(navigator)`, read once per document in `reset`. */
  limits: CanvasLimits
  /** The pane's CSS size, for the sharp canvas's share of the cap. */
  pane(): Size
  /** A base canvas already on screen, which the surface shows until its own first base replaces it. */
  base?: HTMLCanvasElement
  /** What the page's image textures weighed when it was last read, 0 when it never was. */
  imageBytes: number
}

/** The drawing half of a page; the text and link layers stay in `PageView`. */
export interface PageSurface {
  /** A base canvas shows. */
  readonly painted: boolean
  /** The bytes the surface holds now, for the document's budget (`budget.ts`). */
  readonly bytes: number
  /** The bytes of the page's images as textures, once a reading has uploaded them; 0 for Canvas 2D. */
  readonly imageBytes: number
  /** The bytes of the base it would get for a box of `width` × `height` CSS px at `dpr`. */
  estimate(width: number, height: number, dpr: number): number
  /** Rejects with a `PdfFailure` when the page cannot be drawn. */
  draw(scale: number, dpr: number, view: DrawView): Promise<DrawOutcome>
  /** Stops work in flight; what shows stays. */
  cancel(): void
  /** Frees every canvas and the page's drawing data; the page shows white until the next draw. */
  release(): void
  /** Hands the base canvas over, still in the DOM, for a surface of another renderer. */
  takeBase(): HTMLCanvasElement | null
  /** Release, and no more draws. */
  destroy(): void
}

export interface PageRenderer {
  readonly kind: 'canvas2d' | 'webgpu'
  surface(options: SurfaceOptions): PageSurface
}

export class PageView {
  readonly pageNumber: number

  readonly #options: PageViewOptions
  readonly #host: HTMLElement
  readonly #page: PDFPageProxy
  #surface: PageSurface
  #destroyed = false
  #layers: Layers | null = null
  #textReady: Promise<void> | null = null

  constructor(options: PageViewOptions) {
    this.#options = options
    this.#host = options.host
    this.#page = options.page
    this.pageNumber = options.page.pageNumber
    const { host, page, document, limits, pane, imageBytes } = options
    this.#surface = options.renderer.surface({ host, page, document, limits, pane, imageBytes })
  }

  /** Whether a base canvas shows (the page is no longer a blank placeholder). */
  get painted(): boolean {
    return this.#surface.painted
  }

  /** The bytes the page's drawing half holds now, for the document's budget. */
  get bytes(): number {
    return this.#surface.bytes
  }

  /** The bytes it would hold out of view once drawn for a box of `width` × `height` CSS px at `dpr`: its base and its images. */
  estimate(width: number, height: number, dpr: number): number {
    return this.#surface.estimate(width, height, dpr) + this.#surface.imageBytes
  }

  /** What the page's images weigh as textures, which the viewer keeps for the page's next view. */
  get imageBytes(): number {
    return this.#surface.imageBytes
  }

  /**
   * The text and link layers, settled once both are built. A failure (as a `PdfFailure`) leaves
   * the picture in place, so the viewer need not treat it as a page error; a cancel resolves.
   * Null until the first `draw`.
   */
  get textReady(): Promise<void> | null {
    return this.#textReady
  }

  /**
   * The text layer's element for each of the page's text items, in the items' order, once the
   * layer is built: where find makes its ranges. An item with no text has an element that is
   * not in the page.
   */
  get textDivs(): readonly HTMLElement[] | null {
    return this.#layers?.built ? (this.#layers.textLayer?.textDivs ?? null) : null
  }

  /**
   * Draws what the page needs at `scale` (1 = 100%) and `dpr`, sized to the host's client box,
   * by the page's drawing half: `view.visible` is the part in view, in CSS px from the content
   * layer's top left (`layout.visibleRect`'s rect is close enough). Calling it again with nothing
   * new is cheap and draws nothing, so the viewer can call it after every settle. A newer call
   * cancels an older one still running. Rejects with a `PdfFailure` for a failure other than a
   * cancel.
   */
  async draw(scale: number, dpr: number, view: DrawView): Promise<DrawOutcome> {
    if (this.#destroyed) {
      return 'cancelled'
    }
    const width = this.#host.clientWidth
    const height = this.#host.clientHeight
    if (width === 0 || height === 0) {
      return 'unchanged'
    }
    const viewport = this.#page.getViewport({ scale: scale * CSS_UNITS })
    this.#buildLayers(viewport)
    return this.#surface.draw(scale, dpr, { visible: view.visible && clip(view.visible, width, height), settled: view.settled })
  }

  /** Stops any draw in progress; what shows stays. */
  cancel(): void {
    this.#surface.cancel()
  }

  /**
   * Gives back what the drawing half holds, for the document's budget or as the page leaves the
   * render window. The text and link layers stay. The page is a white placeholder again until its next
   * `draw`.
   */
  release(): void {
    this.#surface.release()
  }

  /** Hands the page to another renderer's drawing half, which shows the old base until it draws its own. */
  useRenderer(next: PageRenderer): void {
    const base = this.#surface.takeBase()
    this.#surface.destroy()
    const { host, page, document, limits, pane } = this.#options
    this.#surface = next.surface({ host, page, document, limits, pane, base: base ?? undefined, imageBytes: 0 })
  }

  /**
   * Takes every layer out of the host: the page has left the render window. If focus is on one
   * of its links, the viewer moves it to the page's `<section>` first. After this, `draw` does
   * nothing.
   */
  destroy(): void {
    if (this.#destroyed) {
      return
    }
    this.#surface.destroy()
    this.#destroyed = true
    if (this.#layers) {
      this.#layers.textLayer?.cancel()
      this.#layers.unbind?.()
      this.#layers.text.remove()
      this.#layers.links.remove()
      this.#layers = null
    }
  }

  /** The text and link layers, started on the first draw and kept from then on. */
  #buildLayers(viewport: PageViewport): void {
    if (this.#layers) {
      return
    }
    const text = document.createElement('div')
    text.className = 'textLayer'
    // An empty `lang` until the file names its own, so a screen reader does not read an English
    // paper in the page's zh-Hant voice.
    text.lang = ''
    const links = document.createElement('div')
    links.className = 'pdf-link-layer'
    links.dataset.mainRotation = String(((this.#page.rotate % 360) + 360) % 360)
    this.#host.append(text, links)
    const layers: Layers = { text, links, textLayer: null, built: false, unbind: null }
    this.#layers = layers
    this.#textReady = Promise.all([this.#buildText(text, viewport, layers), this.#buildLinks(links)]).then(() => undefined)
    this.#textReady.catch(() => {})
  }

  async #buildText(container: HTMLDivElement, viewport: PageViewport, layers: Layers): Promise<void> {
    const { TextLayer, normalizeUnicode } = this.#options.document.pdfjs
    // The stream keeps the text arriving in chunks, and is read through on its way to pdf.js
    // only to learn the file's `/Lang`, which `TextLayer` keeps to itself.
    let langSeen = false
    const source = this.#page.streamTextContent({ includeMarkedContent: true, disableNormalization: true }).pipeThrough(
      new TransformStream<TextContent, TextContent>({
        transform(chunk, controller) {
          if (!langSeen && chunk.lang) {
            langSeen = true
            container.lang = chunk.lang
          }
          controller.enqueue(chunk)
        },
      }),
    )
    const textLayer = new TextLayer({ textContentSource: source, container, viewport })
    layers.textLayer = textLayer
    try {
      await textLayer.render()
    } catch (error) {
      if (isCancel(error) || this.#destroyed) {
        return
      }
      throw pdfFailure(error)
    }
    if (this.#destroyed) {
      return
    }
    const end = document.createElement('div')
    end.className = 'endOfContent'
    container.append(end)
    layers.unbind = bindTextLayer(container, end, normalizeUnicode as (text: string) => string)
    layers.built = true
    this.#options.onText()
  }

  async #buildLinks(layer: HTMLDivElement): Promise<void> {
    const { document: handle, labels, onNavigate } = this.#options
    let annotations: unknown[]
    try {
      annotations = await this.#page.getAnnotations({ intent: 'display' })
    } catch (error) {
      if (this.#destroyed || handle.destroyed) {
        return
      }
      throw pdfFailure(error)
    }
    const view = this.#page.view
    const index = this.pageNumber - 1
    const built = await Promise.all(
      annotations.map(async (annotation) => {
        const data = annotation as LinkData
        if (data.annotationType !== handle.pdfjs.AnnotationType.LINK || !data.rect) {
          return null
        }
        // pdf.js binds the first of these a link has, in this order; only a web address, a
        // named action and a destination are followed, and anything else is no link at all.
        if (data.url !== undefined) {
          const url = externalUrl(data.url)
          return url ? { data, href: url.href, name: data.overlaidText || labels.external(url.host), go: null } : null
        }
        if (data.action !== undefined) {
          const target = namedActionPage(data.action, index, handle.numPages)
          if (target === null) {
            return null
          }
          const go = () => onNavigate({ page: target + 1, top: null, fraction: null })
          return { data, href: '#', name: data.overlaidText || labels.page(target + 1), go }
        }
        if (data.attachment !== undefined || data.setOCGState !== undefined || data.dest === undefined || data.dest === null) {
          return null
        }
        const dest = data.dest
        const page = data.overlaidText ? null : await handle.destinationPage(dest)
        if (!data.overlaidText && page === null) {
          return null
        }
        const go = async () => {
          const target = await handle.resolveDestination(dest)
          if (target && !this.#destroyed) {
            onNavigate(target)
          }
        }
        return { data, href: '#', name: data.overlaidText || labels.page(page ?? 0), go }
      }),
    )
    if (this.#destroyed) {
      return
    }
    for (const link of built) {
      if (!link) {
        continue
      }
      const boxes = linkBoxes(link.data.rect!, link.data.quadPoints, view)
      boxes.forEach((box, at) => {
        const anchor = document.createElement('a')
        anchor.href = link.href
        Object.assign(anchor.style, {
          left: `${box.left}%`,
          top: `${box.top}%`,
          width: `${box.width}%`,
          height: `${box.height}%`,
        })
        if (at === 0) {
          anchor.title = link.name
        } else {
          // A link over several lines is one stop for the keyboard and one name for a screen
          // reader; its other boxes only catch the pointer.
          anchor.tabIndex = -1
          anchor.setAttribute('aria-hidden', 'true')
        }
        if (link.go) {
          const go = link.go
          anchor.addEventListener('click', (event) => {
            event.preventDefault()
            void go()
          })
        } else {
          anchor.target = '_blank'
          anchor.rel = 'noopener noreferrer'
        }
        layer.append(anchor)
      })
    }
  }
}

/** A page's text and link layers, and what takes them down. */
interface Layers {
  text: HTMLDivElement
  links: HTMLDivElement
  textLayer: TextLayer | null
  /** `textLayer` has rendered every item. */
  built: boolean
  unbind: (() => void) | null
}

/** The fields of a link annotation this reads (build/pdf.worker.mjs, `LinkAnnotation`). */
interface LinkData {
  annotationType?: number
  rect?: number[]
  quadPoints?: ArrayLike<number> | null
  url?: unknown
  action?: unknown
  attachment?: unknown
  setOCGState?: unknown
  dest?: unknown
  overlaidText?: string
}

function clip(rect: Rect, width: number, height: number): Rect | null {
  const left = Math.max(0, rect.left)
  const top = Math.max(0, rect.top)
  const right = Math.min(width, rect.left + rect.width)
  const bottom = Math.min(height, rect.top + rect.height)
  return right > left && bottom > top ? { left, top, width: right - left, height: bottom - top } : null
}
