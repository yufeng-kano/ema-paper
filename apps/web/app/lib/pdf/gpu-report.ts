/**
 * The WebGPU renderer's developer console lines (docs/pdf-viewer.md § Stage 4: the WebGPU core, *The
 * console report*; § Stage 5: text; § Stage 6: paints and layers). English, unlocalised: they are printed only
 * under `?pdfRenderer=webgpu`, and carry numbers, feature names and device facts, never PDF text, a file name or a
 * URL.
 */

import { NotDrawn, type RegionStats } from './raster/protocol'
import { REPORT_PREFIX } from './renderer'
import { NoteReason } from './scene/scene'

export interface DeviceInfo { vendor: string; architecture: string; fallback: boolean; format: string; maxTexture: number; adapterMs: number; deviceMs: number }

/**
 * `outlines`, `outlineBytes` and `outlineMs`: the glyph outlines the reading sent the raster worker, their size,
 * and the time packing and posting them took.
 */
export interface ReadFigures { opListMs: number; adaptMs: number; slices: number; longestSliceMs: number; sceneBytes: number;
  cloneMs: number; images: number; uploadMs: number; longestUploadSliceMs: number; missing: number;
  outlines: number; outlineBytes: number; outlineMs: number }

export interface JobFigures { kind: 'base' | 'sharp'; width: number; height: number; zoom: number; worker: RegionStats;
  mainMs: number; gpuMs: number; readbackMs: number | null; resized: boolean; heldBytes: number }

/** At most one decimal under 10, none from 10 up: enough to tell 0.2 ms from 2 ms, no noise on 61 ms. */
function figure(value: number): string {
  return String(value < 10 ? Math.round(value * 10) / 10 : Math.round(value))
}

function counted(count: number, noun: string): string {
  return `${count} ${noun}${count === 1 ? '' : 's'}`
}

export function deviceLine(info: DeviceInfo): string {
  const name = [info.vendor, info.architecture].filter((part) => part !== '').join(' ') || 'unknown'
  return `${REPORT_PREFIX} device ${name}, fallback ${info.fallback ? 'yes' : 'no'}, format ${info.format}, `
    + `max texture ${info.maxTexture}, adapter ${figure(info.adapterMs)} ms, device ${figure(info.deviceMs)} ms`
}

/** `page` from 1. */
export function readLine(page: number, read: ReadFigures): string {
  return `${REPORT_PREFIX} read p${page}: op list ${figure(read.opListMs)} ms, adapt ${figure(read.adaptMs)} ms in `
    + `${counted(read.slices, 'slice')} (longest ${figure(read.longestSliceMs)} ms), scene ${figure(read.sceneBytes / 1000)} KB, `
    + `clone ${figure(read.cloneMs)} ms, ${counted(read.images, 'image')} in ${figure(read.uploadMs)} ms `
    + `(longest slice ${figure(read.longestUploadSliceMs)} ms), ${read.missing} missing, `
    + `${read.outlines} new outlines (${figure(read.outlineBytes / 1000)} KB) in ${figure(read.outlineMs)} ms`
}

/** Null when nothing is listed. Counts by NotDrawn name in enum order, then scene notes by NoteReason name. */
export function notDrawnLine(page: number, notDrawn: Int32Array, notes: Uint8Array): string | null {
  const reasons = new Map<number, number>()
  for (let at = 1; at < notDrawn.length; at += 2) {
    reasons.set(notDrawn[at]!, (reasons.get(notDrawn[at]!) ?? 0) + 1)
  }
  const noted = new Map<number, number>()
  for (const reason of notes) {
    noted.set(reason, (noted.get(reason) ?? 0) + 1)
  }
  const parts: string[] = []
  const drawn = Object.entries(NotDrawn).filter(([, value]) => reasons.has(value)).map(([name, value]) => `${name} ${reasons.get(value)}`)
  if (drawn.length > 0) {
    parts.push(drawn.join(', '))
  }
  const named = Object.entries(NoteReason).filter(([, value]) => noted.has(value)).map(([name, value]) => `${name} ${noted.get(value)}`)
  if (named.length > 0) {
    parts.push(`notes: ${named.join(', ')}`)
  }
  return parts.length > 0 ? `${REPORT_PREFIX} not drawn p${page}: ${parts.join('; ')}` : null
}

/** `page` from 1; `zoom` is the viewer's scale, 1 = 100%. */
export function jobLine(page: number, job: JobFigures): string {
  const readback = job.readbackMs === null ? '' : `, read-back ${figure(job.readbackMs)} ms`
  const { layers, layerBytes, reduced, passes, copies } = job.worker
  // A job without layers keeps stage 5's line.
  const layered = layers === 0 ? '' : `, ${counted(layers, 'layer')} ${figure(layerBytes / 1_000_000)} MB`
    + `${reduced > 0 ? `, ${reduced} reduced` : ''}, ${passes} pass${passes === 1 ? '' : 'es'}, `
    + `${copies} cop${copies === 1 ? 'y' : 'ies'}`
  return `${REPORT_PREFIX} job p${page} ${job.kind} ${job.width}x${job.height} at ${Math.round(job.zoom * 100)}%: `
    + `worker ${figure(job.worker.ms)} ms (${job.worker.instances} instances, ${job.worker.glyphs} glyphs, `
    + `${figure(job.worker.alphaBytes / 1000)} KB alphas${layered}), `
    + `main ${figure(job.mainMs)} ms, gpu ${figure(job.gpuMs)} ms${readback}${job.resized ? ', resized' : ''}; `
    + `held ${figure(job.heldBytes / 1_000_000)} MB`
}

export function eventLine(event: 'lost' | 'recovered' | 'canvas 2d' | 'job failed' | 'gpu errors' | 'outlines dropped', detail: string): string {
  return `${REPORT_PREFIX} ${event}: ${detail}`
}
