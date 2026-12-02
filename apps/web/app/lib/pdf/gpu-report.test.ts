import { describe, expect, it } from 'vitest'
import { deviceLine, eventLine, jobLine, notDrawnLine, readLine } from './gpu-report'
import { NotDrawn } from './raster/protocol'
import { NoteReason } from './scene/scene'

const worker = { ms: 61.4, rows: 576, tiles: 41_000, strips: 30_000, instances: 38_620, alphaBytes: 1_952_000, glyphs: 5433,
  layers: 0, layerBytes: 0, reduced: 0, passes: 1, copies: 0 }

describe('the console lines', () => {
  it('name the device once', () => {
    expect(deviceLine({ vendor: 'apple', architecture: 'metal-3', fallback: false, format: 'bgra8unorm', maxTexture: 8192, adapterMs: 3.04, deviceMs: 12.4 }))
      .toBe('[pdf webgpu] device apple metal-3, fallback no, format bgra8unorm, max texture 8192, adapter 3 ms, device 12 ms')
    expect(deviceLine({ vendor: '', architecture: '', fallback: true, format: 'rgba8unorm', maxTexture: 8192, adapterMs: 0.25, deviceMs: 9.96 }))
      .toBe('[pdf webgpu] device unknown, fallback yes, format rgba8unorm, max texture 8192, adapter 0.3 ms, device 10 ms')
  })

  it('give a page’s reading, with the glyph outlines it sent', () => {
    expect(readLine(3, {
      opListMs: 41.2, adaptMs: 22, slices: 4, longestSliceMs: 9.04, sceneBytes: 355_200,
      cloneMs: 0.19, images: 30, uploadMs: 31.4, longestUploadSliceMs: 9, missing: 0,
      outlines: 140, outlineBytes: 66_400, outlineMs: 0.21,
    })).toBe('[pdf webgpu] read p3: op list 41 ms, adapt 22 ms in 4 slices (longest 9 ms), scene 355 KB, clone 0.2 ms, '
      + '30 images in 31 ms (longest slice 9 ms), 0 missing, 140 new outlines (66 KB) in 0.2 ms')
    // A re-read: the worker holds every outline of the page already.
    expect(readLine(1, {
      opListMs: 2, adaptMs: 1, slices: 1, longestSliceMs: 1, sceneBytes: 4_000,
      cloneMs: 0, images: 1, uploadMs: 3, longestUploadSliceMs: 3, missing: 1,
      outlines: 0, outlineBytes: 0, outlineMs: 0,
    })).toBe('[pdf webgpu] read p1: op list 2 ms, adapt 1 ms in 1 slice (longest 1 ms), scene 4 KB, clone 0 ms, '
      + '1 image in 3 ms (longest slice 3 ms), 1 missing, 0 new outlines (0 KB) in 0 ms')
    expect(readLine(2, {
      opListMs: 30, adaptMs: 12, slices: 2, longestSliceMs: 7, sceneBytes: 120_000,
      cloneMs: 0.5, images: 0, uploadMs: 0, longestUploadSliceMs: 0, missing: 0,
      outlines: 2000, outlineBytes: 2_100_480, outlineMs: 2.44,
    })).toBe('[pdf webgpu] read p2: op list 30 ms, adapt 12 ms in 2 slices (longest 7 ms), scene 120 KB, clone 0.5 ms, '
      + '0 images in 0 ms (longest slice 0 ms), 0 missing, 2000 new outlines (2100 KB) in 2.4 ms')
  })

  it('count what was not drawn in enum order, then the scene’s notes, and say nothing when both are empty', () => {
    const notDrawn = Int32Array.of(40, NotDrawn.GroupLayer, 3, NotDrawn.Shading, 9, NotDrawn.Shading, 52, NotDrawn.GroupLayer, 60, NotDrawn.Shading)
    expect(notDrawnLine(3, notDrawn, Uint8Array.of(NoteReason.ImageMissing)))
      .toBe('[pdf webgpu] not drawn p3: Shading 3, GroupLayer 2; notes: ImageMissing 1')
    expect(notDrawnLine(2, Int32Array.of(7, NotDrawn.Transfer, 5, NotDrawn.Shading), new Uint8Array(0)))
      .toBe('[pdf webgpu] not drawn p2: Shading 1, Transfer 1')
    expect(notDrawnLine(4, new Int32Array(0), Uint8Array.of(NoteReason.UnexpectedOp, NoteReason.FontFailed, NoteReason.UnexpectedOp)))
      .toBe('[pdf webgpu] not drawn p4: notes: FontFailed 1, UnexpectedOp 2')
    expect(notDrawnLine(1, new Int32Array(0), new Uint8Array(0))).toBeNull()
  })

  it('give each job with the glyphs it drew, the base’s read-back and a resized sharp canvas', () => {
    expect(jobLine(3, {
      kind: 'sharp', width: 3840, height: 2304, zoom: 5, worker, mainMs: 2.13, gpuMs: 9.2, readbackMs: null, resized: true,
      heldBytes: 131_400_000,
    })).toBe('[pdf webgpu] job p3 sharp 3840x2304 at 500%: worker 61 ms (38620 instances, 5433 glyphs, 1952 KB alphas), '
      + 'main 2.1 ms, gpu 9.2 ms, resized; held 131 MB')
    expect(jobLine(12, {
      kind: 'base', width: 1230, height: 1590, zoom: 1.25, worker: { ...worker, glyphs: 0 }, mainMs: 0.84, gpuMs: 14,
      readbackMs: 3.33, resized: false, heldBytes: 7_822_800,
    })).toBe('[pdf webgpu] job p12 base 1230x1590 at 125%: worker 61 ms (38620 instances, 0 glyphs, 1952 KB alphas), '
      + 'main 0.8 ms, gpu 14 ms, read-back 3.3 ms; held 7.8 MB')
  })

  // The test above is stage 5's line byte for byte: its worker has no layers.
  it('add a job’s layers, passes and copies inside the worker’s figures', () => {
    const job = { kind: 'sharp', width: 3200, height: 2304, zoom: 3, mainMs: 1.2, gpuMs: 30, readbackMs: null, resized: false,
      heldBytes: 61_000_000 } as const
    expect(jobLine(5, { ...job, worker: { ...worker, layers: 4, layerBytes: 21_200_000, reduced: 1, passes: 9, copies: 2 } }))
      .toBe('[pdf webgpu] job p5 sharp 3200x2304 at 300%: worker 61 ms (38620 instances, 5433 glyphs, 1952 KB alphas, '
        + '4 layers 21 MB, 1 reduced, 9 passes, 2 copies), main 1.2 ms, gpu 30 ms; held 61 MB')
    // `reduced` only when a layer was drawn smaller; each count singular at 1.
    expect(jobLine(2, { ...job, worker: { ...worker, layers: 1, layerBytes: 640_000, reduced: 0, passes: 1, copies: 1 } }))
      .toBe('[pdf webgpu] job p2 sharp 3200x2304 at 300%: worker 61 ms (38620 instances, 5433 glyphs, 1952 KB alphas, '
        + '1 layer 0.6 MB, 1 pass, 1 copy), main 1.2 ms, gpu 30 ms; held 61 MB')
    expect(jobLine(2, { ...job, worker: { ...worker, layers: 2, layerBytes: 12_000_000, reduced: 0, passes: 2, copies: 0 } }))
      .toBe('[pdf webgpu] job p2 sharp 3200x2304 at 300%: worker 61 ms (38620 instances, 5433 glyphs, 1952 KB alphas, '
        + '2 layers 12 MB, 2 passes, 0 copies), main 1.2 ms, gpu 30 ms; held 61 MB')
  })

  it('give each event with its detail', () => {
    expect(eventLine('lost', 'unknown')).toBe('[pdf webgpu] lost: unknown')
    expect(eventLine('recovered', '240 ms')).toBe('[pdf webgpu] recovered: 240 ms')
    expect(eventLine('outlines dropped', '4100 outlines, 33 MB')).toBe('[pdf webgpu] outlines dropped: 4100 outlines, 33 MB')
    expect(eventLine('canvas 2d', 'no adapter after a loss')).toBe('[pdf webgpu] canvas 2d: no adapter after a loss')
  })
})
