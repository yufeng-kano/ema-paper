/// <reference types="@webgpu/types" />

/**
 * The render pipelines of the WebGPU core (docs/pdf-viewer.md § Stage 4: the WebGPU core): the strip
 * pipeline per target format, the mip pass, their bind group layouts, the two samplers and the blank image.
 */
import { TimedOut, within } from '../probe-draw'
import { MIP_WGSL, STRIP_WGSL } from './shaders'

export interface Pipelines {
  /** One pipeline per target format; the same object when the canvas format is rgba8unorm. */
  strip(format: GPUTextureFormat): GPURenderPipeline
  mip: GPURenderPipeline
  stripLayout: GPUBindGroupLayout
  imageLayout: GPUBindGroupLayout
  paintLayout: GPUBindGroupLayout
  mipLayout: GPUBindGroupLayout
  /** By Filter: nearest, linear; both clamp-to-edge with mipmapFilter 'nearest'. */
  samplers: readonly [GPUSampler, GPUSampler]
  /** 1×1 transparent texture bound for runs without an image (Vello's empty group). */
  blank: GPUTexture
}

/** Premultiplied source-over. */
const over: GPUBlendComponent = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha', operation: 'add' }

/** One strip instance: words 0-4 of raster/protocol.ts's 6-word layout; word 5 is reserved. */
const stripVertex: GPUVertexBufferLayout = {
  arrayStride: 24,
  stepMode: 'instance',
  attributes: [0, 1, 2, 3, 4].map((i) => ({ shaderLocation: i, offset: 4 * i, format: 'uint32' })),
}

/** Creates everything inside one validation error scope; rejects with the first error, or when the scope does not answer within STEP_TIMEOUT_MS. */
export async function createPipelines(device: GPUDevice, canvasFormat: GPUTextureFormat): Promise<Pipelines> {
  const { FRAGMENT, VERTEX } = GPUShaderStage
  device.pushErrorScope('validation')
  const stripModule = device.createShaderModule({ code: STRIP_WGSL })
  const mipModule = device.createShaderModule({ code: MIP_WGSL })
  const stripLayout = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: FRAGMENT, texture: { sampleType: 'uint' } },
      { binding: 1, visibility: VERTEX | FRAGMENT, buffer: { type: 'uniform' } },
    ],
  })
  const imageLayout = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: FRAGMENT, sampler: { type: 'filtering' } },
    ],
  })
  const paintLayout = device.createBindGroupLayout({
    entries: [{ binding: 0, visibility: VERTEX, texture: { sampleType: 'uint' } }],
  })
  const mipLayout = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: FRAGMENT, sampler: { type: 'filtering' } },
    ],
  })
  // Group 3 stays free for the layers of stage 6.
  const stripPipelineLayout = device.createPipelineLayout({ bindGroupLayouts: [stripLayout, imageLayout, paintLayout] })
  const stripFor = (format: GPUTextureFormat) => device.createRenderPipeline({
    layout: stripPipelineLayout,
    vertex: { module: stripModule, entryPoint: 'vs_main', buffers: [stripVertex] },
    fragment: { module: stripModule, entryPoint: 'fs_main', targets: [{ format, blend: { color: over, alpha: over } }] },
    primitive: { topology: 'triangle-strip' },
    multisample: { count: 1 },
  })
  // The base is always drawn into rgba8unorm; the sharp canvas is the browser's preferred format.
  const rgbaStrip = stripFor('rgba8unorm')
  const canvasStrip = canvasFormat === 'rgba8unorm' ? rgbaStrip : stripFor(canvasFormat)
  const mip = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [mipLayout] }),
    vertex: { module: mipModule, entryPoint: 'vs_main' },
    fragment: { module: mipModule, entryPoint: 'fs_main', targets: [{ format: 'rgba8unorm' }] },
    primitive: { topology: 'triangle-list' },
  })
  const samplers = [
    device.createSampler({ magFilter: 'nearest', minFilter: 'nearest', mipmapFilter: 'nearest' }),
    device.createSampler({ magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'nearest' }),
  ] as const
  // A new texture is zero-filled, so this one is transparent without a write.
  const blank = device.createTexture({ size: [1, 1], format: 'rgba8unorm', usage: GPUTextureUsage.TEXTURE_BINDING })
  let error: GPUError | null
  try {
    error = await within(device.popErrorScope())
  } catch (reason) {
    // A device lost while it is made may answer nothing at all; the caller's reason then reads "timed out".
    throw reason instanceof TimedOut ? new Error('timed out') : reason
  }
  if (error) {
    throw new Error(error.message)
  }
  return {
    strip: (format) => (format === canvasFormat ? canvasStrip : rgbaStrip),
    mip,
    stripLayout,
    imageLayout,
    paintLayout,
    mipLayout,
    samplers,
    blank,
  }
}
