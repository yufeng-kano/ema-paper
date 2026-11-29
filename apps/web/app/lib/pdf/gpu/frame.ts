/// <reference types="@webgpu/types" />

/**
 * Drawing one draw list into one target (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The WebGPU renderer,
 * *Paints and layers*): a base texture that is read back for the base 2D canvas, or the sharp canvas's current
 * texture. One encoder and one submit per draw, with one render pass per Frame command of its list.
 */
import { TimedOut, within } from '../probe-draw'
import {
  COMMAND_WORDS, DATA_ROW_BYTES, DATA_TEXTURE_WIDTH, LAYER_SLOT, Mode, NO_SLOT, Op, type DrawList,
} from '../raster/protocol'
import { readbackLayout, unpadRows } from './bytes'
import type { Gpu } from './device'

/** A page's textures by slot (null: no texture), each with its mip count. */
export interface ImageTexture { texture: GPUTexture; width: number; height: number; levels: number }

/**
 * Encodes a whole draw list into `target`, in its command order, layers included (raster/protocol.ts
 * `commandsError` has accepted it). Layers are made at first use, in the target's format so a Copy has one format
 * at both ends. Views and bind groups are made per pass and dropped with it (WebKit bug 329399, docs/pdf-viewer.md
 * § Safari); the buffers and textures it makes go into `transient`.
 */
function encodeFrame(gpu: Gpu, encoder: GPUCommandEncoder, target: GPUTexture, format: GPUTextureFormat,
  list: DrawList, images: readonly (ImageTexture | null)[], transient: (GPUBuffer | GPUTexture)[]): void {
  const { device, pipelines } = gpu
  const set = pipelines.set(format)
  const { COPY_DST } = GPUBufferUsage
  const { instances: instanceWords, alphas: alphaBytes, paints: paintWords, mesh: meshWords } = list
  // Never a zero-size buffer: a list with no instance or vertex still binds one.
  const instances = device.createBuffer({ size: Math.max(4, instanceWords.byteLength), usage: GPUBufferUsage.VERTEX | COPY_DST })
  device.queue.writeBuffer(instances, 0, instanceWords)
  const mesh = device.createBuffer({ size: Math.max(12, meshWords.byteLength), usage: GPUBufferUsage.VERTEX | COPY_DST })
  if (meshWords.length > 0) {
    device.queue.writeBuffer(mesh, 0, meshWords)
  }

  const dataTexture = (rows: number) => device.createTexture({
    size: [DATA_TEXTURE_WIDTH, rows],
    format: 'rgba32uint',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  })
  const alphaRows = alphaBytes.byteLength / DATA_ROW_BYTES
  const paintRows = paintWords.byteLength / DATA_ROW_BYTES
  const alphas = dataTexture(alphaRows)
  const paints = dataTexture(paintRows)
  device.queue.writeTexture({ texture: alphas }, alphaBytes, { bytesPerRow: DATA_ROW_BYTES, rowsPerImage: alphaRows },
    [DATA_TEXTURE_WIDTH, alphaRows])
  device.queue.writeTexture({ texture: paints }, paintWords, { bytesPerRow: DATA_ROW_BYTES, rowsPerImage: paintRows },
    [DATA_TEXTURE_WIDTH, paintRows])
  transient.push(instances, mesh, alphas, paints)

  const count = list.layers.length / 2
  const layers: (GPUTexture | undefined)[] = new Array(count)
  // Indexed by layer, the target last: whether a pass or a Copy has written it, so that its next pass loads.
  const written = new Uint8Array(count + 1)
  const layer = (k: number): GPUTexture => {
    let texture = layers[k]
    if (!texture) {
      texture = device.createTexture({
        size: [list.layers[2 * k]!, list.layers[2 * k + 1]!],
        format,
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_SRC
          | GPUTextureUsage.COPY_DST,
      })
      layers[k] = texture
      transient.push(texture)
    }
    return texture
  }
  // A frame word: NO_SLOT the target, else LAYER_SLOT + k.
  const frameOf = (word: number) => word === NO_SLOT ? { texture: target, k: count } : { texture: layer(word - LAYER_SLOT), k: word - LAYER_SLOT }
  // One [width, height, 0, 0] uniform per frame size.
  const configs = new Map<number, GPUBuffer>()

  const c = list.commands
  let pass: GPURenderPassEncoder | null = null
  let imageGroups = new Map<number, GPUBindGroup>()
  let layerGroups = new Map<string, GPUBindGroup>()
  let boundImage = -1
  let boundLayers = ''
  let boundPipeline: GPURenderPipeline | null = null
  let boundVertex: GPUBuffer | null = null
  for (let i = 0; i < c.length; i += COMMAND_WORDS) {
    const op = c[i]
    if (op === Op.Frame || op === Op.Copy) {
      pass?.end()
      pass = null
    }
    if (op === Op.Frame) {
      const { texture, k } = frameOf(c[i + 1]!)
      // The target is white paper; a layer starts transparent.
      const clearValue = k === count ? { r: 1, g: 1, b: 1, a: 1 } : { r: 0, g: 0, b: 0, a: 0 }
      pass = encoder.beginRenderPass({
        colorAttachments: [{ view: texture.createView(), loadOp: written[k] ? 'load' : 'clear', clearValue, storeOp: 'store' }],
      })
      written[k] = 1
      const key = texture.width * 65_536 + texture.height
      let config = configs.get(key)
      if (!config) {
        config = device.createBuffer({ size: 16, usage: GPUBufferUsage.UNIFORM | COPY_DST })
        device.queue.writeBuffer(config, 0, Uint32Array.of(texture.width, texture.height, 0, 0))
        configs.set(key, config)
        transient.push(config)
      }
      pass.setBindGroup(0, device.createBindGroup({
        layout: pipelines.stripLayout,
        entries: [{ binding: 0, resource: alphas.createView() }, { binding: 1, resource: { buffer: config } }],
      }))
      pass.setBindGroup(2, device.createBindGroup({
        layout: pipelines.paintLayout,
        entries: [{ binding: 0, resource: paints.createView() }],
      }))
      imageGroups = new Map()
      layerGroups = new Map()
      boundImage = -1
      boundLayers = ''
      boundPipeline = null
      boundVertex = null
    } else if (op === Op.Copy) {
      const from = frameOf(c[i + 1]!)
      const to = frameOf(c[i + 2]!)
      const dxdy = c[i + 7]!
      encoder.copyTextureToTexture({ texture: from.texture, origin: [c[i + 3]!, c[i + 4]!] },
        { texture: to.texture, origin: [dxdy & 0xffff, dxdy >>> 16] }, [c[i + 5]!, c[i + 6]!])
      written[to.k] = 1
    } else if (op === Op.Mesh) {
      if (boundPipeline !== set.mesh) {
        pass!.setPipeline(set.mesh)
        boundPipeline = set.mesh
      }
      if (boundVertex !== mesh) {
        pass!.setVertexBuffer(0, mesh)
        boundVertex = mesh
      }
      pass!.draw(c[i + 2]!, 1, c[i + 1]!, 0)
    } else {
      const slot = c[i + 3]!
      const filter = c[i + 4]!
      const mask = c[i + 5]!
      const mode = c[i + 6]!
      const backdrop = c[i + 7]!
      const image = slot === NO_SLOT ? pipelines.blank : slot >= LAYER_SLOT ? layer(slot - LAYER_SLOT) : images[slot]?.texture ?? null
      // An image whose upload failed is counted missing on the read line, and its Draws draw nothing.
      if (image === null) {
        continue
      }
      const pipeline = mode === Mode.SourceOver ? set.over : mode === Mode.Erase ? set.erase : mode === Mode.Restore ? set.restore : set.blend
      if (boundPipeline !== pipeline) {
        pass!.setPipeline(pipeline)
        boundPipeline = pipeline
      }
      if (boundVertex !== instances) {
        pass!.setVertexBuffer(0, instances)
        boundVertex = instances
      }
      // One key per (slot, filter): filter is below 4, and a JS number is exact far past 2^32 * 4.
      const imageKey = slot * 4 + filter
      if (imageKey !== boundImage) {
        let group = imageGroups.get(imageKey)
        if (!group) {
          group = device.createBindGroup({
            layout: pipelines.imageLayout,
            entries: [{ binding: 0, resource: image.createView() }, { binding: 1, resource: pipelines.samplers[filter]! }],
          })
          imageGroups.set(imageKey, group)
        }
        pass!.setBindGroup(1, group)
        boundImage = imageKey
      }
      const layersKey = `${mask}:${backdrop}`
      if (layersKey !== boundLayers) {
        let group = layerGroups.get(layersKey)
        if (!group) {
          group = device.createBindGroup({
            layout: pipelines.layerLayout,
            entries: [
              { binding: 0, resource: (mask === NO_SLOT ? pipelines.blank : layer(mask - LAYER_SLOT)).createView() },
              { binding: 1, resource: (backdrop === NO_SLOT ? pipelines.blank : layer(backdrop - LAYER_SLOT)).createView() },
            ],
          })
          layerGroups.set(layersKey, group)
        }
        pass!.setBindGroup(3, group)
        boundLayers = layersKey
      }
      pass!.draw(4, c[i + 2]!, 0, c[i + 1]!)
    }
  }
  pass?.end()
}

/** Destroys a draw's buffers and textures once the GPU has run it, never at the submit (WebKit may still use them). */
function destroyAfterWork(device: GPUDevice, transient: readonly (GPUBuffer | GPUTexture)[]): void {
  const destroy = () => {
    for (const resource of transient) {
      resource.destroy()
    }
  }
  device.queue.onSubmittedWorkDone().then(destroy, destroy)
}

/**
 * Runs `draw` once no earlier job with layers can still be on the GPU, so the device holds one job's layers at most,
 * and gives what it returns. `draw` submits its job, which replaces `layerWork`, before it returns, or draws nothing.
 * It runs right after the check that passed: several waiters can wake on one settlement, and had the caller drawn
 * after awaiting this, every one of them would have passed the check before the first one's draw replaced `layerWork`.
 */
export async function whenLayersIdle<T>(gpu: Gpu, draw: () => T): Promise<T> {
  for (;;) {
    const work = gpu.layerWork
    await work
    if (work === gpu.layerWork) {
      return draw()
    }
  }
}

/** Draws into a fresh rgba8unorm texture, copies it out in the same encoder, one submit, then maps: the straight RGBA. Null if the device was lost or the map timed out. */
export async function drawBase(gpu: Gpu, list: DrawList, images: readonly (ImageTexture | null)[]): Promise<ImageData | null> {
  const { device } = gpu
  const { width, height } = list
  const texture = device.createTexture({
    size: [width, height],
    format: 'rgba8unorm',
    usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
  })
  const transient: (GPUBuffer | GPUTexture)[] = [texture]
  const { bytesPerRow, size } = readbackLayout(width, height)
  const readback = device.createBuffer({ size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ })
  const encoder = device.createCommandEncoder()
  encodeFrame(gpu, encoder, texture, 'rgba8unorm', list, images, transient)
  encoder.copyTextureToBuffer({ texture }, { buffer: readback, bytesPerRow }, [width, height])
  device.queue.submit([encoder.finish()])
  if (list.layers.length > 0) {
    gpu.layerWork = within(device.queue.onSubmittedWorkDone()).catch(() => undefined)
  }
  destroyAfterWork(device, transient)
  try {
    await within(readback.mapAsync(GPUMapMode.READ))
  } catch (error) {
    // Only a lost device rejects the map here, and on some browsers a lost device answers nothing at all. A map
    // out of time is that loss, so the device is destroyed: the renderer's loss rule runs as for any other, and
    // the caller keeps what it shows.
    if (error instanceof TimedOut) {
      device.destroy()
    }
    readback.destroy()
    return null
  }
  // Every target starts opaque white and the blend keeps alpha at 255, so premultiplied bytes are straight.
  const pixels = unpadRows(new Uint8Array(readback.getMappedRange()), width, height, bytesPerRow)
  readback.unmap()
  readback.destroy()
  return new ImageData(pixels, width, height)
}

/** getCurrentTexture, the list's passes and copies in one encoder, one submit, in the caller's task. */
export function drawSharp(gpu: Gpu, context: GPUCanvasContext, list: DrawList, images: readonly (ImageTexture | null)[]): void {
  const transient: (GPUBuffer | GPUTexture)[] = []
  const encoder = gpu.device.createCommandEncoder()
  encodeFrame(gpu, encoder, context.getCurrentTexture(), gpu.format, list, images, transient)
  gpu.device.queue.submit([encoder.finish()])
  if (list.layers.length > 0) {
    gpu.layerWork = within(gpu.device.queue.onSubmittedWorkDone()).catch(() => undefined)
  }
  destroyAfterWork(gpu.device, transient)
}
