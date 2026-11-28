/// <reference types="@webgpu/types" />

/**
 * Drawing one draw list into one target (docs/pdf-viewer.md § Stage 4: the WebGPU core): a base texture that
 * is read back for the base 2D canvas, or the sharp canvas's current texture. One encoder, one pass and one
 * submit per draw.
 */
import { TimedOut, within } from '../probe-draw'
import { DATA_ROW_BYTES, DATA_TEXTURE_WIDTH, Filter, NO_SLOT, RUN_WORDS, type DrawList } from '../raster/protocol'
import { readbackLayout, unpadRows } from './bytes'
import type { Gpu } from './device'

/** A page's textures by slot (null: no texture), each with its mip count. */
export interface ImageTexture { texture: GPUTexture; width: number; height: number; levels: number }

/**
 * Encodes the one render pass of a draw. Views and bind groups are made here and dropped with the pass
 * (WebKit bug 329399, docs/pdf-viewer.md § Safari); the buffers and textures it makes go into `transient`.
 */
function encodePass(gpu: Gpu, encoder: GPUCommandEncoder, view: GPUTextureView, format: GPUTextureFormat,
  list: DrawList, images: readonly (ImageTexture | null)[], transient: (GPUBuffer | GPUTexture)[]): void {
  const { device, pipelines } = gpu
  const { COPY_DST } = GPUBufferUsage
  const { instances: instanceWords, alphas: alphaBytes, paints: paintWords } = list
  // Never a zero-size buffer: a list with no instance still binds one.
  const instances = device.createBuffer({ size: Math.max(4, instanceWords.byteLength), usage: GPUBufferUsage.VERTEX | COPY_DST })
  device.queue.writeBuffer(instances, 0, instanceWords)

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

  const config = device.createBuffer({ size: 16, usage: GPUBufferUsage.UNIFORM | COPY_DST })
  device.queue.writeBuffer(config, 0, Uint32Array.of(list.width, list.height, 0, 0))
  transient.push(instances, alphas, paints, config)

  const pass = encoder.beginRenderPass({
    colorAttachments: [{ view, loadOp: 'clear', clearValue: { r: 1, g: 1, b: 1, a: 1 }, storeOp: 'store' }],
  })
  pass.setPipeline(pipelines.strip(format))
  pass.setBindGroup(0, device.createBindGroup({
    layout: pipelines.stripLayout,
    entries: [{ binding: 0, resource: alphas.createView() }, { binding: 1, resource: { buffer: config } }],
  }))
  pass.setBindGroup(2, device.createBindGroup({
    layout: pipelines.paintLayout,
    entries: [{ binding: 0, resource: paints.createView() }],
  }))
  pass.setVertexBuffer(0, instances)
  const groups = new Map<number, GPUBindGroup>()
  let bound = -1
  for (let run = 0; run < list.runs.length; run += RUN_WORDS) {
    const first = list.runs[run]!
    const count = list.runs[run + 1]!
    const slot = list.runs[run + 2]!
    const filter = list.runs[run + 3]!
    const image = slot === NO_SLOT ? null : images[slot] ?? null
    // An image whose upload failed is counted missing on the read line, and its runs draw nothing.
    if (slot !== NO_SLOT && !image) {
      continue
    }
    // Filter is 0 or 1, so this is one key per (slot, filter).
    const key = slot * 2 + filter
    if (key !== bound) {
      let group = groups.get(key)
      if (!group) {
        group = device.createBindGroup({
          layout: pipelines.imageLayout,
          entries: [
            { binding: 0, resource: (image?.texture ?? pipelines.blank).createView() },
            { binding: 1, resource: pipelines.samplers[filter === Filter.Linear ? 1 : 0] },
          ],
        })
        groups.set(key, group)
      }
      pass.setBindGroup(1, group)
      bound = key
    }
    pass.draw(4, count, 0, first)
  }
  pass.end()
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
  encodePass(gpu, encoder, texture.createView(), 'rgba8unorm', list, images, transient)
  encoder.copyTextureToBuffer({ texture }, { buffer: readback, bytesPerRow }, [width, height])
  device.queue.submit([encoder.finish()])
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

/** getCurrentTexture, one pass, one submit, in the caller's task. */
export function drawSharp(gpu: Gpu, context: GPUCanvasContext, list: DrawList, images: readonly (ImageTexture | null)[]): void {
  const transient: (GPUBuffer | GPUTexture)[] = []
  const encoder = gpu.device.createCommandEncoder()
  encodePass(gpu, encoder, context.getCurrentTexture().createView(), gpu.format, list, images, transient)
  gpu.device.queue.submit([encoder.finish()])
  destroyAfterWork(gpu.device, transient)
}
