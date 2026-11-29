/// <reference types="@webgpu/types" />

/**
 * The sharp canvas of a capped page (docs/pdf-viewer.md § Stage 4: the WebGPU core, § Canvases): a WebGPU
 * canvas exactly the size of its region, placed in percent of the page box, with no wrapper around it.
 */
import type { Gpu } from './device'

export interface SharpCanvas { canvas: HTMLCanvasElement; context: GPUCanvasContext }

/** A `canvas.pdf-canvas.pdf-canvas-detail`, aria-hidden, configured { device, format, alphaMode: 'opaque', usage: RENDER_ATTACHMENT | COPY_SRC }. */
export function createSharpCanvas(gpu: Gpu): SharpCanvas {
  const canvas = document.createElement('canvas')
  // The Canvas 2D viewer's class names, so the page's styles place it as they place its detail canvas.
  canvas.className = 'pdf-canvas pdf-canvas-detail'
  // The page's accessible content is its text layer and links; the picture says nothing more.
  canvas.setAttribute('aria-hidden', 'true')
  const context = canvas.getContext('webgpu')
  if (!context) {
    throw new Error('no WebGPU canvas context')
  }
  // A page is white paper; a visible canvas is never read back, but a blend or knockout backdrop at the top of the
  // page copies from it, in the task that draws it.
  context.configure({
    device: gpu.device,
    format: gpu.format,
    alphaMode: 'opaque',
    usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
  })
  return { canvas, context }
}

/** Sets canvas.width/height only when they change, and the inline % placement (sharpStyle). No reconfigure on resize. */
export function placeSharpCanvas(sharp: SharpCanvas, width: number, height: number,
  style: { left: string; top: string; width: string; height: string }): boolean {
  const { canvas } = sharp
  const resized = canvas.width !== width || canvas.height !== height
  // Each assignment reallocates the canvas's surfaces, even to the same value.
  if (canvas.width !== width) {
    canvas.width = width
  }
  if (canvas.height !== height) {
    canvas.height = height
  }
  Object.assign(canvas.style, style)
  return resized
}

/** Lets the canvas's three surfaces go now, not when the collector gets to it. */
export function releaseSharpCanvas(sharp: SharpCanvas): void {
  sharp.context.unconfigure()
  sharp.canvas.width = 0
  sharp.canvas.height = 0
  sharp.canvas.remove()
}
