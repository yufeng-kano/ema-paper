/// <reference types="@webgpu/types" />

/**
 * The WebGPU device of the stage 4 renderer (docs/pdf-viewer.md § Stage 4: the WebGPU core): asked for with
 * no options, features or limits, so every limit is WebGPU's default, and watched for its loss.
 */
import type { DeviceInfo } from '../gpu-report'
import { STEP_TIMEOUT_MS, TimedOut, within } from './wait'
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

/**
 * navigator.gpu, requestAdapter() and requestDevice() with no options, features or limits, each given `ms`; never
 * rejects. An adapter that draws on the CPU (`isFallbackAdapter`) is no device unless `software` takes it: Canvas 2D
 * draws faster than WebGPU emulated in software.
 */
export async function acquireGpu(software: boolean, ms = STEP_TIMEOUT_MS): Promise<Acquired | { reason: string }> {
  try {
    // Absent on a browser without WebGPU, and on any page that is not a secure context, whatever the types say.
    const gpu = navigator.gpu as GPU | undefined
    if (!gpu) {
      return { reason: 'no WebGPU' }
    }
    let started = performance.now()
    const adapter = await within(gpu.requestAdapter(), ms)
    if (!adapter) {
      return { reason: 'no adapter' }
    }
    const adapterMs = performance.now() - started
    // `info` is missing on a browser that still has only `requestAdapterInfo()`, which had the flag on the adapter.
    const info = adapter.info as GPUAdapterInfo | undefined
    const fallback = info?.isFallbackAdapter ?? (adapter as { isFallbackAdapter?: boolean }).isFallbackAdapter ?? false
    if (fallback && !software) {
      return { reason: 'a software adapter' }
    }
    // Read before the device is made, so a browser that throws here leaves no device behind.
    const format = gpu.getPreferredCanvasFormat()
    started = performance.now()
    const device = await within(adapter.requestDevice(), ms)
    return {
      device,
      info: {
        vendor: info?.vendor ?? '',
        architecture: info?.architecture ?? '',
        fallback,
        format,
        maxTexture: device.limits.maxTextureDimension2D,
        adapterMs,
        deviceMs: performance.now() - started,
      },
    }
  } catch (error) {
    // A step out of time, a device refused, or a browser whose WebGPU throws where the standard does not.
    return { reason: error instanceof TimedOut ? 'timed out' : `no device: ${error instanceof Error ? error.name : String(error)}` }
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
