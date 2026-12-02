import { describe, expect, it } from 'vitest'
import { SCENE_VERSION, type PageScene } from '../scene/scene.ts'
import {
  COMMAND_WORDS, commandsError, Comp, COMP_TEXELS, Filter, GRADIENT_TEXELS, IMAGE_TEXELS, isRasterReply, isRasterRequest,
  LAYER_FACTOR, LAYER_SLOT, MAX_PASSES, MAX_TEXTURE_SIDE, MESH_WORDS, MIN_LAYER_SCALE, Mode, NO_SLOT, Op, PaintType,
  replyTransfer, TABLE_TEXELS, type DrawList, type RasterReply,
} from './protocol.ts'

// The guards check shape only, so a scene that is nothing but its version stands for one.
const scene = { version: SCENE_VERSION } as unknown as PageScene

function sceneRequest() {
  return { type: 'scene', reading: 3, scene, ocVisible: new Uint8Array(2), inlineSizes: new Uint32Array([10, 20]) }
}

function regionRequest() {
  return { type: 'region', job: 7, reading: 3, width: 800, height: 600, transform: [2, 0, 0, 2, 0, 0], dpr: 2 }
}

function glyphsRequest() {
  return { type: 'glyphs', ids: ['g_d0_f1_path_A', 'g_d0_f1_path_B'], offsets: Uint32Array.of(0, 3, 7), paths: new Float32Array(7) }
}

function list(): DrawList {
  return { width: 4, height: 4, instances: new Uint32Array(6), alphas: new Uint8Array(65_536), paints: new Uint32Array(16_384),
    commands: new Uint32Array(8), layers: new Uint32Array(2), mesh: new Uint32Array(3) }
}

function drawnReply(): Extract<RasterReply, { type: 'drawn' }> {
  return { type: 'drawn', job: 7, list: list(), notDrawn: new Int32Array([5, 1]),
    stats: { ms: 1, rows: 2, tiles: 3, strips: 4, instances: 1, alphaBytes: 16, glyphs: 2, layers: 1, layerBytes: 16,
      reduced: 0, passes: 2, copies: 0 } }
}

describe('the request guard', () => {
  it('accepts each request', () => {
    expect(isRasterRequest(sceneRequest())).toBe(true)
    expect(isRasterRequest(regionRequest())).toBe(true)
    expect(isRasterRequest({ type: 'drop', reading: 0 })).toBe(true)
    expect(isRasterRequest({ type: 'forget' })).toBe(true)
    expect(isRasterRequest({ ...regionRequest(), width: 1, height: MAX_TEXTURE_SIDE })).toBe(true)
  })

  it('rejects what is not a request', () => {
    expect(isRasterRequest(null)).toBe(false)
    expect(isRasterRequest('scene')).toBe(false)
    expect(isRasterRequest({ type: 'paint', reading: 0 })).toBe(false)
    expect(isRasterRequest({ type: 'drop' })).toBe(false)
  })

  it('rejects ids that are not non-negative safe integers', () => {
    for (const id of [-1, 1.5, Number.NaN, 2 ** 53, '3', undefined]) {
      expect(isRasterRequest({ type: 'drop', reading: id }), String(id)).toBe(false)
      expect(isRasterRequest({ ...regionRequest(), job: id }), String(id)).toBe(false)
    }
  })

  it('rejects a region with a wrong size, transform or pixel ratio', () => {
    const bad = [
      { width: 0 },
      { width: MAX_TEXTURE_SIDE + 1 },
      { height: 0 },
      { height: 10.5 },
      { transform: [2, 0, 0, 2, 0, 0, 0] },
      { transform: [2, 0, 0, 2, 0] },
      { transform: [2, 0, 0, 2, 0, Number.NaN] },
      { transform: [2, 0, 0, 2, 0, Infinity] },
      { transform: new Float64Array([2, 0, 0, 2, 0, 0]) },
      { dpr: Number.NaN },
      { dpr: 0 },
      { dpr: -1 },
      { dpr: Infinity },
      { reading: undefined },
    ]
    for (const change of bad) {
      expect(isRasterRequest({ ...regionRequest(), ...change }), JSON.stringify(change)).toBe(false)
    }
  })

  it('accepts a glyphs request, which needs no reading and ignores one', () => {
    expect(isRasterRequest(glyphsRequest())).toBe(true)
    expect(isRasterRequest({ ...glyphsRequest(), reading: 3 })).toBe(true)
    expect(isRasterRequest({ ...glyphsRequest(), reading: -1 })).toBe(true)
    expect(isRasterRequest({ type: 'glyphs', ids: [], offsets: Uint32Array.of(0), paths: new Float32Array(0) })).toBe(true)
  })

  it('rejects a glyphs request whose offsets do not frame its paths, or whose arrays are of another type', () => {
    const bad = [
      { offsets: Uint32Array.of(0, 3) },
      { offsets: Uint32Array.of(0, 3, 7, 7) },
      { offsets: Uint32Array.of(0, 3, 6) },
      { paths: new Float32Array(8) },
      { paths: new Float64Array(7) },
      { paths: Array.from({ length: 7 }, () => 0) },
      { offsets: Int32Array.of(0, 3, 7) },
      { offsets: [0, 3, 7] },
      { ids: ['g_d0_f1_path_A', 2] },
      { ids: 'g_d0_f1_path_A' },
      { ids: undefined },
    ]
    for (const [i, change] of bad.entries()) {
      expect(isRasterRequest({ ...glyphsRequest(), ...change }), `case ${i}`).toBe(false)
    }
  })

  it('rejects a scene with a wrong version, odd inline sizes or plain arrays', () => {
    expect(isRasterRequest({ ...sceneRequest(), scene: { version: SCENE_VERSION + 1 } })).toBe(false)
    expect(isRasterRequest({ ...sceneRequest(), scene: null })).toBe(false)
    expect(isRasterRequest({ ...sceneRequest(), inlineSizes: new Uint32Array([10, 20, 30]) })).toBe(false)
    expect(isRasterRequest({ ...sceneRequest(), inlineSizes: [10, 20] })).toBe(false)
    expect(isRasterRequest({ ...sceneRequest(), ocVisible: [1, 0] })).toBe(false)
    expect(isRasterRequest({ ...sceneRequest(), ocVisible: new Uint8ClampedArray(2) })).toBe(false)
  })
})

describe('the reply guard', () => {
  it('accepts each reply', () => {
    expect(isRasterReply(drawnReply())).toBe(true)
    expect(isRasterReply({ type: 'failed', job: 0, message: 'Error: too many tiles' })).toBe(true)
  })

  it('rejects a missing or wrong field, and a reply the worker never sends', () => {
    expect(isRasterReply({ type: 'failed', message: 'x' })).toBe(false)
    expect(isRasterReply({ type: 'failed', job: -1, message: 'x' })).toBe(false)
    expect(isRasterReply({ type: 'failed', job: 7 })).toBe(false)
    // The worker always holds the reading of the one job it runs, so there is no reply for a dropped one.
    expect(isRasterReply({ type: 'gone', job: 0 })).toBe(false)
    expect(isRasterReply({ type: 'scene', job: 7 })).toBe(false)
    expect(isRasterReply({ ...drawnReply(), list: null })).toBe(false)
    expect(isRasterReply({ ...drawnReply(), notDrawn: [5, 1] })).toBe(false)
    expect(isRasterReply({ ...drawnReply(), stats: undefined })).toBe(false)
    for (const key of ['instances', 'alphas', 'paints', 'commands', 'layers', 'mesh'] as const) {
      expect(isRasterReply({ ...drawnReply(), list: { ...list(), [key]: Array.from(list()[key]) } }), key).toBe(false)
    }
    expect(isRasterReply({ ...drawnReply(), list: { ...list(), alphas: new Uint32Array(16_384) } })).toBe(false)
  })

  it('rejects a stage 5 list, whose runs stand where the commands, layers and mesh are', () => {
    const { width, height, instances, alphas, paints } = list()
    expect(isRasterReply({ ...drawnReply(), list: { width, height, instances, alphas, paints, runs: new Uint32Array(4) } }))
      .toBe(false)
    for (const key of ['commands', 'layers', 'mesh'] as const) {
      expect(isRasterReply({ ...drawnReply(), list: { ...list(), [key]: undefined, runs: new Uint32Array(4) } }), key).toBe(false)
    }
  })
})

describe('what a reply transfers', () => {
  it('is the seven buffers of a drawn reply, each once', () => {
    const reply = drawnReply()
    const buffers = replyTransfer(reply)
    expect(buffers).toHaveLength(7)
    expect(new Set(buffers).size).toBe(7)
    const { instances, alphas, paints, commands, layers, mesh } = reply.list
    for (const array of [instances, alphas, paints, commands, layers, mesh, reply.notDrawn]) {
      expect(buffers).toContain(array.buffer)
    }
  })

  it('is nothing for a failed reply', () => {
    expect(replyTransfer({ type: 'failed', job: 1, message: 'x' })).toEqual([])
  })
})

describe('the command stream check', () => {
  const T = NO_SLOT
  const L0 = LAYER_SLOT
  const L1 = LAYER_SLOT + 1
  const frame = (f: number) => [Op.Frame, f, 0, 0, 0, 0, 0, 0]
  const draw = (first: number, count: number, slot = NO_SLOT, filter = 0, mask = NO_SLOT, mode = 0, backdrop = NO_SLOT) =>
    [Op.Draw, first, count, slot, filter, mask, mode, backdrop]

  // A layer framed and drawn into, a Copy out of the target, a Mesh, and the target sampling both layers.
  function program(): number[][] {
    return [
      frame(T), draw(0, 1),
      [Op.Copy, T, L1, 2, 2, 4, 4, 0],
      frame(L0), draw(1, 1), [Op.Mesh, 0, 3, 0, 0, 0, 0, 0],
      frame(T), draw(2, 1, L0, Filter.Linear, L1, 3, L1),
    ]
  }

  function streamList(commands: number[][], layers = [8, 8, 4, 4], meshWords = 3 * MESH_WORDS): DrawList {
    return { width: 16, height: 16, instances: new Uint32Array(3 * 6), alphas: new Uint8Array(65_536),
      paints: new Uint32Array(16_384), commands: new Uint32Array(commands.flat()), layers: new Uint32Array(layers),
      mesh: new Uint32Array(meshWords) }
  }

  function changed(change: (commands: number[][]) => void): DrawList {
    const commands = program()
    change(commands)
    return streamList(commands)
  }

  it('accepts a list that frames, draws, copies, meshes and samples layers', () => {
    expect(commandsError(streamList(program()))).toBeNull()
    // Image slots stay below LAYER_SLOT, and every filter and mode word is in range.
    expect(commandsError(changed((c) => { c[7] = draw(2, 1, 5, Filter.Linear | Filter.Repeat, NO_SLOT, Mode.Restore, L1) }))).toBeNull()
    // A Frame with nothing after it is a pass that only clears or loads.
    expect(commandsError(changed((c) => { c.push(frame(L0)) }))).toBeNull()
  })

  it('1: refuses arrays that are not whole', () => {
    expect(commandsError(streamList([...program(), [Op.Frame]]))).toMatch(/^the arrays are not whole/)
    expect(commandsError(streamList(program(), [8, 8, 4, 4, 2]))).toMatch(/^the arrays are not whole/)
    expect(commandsError(streamList(program(), [8, 8, 4, 4], 3 * MESH_WORDS + 1))).toMatch(/^the arrays are not whole/)
    expect(commandsError({ ...streamList(program()), instances: new Uint32Array(3 * 6 + 1) })).toBe('the instances are not whole: 19 words')
    // A data texture is whole rows, at least one: an empty or a short array would make a texture of no height.
    expect(commandsError({ ...streamList(program()), alphas: new Uint8Array(0) })).toMatch(/^alphas holds 0 bytes/)
    expect(commandsError({ ...streamList(program()), alphas: new Uint8Array(65_537) })).toMatch(/^alphas holds 65537 bytes/)
    expect(commandsError({ ...streamList(program()), paints: new Uint32Array(4) })).toMatch(/^paints holds 16 bytes/)
  })

  it('2: refuses a layer side outside 1..MAX_TEXTURE_SIDE', () => {
    expect(commandsError(streamList(program(), [0, 8, 4, 4]))).toBe('layer 0 is 0x8, outside 1..8192')
    expect(commandsError(streamList(program(), [8, MAX_TEXTURE_SIDE + 1, 4, 4]))).toBe('layer 0 is 8x8193, outside 1..8192')
  })

  it('3: refuses an op past Mesh', () => {
    expect(commandsError(changed((c) => { c[7]![0] = 4 }))).toMatch(/^command 7: op 4 is not/)
  })

  it('4: refuses a Draw or a Mesh with no Frame since the last Copy', () => {
    expect(commandsError(changed((c) => { c.splice(3, 0, draw(0, 1)) }))).toMatch(/^command 3: Draw outside a pass/)
    expect(commandsError(changed((c) => { c.unshift([Op.Mesh, 0, 3, 0, 0, 0, 0, 0]) }))).toMatch(/^command 0: Mesh outside a pass/)
  })

  it('5: refuses a Frame that is neither the target nor a layer', () => {
    expect(commandsError(changed((c) => { c[3]![1] = LAYER_SLOT + 2 }))).toMatch(/^command 3: Frame \d+ is neither/)
    expect(commandsError(changed((c) => { c[3]![1] = 5 }))).toMatch(/^command 3: Frame 5 is neither/)
  })

  it('6: refuses a Draw past the instances, or with a filter or mode out of range', () => {
    expect(commandsError(changed((c) => { c[7]![2] = 2 }))).toMatch(/^command 7: Draw of instances 2\.\.4 of 3/)
    expect(commandsError(changed((c) => { c[7]![4] = 4 }))).toMatch(/^command 7: Draw .* filter 4/)
    expect(commandsError(changed((c) => { c[7]![6] = Mode.Restore + 1 }))).toMatch(/^command 7: Draw .* mode 18/)
  })

  it('7: refuses a slot at or above LAYER_SLOT that names no layer', () => {
    expect(commandsError(changed((c) => { c[7]![3] = LAYER_SLOT + 2 }))).toMatch(/^command 7: Draw's slot \d+ names no layer/)
  })

  it('8: refuses a mask that names no layer, a blend or restore without a backdrop layer, and a backdrop on any other mode', () => {
    const refused = /^command 7: Draw of mode \d+ with mask \d+ and backdrop \d+/
    expect(commandsError(changed((c) => { c[7]![5] = LAYER_SLOT + 2 }))).toMatch(refused)
    expect(commandsError(changed((c) => { c[7]![7] = 7 }))).toMatch(refused)
    for (const mode of [1, 15, Mode.Restore]) {
      expect(commandsError(changed((c) => { c[7]![6] = mode }))).toBeNull()
      expect(commandsError(changed((c) => { c[7]![6] = mode; c[7]![7] = NO_SLOT })), String(mode)).toMatch(refused)
    }
    for (const mode of [Mode.SourceOver, Mode.Erase]) {
      expect(commandsError(changed((c) => { c[7]![6] = mode; c[7]![7] = NO_SLOT }))).toBeNull()
      expect(commandsError(changed((c) => { c[7]![6] = mode })), String(mode)).toMatch(refused)
    }
  })

  it('9: refuses a Draw that samples its own frame', () => {
    expect(commandsError(changed((c) => { c[4]![3] = L0 }))).toBe('command 4: Draw samples its own frame')
    expect(commandsError(changed((c) => { c[4]![5] = L0 }))).toBe('command 4: Draw samples its own frame')
    expect(commandsError(changed((c) => { c[4]![6] = 3; c[4]![7] = L0 }))).toBe('command 4: Draw samples its own frame')
  })

  it('10: refuses a Copy between wrong frames or past a frame\'s edge', () => {
    const copy = /^command 2: Copy from/
    expect(commandsError(changed((c) => { c[2]![1] = L1 }))).toMatch(copy)
    expect(commandsError(changed((c) => { c[2]![1] = LAYER_SLOT + 2 }))).toMatch(copy)
    expect(commandsError(changed((c) => { c[2]![2] = NO_SLOT }))).toMatch(copy)
    const edge = /^command 2: Copy of .* passes a frame's edge/
    // Past the target's right edge, then past the 4×4 layer's bottom.
    expect(commandsError(changed((c) => { c[2]![3] = 13 }))).toMatch(edge)
    expect(commandsError(changed((c) => { c[2]![7] = 1 << 16 }))).toMatch(edge)
  })

  it('11: refuses a Mesh past the vertices, or into the target', () => {
    expect(commandsError(changed((c) => { c[5]![2] = 4 }))).toMatch(/^command 5: Mesh of vertices 0\.\.4 of 3/)
    expect(commandsError(changed((c) => { c.push([Op.Mesh, 0, 3, 0, 0, 0, 0, 0]) }))).toBe('command 8: Mesh into the target, not a layer')
  })

  it('12: refuses a list that never frames the target', () => {
    expect(commandsError(streamList([]))).toBe('the target is never framed')
    expect(commandsError(streamList([frame(L0), draw(0, 1)]))).toBe('the target is never framed')
  })
})

describe('the constants the WGSL and the GPU side assume', () => {
  it('holds each value', () => {
    expect(COMMAND_WORDS).toBe(8)
    expect(LAYER_SLOT).toBe(0x4000_0000)
    expect(Op).toEqual({ Draw: 0, Frame: 1, Copy: 2, Mesh: 3 })
    expect(Mode).toEqual({ SourceOver: 0, Erase: 16, Restore: 17 })
    expect(Comp).toEqual({ AlphaMask: 1, LuminosityMask: 2, GrayMask: 4, GrayPaint: 8 })
    expect(PaintType).toEqual({ Solid: 0, LinearGradient: 2, RadialGradient: 3, Image: 6, Mask: 7 })
    expect(Filter).toEqual({ Nearest: 0, Linear: 1, Repeat: 2 })
    expect([IMAGE_TEXELS, GRADIENT_TEXELS, COMP_TEXELS, TABLE_TEXELS, MESH_WORDS]).toEqual([2, 4, 2, 64, 3])
    expect(LAYER_FACTOR).toBe(4)
    expect(MAX_PASSES).toBe(256)
    expect(MIN_LAYER_SCALE).toBe(1 / 8)
  })
})
