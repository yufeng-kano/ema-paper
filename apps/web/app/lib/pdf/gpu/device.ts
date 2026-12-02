/// <reference types="@webgpu/types" />

/**
 * The WebGPU device of the stage 4 renderer (docs/pdf-viewer.md § Stage 4: the WebGPU core): asked for with
 * no options, features or limits, so every limit is WebGPU's default, and watched for its loss.
 */
import type { DeviceInfo } from '../gpu-report'
import { TimedOut, within } from '../probe-draw'
import type { Pipelines } from './pipelines'

export interface Gpu {
  device: GPUDevice
  format: GPUTextureFormat
  pipelines: Pipelines
  maxDim: number
  /**
   * The GPU work of the last job with layers: settles when it is done, or after STEP_TIMEOUT_MS (a lost device may
   * answer nothing). Only one job with layers is on the GPU at a time (docs/pdf-viewer.md § The WebGPU renderer,
   * *Paints and layers*).
   */
  layerWork: Promise<void>
}
export interface Acquired { device: GPUDevice; info: DeviceInfo }

/** navigator.gpu, requestAdapter() and requestDevice() with no options, features or limits, each under within(); never rejects. */
export async function acquireGpu(): Promise<Acquired | { reason: string }> {
  // Absent on a browser without WebGPU, and on any page that is not a secure context, whatever the types say.
  const gpu = navigator.gpu as GPU | undefined
  if (!gpu) {
    return { reason: 'no WebGPU' }
  }
  let started = performance.now()
  let adapter: GPUAdapter | null
  try {
    adapter = await within(gpu.requestAdapter())
  } catch (error) {
    return { reason: error instanceof TimedOut ? 'timed out' : 'no adapter' }
  }
  if (!adapter) {
    return { reason: 'no adapter' }
  }
  const adapterMs = performance.now() - started
  started = performance.now()
  let device: GPUDevice
  try {
    device = await within(adapter.requestDevice())
  } catch (error) {
    if (error instanceof TimedOut) {
      return { reason: 'timed out' }
    }
    return { reason: `no device: ${error instanceof Error ? error.name : String(error)}` }
  }
  const deviceMs = performance.now() - started
  // `info` is missing on a browser that still has only `requestAdapterInfo()`.
  const info = adapter.info as GPUAdapterInfo | undefined
  return {
    device,
    info: {
      vendor: info?.vendor ?? '',
      architecture: info?.architecture ?? '',
      fallback: info?.isFallbackAdapter ?? false,
      format: gpu.getPreferredCanvasFormat(),
      maxTexture: device.limits.maxTextureDimension2D,
      adapterMs,
      deviceMs,
    },
  }
}

/** device.lost -> onLost(reason, message) unless closing(); uncapturederror -> onError(). */
export function watchDevice(device: GPUDevice, closing: () => boolean,
  onLost: (reason: string, message: string) => void, onError: () => void): void {
  // A destroy while the renderer closes is no loss; any other, the loss hook's destroy included, is.
  void device.lost.then(({ reason, message }) => {
    if (!closing()) {
      onLost(reason, message)
    }
  })
  device.addEventListener('uncapturederror', onError)
}
