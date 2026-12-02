/**
 * The renderer's developer switch and what a document's renderer changes when it opens (docs/pdf-viewer.md
 * § Stage 7: the memory budget and the default). Every document's open reads this, so it imports nothing.
 */

/**
 * The developer switch, `?pdfRenderer=` exactly one of these. `canvas`: the document is drawn by Canvas 2D and no
 * device is asked for. `webgpu`: what a document does without a switch, with the console report and the hook.
 */
export type RendererSwitch = 'webgpu' | 'canvas' | null

export function readRendererSwitch(search: string): RendererSwitch {
  const value = new URLSearchParams(search).get('pdfRenderer')
  return value === 'webgpu' || value === 'canvas' ? value : null
}

export type RendererOpenOptions = Readonly<{ disableFontFace?: true; useSystemFonts?: false }>

const DEFAULT_OPTIONS: RendererOpenOptions = Object.freeze({})
const WEBGPU_OPTIONS: RendererOpenOptions = Object.freeze({ disableFontFace: true, useSystemFonts: false })

/**
 * getDocument options for a document that has its WebGPU device: glyph outlines in commonObjs (W 34903) for the
 * scene, as the stage 3 check read them; no local font substitution. For a Canvas 2D document, none, so it opens
 * exactly as in stage 1.
 */
export function openOptions(renderer: 'webgpu' | 'canvas2d'): RendererOpenOptions {
  return renderer === 'webgpu' ? WEBGPU_OPTIONS : DEFAULT_OPTIONS
}

/** Every developer console line of the renderer starts with this. */
export const REPORT_PREFIX = '[pdf webgpu]'

/**
 * The one line printed when `?pdfRenderer=webgpu` is on and the document is drawn by Canvas 2D from the start.
 * It lives here rather than with the other console lines because it is printed even when the
 * renderer's own module failed to load.
 */
export function notUsedLine(reason: string): string {
  return `${REPORT_PREFIX} not used: ${reason}`
}
