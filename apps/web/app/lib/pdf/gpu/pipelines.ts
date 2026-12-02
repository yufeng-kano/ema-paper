/// <reference types="@webgpu/types" />

/**
 * The render pipelines of the WebGPU core (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The WebGPU renderer,
 * *Paints and layers*): the five pipelines a draw list's commands pick from, per target format, the mip pass, their
 * bind group layouts, the four samplers and the blank image.
 */
import { TimedOut, within } from '../probe-draw'
import { MESH_WGSL } from './mesh'
import { MIP_WGSL, STRIP_WGSL } from './shaders'

/** By a Draw's mode: source-over, a blend mode, knockout's erase and restore; and a Mesh's. */
export interface StripSet {
  over: GPURenderPipeline
  blend: GPURenderPipeline
  erase: GPURenderPipeline
  restore: GPURenderPipeline
  mesh: GPURenderPipeline
}

export interface Pipelines {
  /** For a target format: the same object when the canvas format is rgba8unorm. */
  set(format: GPUTextureFormat): StripSet
  mip: GPURenderPipeline
  stripLayout: GPUBindGroupLayout
  imageLayout: GPUBindGroupLayout
  /** Visible to VERTEX | FRAGMENT: the fragment shader reads stops, tables and comps. */
  paintLayout: GPUBindGroupLayout
  /** Group 3: binding 0 the mask layer, binding 1 the backdrop, both texture_2d<f32> read with textureLoad. */
  layerLayout: GPUBindGroupLayout
  mipLayout: GPUBindGroupLayout
  /** By a Draw's filter word: nearest, linear, nearest repeat, linear repeat; mipmapFilter 'nearest'. */
  samplers: readonly [GPUSampler, GPUSampler, GPUSampler, GPUSampler]
  /** 1×1 transparent texture bound for a Draw with no image, mask or backdrop (Vello's empty group). */
  blank: GPUTexture
}

/** Premultiplied source-over. */
const over: GPUBlendComponent = { srcFactor: 'one', dstFactor: 'one-minus-src-alpha', operation: 'add' }
/** pdf.js's destination-out of a knockout element's shape. */
const erase: GPUBlendComponent = { srcFactor: 'zero', dstFactor: 'one-minus-src-alpha', operation: 'add' }
/** pdf.js's destination-over of the knockout backdrop under the shape. */
const restore: GPUBlendComponent = { srcFactor: 'one-minus-dst-alpha', dstFactor: 'one', operation: 'add' }

/** One strip instance: the 6 words of raster/protocol.ts's layout, word 5 the comp. */
const stripVertex: GPUVertexBufferLayout = {
  arrayStride: 24,
  stepMode: 'instance',
  attributes: [0, 1, 2, 3, 4, 5].map((i) => ({ shaderLocation: i, offset: 4 * i, format: 'uint32' })),
}

/** One mesh vertex: x and y as f32, then rgba8 (raster/protocol.ts MESH_WORDS). */
const meshVertex: GPUVertexBufferLayout = {
  arrayStride: 12,
  attributes: [{ shaderLocation: 0, offset: 0, format: 'float32x2' }, { shaderLocation: 1, offset: 8, format: 'unorm8x4' }],
}

/** Creates everything inside one validation error scope; rejects with the first error, or when the scope does not answer within STEP_TIMEOUT_MS. */
export async function createPipelines(device: GPUDevice, canvasFormat: GPUTextureFormat): Promise<Pipelines> {
  const { FRAGMENT, VERTEX } = GPUShaderStage
  device.pushErrorScope('validation')
  const stripModule = device.createShaderModule({ code: STRIP_WGSL })
  const meshModule = device.createShaderModule({ code: MESH_WGSL })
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
    entries: [{ binding: 0, visibility: VERTEX | FRAGMENT, texture: { sampleType: 'uint' } }],
  })
  const layerLayout = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: FRAGMENT, texture: { sampleType: 'float' } },
    ],
  })
  const mipLayout = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: FRAGMENT, sampler: { type: 'filtering' } },
    ],
  })
  const stripPipelineLayout = device.createPipelineLayout({ bindGroupLayouts: [stripLayout, imageLayout, paintLayout, layerLayout] })
  // The mesh shader reads only group 0's frame size; binding 0 is declared by the layout and unused, which WebGPU allows.
  const meshPipelineLayout = device.createPipelineLayout({ bindGroupLayouts: [stripLayout] })
  const strip = (format: GPUTextureFormat, entryPoint: string, blend: GPUBlendComponent | null) => device.createRenderPipeline({
    layout: stripPipelineLayout,
    vertex: { module: stripModule, entryPoint: 'vs_main', buffers: [stripVertex] },
    // A blend mode reads its backdrop and writes the result whole, so its pipeline has no blend state.
    fragment: { module: stripModule, entryPoint, targets: [blend ? { format, blend: { color: blend, alpha: blend } } : { format }] },
    primitive: { topology: 'triangle-strip' },
    multisample: { count: 1 },
  })
  const setFor = (format: GPUTextureFormat): StripSet => ({
    over: strip(format, 'fs_over', over),
    blend: strip(format, 'fs_blend', null),
    erase: strip(format, 'fs_erase', erase),
    restore: strip(format, 'fs_restore', restore),
    mesh: device.createRenderPipeline({
      layout: meshPipelineLayout,
      vertex: { module: meshModule, entryPoint: 'vs_mesh', buffers: [meshVertex] },
      fragment: { module: meshModule, entryPoint: 'fs_mesh', targets: [{ format }] },
      primitive: { topology: 'triangle-list' },
      multisample: { count: 1 },
    }),
  })
  // The base and its layers are always rgba8unorm; the sharp canvas and its layers are the browser's preferred format.
  const rgbaSet = setFor('rgba8unorm')
  const canvasSet = canvasFormat === 'rgba8unorm' ? rgbaSet : setFor(canvasFormat)
  const mip = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [mipLayout] }),
    vertex: { module: mipModule, entryPoint: 'vs_main' },
    fragment: { module: mipModule, entryPoint: 'fs_main', targets: [{ format: 'rgba8unorm' }] },
    primitive: { topology: 'triangle-list' },
  })
  // Index = filter word: bit 0 linear, bit 1 repeat (a tiling cell).
  const sampler = (filter: number) => {
    const linear = (filter & 1) !== 0
    const address = (filter & 2) !== 0 ? 'repeat' : 'clamp-to-edge'
    return device.createSampler({
      magFilter: linear ? 'linear' : 'nearest',
      minFilter: linear ? 'linear' : 'nearest',
      mipmapFilter: 'nearest',
      addressModeU: address,
      addressModeV: address,
    })
  }
  const samplers = [sampler(0), sampler(1), sampler(2), sampler(3)] as const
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
    set: (format) => (format === canvasFormat ? canvasSet : rgbaSet),
    mip,
    stripLayout,
    imageLayout,
    paintLayout,
    layerLayout,
    mipLayout,
    samplers,
    blank,
  }
}
