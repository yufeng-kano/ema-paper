/**
 * The WebGPU renderer's base and sharp canvas rules (docs/pdf-viewer.md § Stage 4: the WebGPU core,
 * § Canvases): how large the base is, when it is kept on a zoom, which part of the page the sharp canvas
 * covers, when it is drawn again, and the transforms from page space to each canvas's pixels.
 *
 * Ported from pdf.js 6.5.438 (web/pdf_viewer.mjs 5209-5238, 6988-7015, build/pdf.mjs 914-920), Apache-2.0,
 * Copyright 2024 Mozilla Foundation, THIRD_PARTY_NOTICES § 1.
 * Changed: plain functions over rects; the cap shared by visible area; a region in whole device px, stepped down.
 */

import { MOBILE_CANVAS_CAP, type Backing, type CanvasLimits } from './budget'
import type { Rect, Size } from './layout'
import type { Mat6 } from './scene/matrix'

/** pdf.js capCanvasAreaFactor, at half its default of 200 (docs/pdf-viewer.md § Canvases). */
export const SHARP_AREA_FACTOR = 100
/** The base's pixel bound by platform. */
export const BASE_PIXELS = 2_000_000
export const PHONE_BASE_PIXELS = 1_000_000
/** Sharp regions grow and shrink in steps of this many device px, so most redraws keep the canvas's size. */
export const SHARP_STEP = 256

export function basePixels(limits: CanvasLimits): number {
  return limits.cap === MOBILE_CANVAS_CAP ? PHONE_BASE_PIXELS : BASE_PIXELS
}

/** pdf.js onlyCssZoom (V 6988-7015): keep a drawn base when both it and the next are capped, or the backing is the same. */
export function keepsBase(drawn: { width: number; height: number; capped: boolean } | null, next: Backing): boolean {
  return drawn !== null && ((drawn.capped && next.capped) || (drawn.width === next.width && drawn.height === next.height))
}

/** pdf.js OutputScale.capPixels (B 914-920) with SHARP_AREA_FACTOR. */
export function sharpCap(maxPixels: number, screen: { availWidth: number; availHeight: number }, dpr: number): number {
  const winPixels = Math.ceil(screen.availWidth * screen.availHeight * dpr ** 2 * (1 + SHARP_AREA_FACTOR / 100))
  return maxPixels > 0 ? Math.min(maxPixels, winPixels) : winPixels
}

/** The visible page's share of the cap: its visible area's share of the pane's. */
export function pageShare(cap: number, visible: Rect, pane: Size): number {
  return Math.floor((cap * visible.width * visible.height) / (pane.width * pane.height))
}

export interface SharpRegion { scale: number; x: number; y: number; width: number; height: number }

export function sharpRegion(visible: Rect, box: Size, dpr: number, share: number, maxDim: number): SharpRegion | null {
  if (visible.width <= 0 || visible.height <= 0 || share <= 0) {
    return null
  }
  // r: how far the share lets the region grow past the visible part at device resolution (r < 1: it cannot).
  const r = Math.sqrt(share / (visible.width * visible.height * dpr * dpr))
  // One px short of maxDim, because the outward snap below may add a px to the shown part.
  const scale = Math.min(dpr * Math.min(1, r), (maxDim - 1) / visible.width, (maxDim - 1) / visible.height)
  // The page in sharp px may pass maxDim (a page 10560 px tall at 500%); only the canvas may not.
  const pageWidth = Math.ceil(box.width * scale)
  const pageHeight = Math.ceil(box.height * scale)
  // The visible part, snapped outward to whole sharp px, is always inside the region.
  const x0 = Math.floor(visible.left * scale)
  const y0 = Math.floor(visible.top * scale)
  const shownWidth = Math.ceil((visible.left + visible.width) * scale) - x0
  const shownHeight = Math.ceil((visible.top + visible.height) * scale) - y0
  // Rounded DOWN to the step, so the canvas never holds more than the share (plus the two rows and columns
  // the outward snap may add); never smaller than the visible part, never larger than the page or maxDim.
  const grow = Math.max(1, r)
  const width = Math.min(Math.max(shownWidth, SHARP_STEP * Math.floor((visible.width * scale * grow) / SHARP_STEP)), pageWidth, maxDim)
  const height = Math.min(Math.max(shownHeight, SHARP_STEP * Math.floor((visible.height * scale * grow) / SHARP_STEP)), pageHeight, maxDim)
  // The margin is centred on the visible part, and shifted (never shrunk) to stay on the page.
  const x = Math.min(Math.max(0, x0 - Math.floor((width - shownWidth) / 2)), pageWidth - width)
  const y = Math.min(Math.max(0, y0 - Math.floor((height - shownHeight) / 2)), pageHeight - height)
  return { scale, x, y, width, height }
}

/** What a sharp canvas was drawn for: its rect in box CSS px, one of its px in box CSS px, the viewer's zoom scale and the dpr. */
export interface SharpDrawn extends Rect { px: number; scale: number; dpr: number }

/** The rect `region` covers in box CSS px, as drawn at the viewer's zoom `scale` and `dpr`. */
export function sharpDrawn(region: SharpRegion, scale: number, dpr: number): SharpDrawn {
  const s = region.scale
  return { left: region.x / s, top: region.y / s, width: region.width / s, height: region.height / s, px: 1 / s, scale, dpr }
}

/** pdf.js PDFPageDetailView#shouldRenderDifferentArea (V 5209-5238), MOVEMENT_THRESHOLD 0.5. */
export function shouldRedrawSharp(drawn: SharpDrawn | null, visible: Rect, scale: number, dpr: number, box: Size): boolean {
  if (!drawn || drawn.scale !== scale || drawn.dpr !== dpr) {
    return true
  }
  const right = drawn.left + drawn.width
  const bottom = drawn.top + drawn.height
  const visibleRight = visible.left + visible.width
  const visibleBottom = visible.top + visible.height
  if (visible.left < drawn.left || visible.top < drawn.top || visibleRight > right || visibleBottom > bottom) {
    return true
  }
  // (1 + MOVEMENT_THRESHOLD) / MOVEMENT_THRESHOLD with pdf.js's 0.5. A zero pad divides to Infinity or NaN
  // exactly as in pdf.js; the page-edge tests make those harmless.
  const ratio = 3
  const padLeft = visible.left - drawn.left
  const padRight = right - visibleRight
  const padTop = visible.top - drawn.top
  const padBottom = bottom - visibleBottom
  // The ratio recentres a margin, and an axis whose drawn side passes the visible side by under 3 sharp px has
  // none: the outward snap adds under 2, and a 1 px margin cannot be split evenly. Skipping that axis keeps a
  // region sharpRegion has just made for a view from being stale for that same view.
  const across = drawn.width - visible.width >= 3 * drawn.px
  const down = drawn.height - visible.height >= 3 * drawn.px
  return (across && ((drawn.left > 0 && padRight / padLeft > ratio) || (right < box.width && padLeft / padRight > ratio)))
    || (down && ((drawn.top > 0 && padBottom / padTop > ratio) || (bottom < box.height && padTop / padBottom > ratio)))
}

/** Page space (`scene.view`) to the base's backing px. */
export function baseTransform(backing: Backing, view: Size): Mat6 {
  return [backing.width / view.width, 0, 0, backing.height / view.height, 0, 0]
}

/** Page space (`scene.view`) to the region's own px, its top left at the origin. */
export function sharpTransform(region: SharpRegion, box: Size, view: Size): Mat6 {
  return [(region.scale * box.width) / view.width, 0, 0, (region.scale * box.height) / view.height, -region.x, -region.y]
}

/** The sharp canvas's inline left/top/width/height, in % of the box, so a zoom stretches it with the page. */
export function sharpStyle(region: SharpRegion, box: Size): { left: string; top: string; width: string; height: string } {
  const across = region.scale * box.width
  const down = region.scale * box.height
  return {
    left: `${(100 * region.x) / across}%`,
    top: `${(100 * region.y) / down}%`,
    width: `${(100 * region.width) / across}%`,
    height: `${(100 * region.height) / down}%`,
  }
}
