/// <reference types="@webgpu/types" />

/**
 * A reading's images as textures (docs/pdf-viewer.md § Stage 4: the WebGPU core): each rgba8unorm and
 * premultiplied with its whole mip chain, uploaded in slices of the main thread. One route per kind of
 * object pdf.js delivers: a bitmap is copied by the queue, an inline image's pixels are written.
 */
import { TimedOut, within } from '../probe-draw'
import { MAX_TEXTURE_SIDE } from '../raster/protocol'
import { mipLevelCount, textureSize } from '../raster/sampling'
import { SLICE_MS, type SliceClock } from '../scene/slice'
import { premultiplyRgba } from './bytes'
import type { Gpu } from './device'
import type { ImageTexture } from './frame'

/** pdf.js's ImageKind.RGBA_32BPP: the kind of every inline image, which the worker forces to RGBA. */
const RGBA_32BPP = 3

export interface UploadSource { slot: number; object: unknown }
/** `ms` and `longestSliceMs` are the slices' wall time, as the adapter's slices count it: a resize awaited in a slice counts in it. */
export interface Uploaded { textures: (ImageTexture | null)[]; ms: number; longestSliceMs: number; missing: number }

/**
 * Sliced by SLICE_MS on `clock`; resolves after the queue has run every copy; stops early (resolving what it has)
 * when `signal` aborts, or when the queue does not answer within STEP_TIMEOUT_MS, which destroys the device.
 */
export async function uploadImages(gpu: Gpu, sources: readonly UploadSource[], slots: number, clock: SliceClock,
  signal: AbortSignal): Promise<Uploaded> {
  const { device, pipelines } = gpu
  const textures: (ImageTexture | null)[] = Array.from({ length: slots }, () => null)
  // Copies made to fit the texture limit; closed once the queue has run the copies from them.
  const resized: ImageBitmap[] = []
  let missing = 0
  let ms = 0
  let longestSliceMs = 0
  let next = 0
  while (next < sources.length && !signal.aborted) {
    const start = clock.now()
    // The mip passes of a slice share one encoder and one submit; the copies are queue operations issued before it.
    const encoder = device.createCommandEncoder()
    do {
      const { slot, object } = sources[next++]!
      let texture: GPUTexture | null = null
      try {
        if (typeof object !== 'object' || object === null) {
          throw new TypeError('not an image')
        }
        const { width, height, bitmap, kind, data } = object as Partial<Record<'width' | 'height' | 'bitmap' | 'kind' | 'data', unknown>>
        if (typeof width !== 'number' || typeof height !== 'number' || !Number.isInteger(width) || !Number.isInteger(height)
          || width < 1 || height < 1) {
          throw new TypeError('not an image')
        }
        const size = textureSize(width, height)
        const levels = mipLevelCount(size.width, size.height)
        texture = device.createTexture({
          size: [size.width, size.height],
          format: 'rgba8unorm',
          mipLevelCount: levels,
          usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT,
        })
        if (bitmap !== undefined) {
          // An image XObject or a mask (opaque black where painted): an ImageBitmap or a VideoFrame. The queue
          // checks the source, and throws for anything else.
          let source = bitmap as ImageBitmap | VideoFrame
          if (size.width !== width || size.height !== height) {
            source = await createImageBitmap(source, { resizeWidth: size.width, resizeHeight: size.height, resizeQuality: 'high' })
            resized.push(source)
          }
          device.queue.copyExternalImageToTexture({ source }, { texture, premultipliedAlpha: true }, [size.width, size.height])
        } else if (kind === RGBA_32BPP && data instanceof Uint8ClampedArray && data.length === 4 * width * height
          && width <= MAX_TEXTURE_SIDE && height <= MAX_TEXTURE_SIDE) {
          device.queue.writeTexture({ texture }, premultiplyRgba(data), { bytesPerRow: 4 * width }, [width, height])
        } else {
          throw new TypeError('not an image')
        }
        for (let level = 1; level < levels; level++) {
          const pass = encoder.beginRenderPass({
            colorAttachments: [{
              view: texture.createView({ baseMipLevel: level, mipLevelCount: 1 }),
              loadOp: 'clear',
              clearValue: { r: 0, g: 0, b: 0, a: 0 },
              storeOp: 'store',
            }],
          })
          pass.setPipeline(pipelines.mip)
          pass.setBindGroup(0, device.createBindGroup({
            layout: pipelines.mipLayout,
            entries: [
              { binding: 0, resource: texture.createView({ baseMipLevel: level - 1, mipLevelCount: 1 }) },
              { binding: 1, resource: pipelines.samplers[1] },
            ],
          }))
          pass.draw(3)
          pass.end()
        }
        textures[slot] = { texture, width: size.width, height: size.height, levels }
      } catch {
        // No second route: the slot stays empty, its runs draw nothing and the read line counts it.
        texture?.destroy()
        missing++
      }
    } while (next < sources.length && clock.now() - start < SLICE_MS)
    device.queue.submit([encoder.finish()])
    const sliceMs = clock.now() - start
    ms += sliceMs
    longestSliceMs = Math.max(longestSliceMs, sliceMs)
    if (next < sources.length) {
      await clock.yield()
    }
  }
  try {
    await within(device.queue.onSubmittedWorkDone())
  } catch (error) {
    if (!(error instanceof TimedOut)) {
      throw error
    }
    // A queue that answers nothing for this long has lost its device. The device is destroyed so the
    // renderer's loss rule runs; that loss drops the reading, and with it what is resolved here.
    device.destroy()
  }
  for (const bitmap of resized) {
    bitmap.close()
  }
  return { textures, ms, longestSliceMs, missing }
}
