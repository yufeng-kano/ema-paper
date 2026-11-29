/**
 * The command stream of a draw list (docs/pdf-viewer.md § The WebGPU renderer, *Paints and layers*): the frames being
 * drawn, their pending Draws, and when a pass must end.
 *
 * Original code: it takes Vello's bottom-up rule (git 570f0c4, vello_gpu/src/schedule/mod.rs 26-47) as an idea, and no code.
 */
import type { Box4 } from '../scene/matrix.ts'
import { COMMAND_WORDS, LAYER_FACTOR, LAYER_SLOT, MAX_PASSES, NO_SLOT, Op } from './protocol.ts'

/** An open frame: the target, or a layer being drawn. */
interface Frame {
  /** NO_SLOT, or LAYER_SLOT + its layer. */
  word: number
  width: number
  height: number
  /** Its Draws and Meshes not emitted yet, COMMAND_WORDS each, and one box [x0, y0, x1, y1] per command. */
  pending: number[]
  boxes: number[]
  /** Whether a Frame command of it is in the output: until then its texture has not been cleared. */
  emitted: boolean
  /** Its blend backdrop layer, -1 until its first blend, and that layer's size. */
  backdrop: number
  backdropWidth: number
  backdropHeight: number
}

export class Stream {
  #out: number[] = []
  #layers: number[] = []
  #frames: Frame[]
  #targetBytes: number
  #layerBytes = 0
  #emitted = 0
  #copies = 0

  constructor(width: number, height: number) {
    this.#frames = [{ word: NO_SLOT, width, height, pending: [], boxes: [], emitted: false, backdrop: -1, backdropWidth: 0,
      backdropHeight: 0 }]
    this.#targetBytes = 4 * width * height
  }

  /** The current frame: NO_SLOT for the target, else LAYER_SLOT + its layer. */
  get frame(): number {
    return this.#frames.at(-1)!.word
  }

  /** The current frame's size in its own px. */
  get width(): number {
    return this.#frames.at(-1)!.width
  }

  get height(): number {
    return this.#frames.at(-1)!.height
  }

  /** 4 × w × h over every layer so far, backdrops included. */
  get layerBytes(): number {
    return this.#layerBytes
  }

  get layers(): number {
    return this.#layers.length / 2
  }

  get copies(): number {
    return this.#copies
  }

  /** Frame commands emitted, plus one owed by each open frame. */
  get passes(): number {
    return this.#emitted + this.#frames.length
  }

  /** Whether `bytes` more layer bytes and `passes` more passes stay within LAYER_FACTOR × the target's bytes and MAX_PASSES. */
  fits(bytes: number, passes: number): boolean {
    return this.#layerBytes + bytes <= LAYER_FACTOR * this.#targetBytes && this.passes + passes <= MAX_PASSES
  }

  /**
   * A w × h layer becomes the current frame until `close`. With `init` [x, y], the current frame's box (x, y, w, h) is
   * copied into it first, flushing the current frame's pending pass. Returns its index. The caller checks `fits` first.
   */
  open(w: number, h: number, init: readonly [number, number] | null): number {
    const k = this.#layer(w, h)
    if (init !== null) {
      this.#flush()
      this.#copy(this.frame, k, init[0], init[1], w, h, 0, 0)
    }
    this.#frames.push({ word: LAYER_SLOT + k, width: w, height: h, pending: [], boxes: [], emitted: false, backdrop: -1,
      backdropWidth: 0, backdropHeight: 0 })
    return k
  }

  /** Emits the current frame's pending pass (a clearing one when nothing drew into it) and returns to its parent. */
  close(): void {
    if (this.#frames.length === 1) {
      throw new Error('the stream closes its target only at finish')
    }
    this.#flush()
    this.#frames.pop()
  }

  /** A layer holding a copy of the current frame's box at (0, 0), drawn into by nothing: a knockout backdrop. Flushes the current frame first. */
  copyOut(x: number, y: number, w: number, h: number): number {
    const k = this.#layer(w, h)
    this.#flush()
    this.#copy(this.frame, k, x, y, w, h, 0, 0)
    return k
  }

  /**
   * Appends a Draw of mode 0, 16 or 17 to the current frame's pending pass. It is joined to the previous Draw when that
   * one is in the same frame, ends where this begins, has the same words, and mode 0 or `join` is set.
   * `box` is the instances' box in frame px.
   */
  draw(first: number, count: number, slot: number, filter: number, mask: number, mode: number, backdrop: number,
    box: Readonly<Box4>, join: boolean): void {
    const current = this.#frames.at(-1)!
    if (!this.#joins(current, first, slot, filter, mask, mode, backdrop, join)) {
      current.pending.push(Op.Draw, first, count, slot, filter, mask, mode, backdrop)
      current.boxes.push(box[0], box[1], box[2], box[3])
      return
    }
    this.#extend(current, count, box)
  }

  /**
   * Appends a Draw in blend mode 1-15. When `box` touches a Draw pending in the frame, flushes the pass first. Copies
   * `box` from the frame into the frame's backdrop layer at the same place, growing that layer to cover it. Returns
   * false and appends nothing when that would pass a bound.
   */
  blend(first: number, count: number, slot: number, filter: number, mask: number, mode: number, box: Readonly<Box4>,
    join: boolean): boolean {
    const current = this.#frames.at(-1)!
    // The instances' box may reach past the frame's edge into the last tile; a copy may not.
    const x0 = box[0]
    const y0 = box[1]
    const x1 = Math.min(box[2], current.width)
    const y1 = Math.min(box[3], current.height)
    const backdrop = current.backdrop < 0 ? LAYER_SLOT + this.layers : LAYER_SLOT + current.backdrop
    const joins = this.#joins(current, first, slot, filter, mask, mode, backdrop, join)
    // The Draw this one joins is left out: a joined run reads the backdrop from before the run (N11 in the docs).
    const checked = joins ? current.boxes.length - 4 : current.boxes.length
    let touches = false
    for (let i = 0; i < checked && !touches; i += 4) {
      const b = current.boxes
      touches = x0 < b[i + 2]! && b[i]! < x1 && y0 < b[i + 3]! && b[i + 1]! < y1
    }
    // A copy may read only a frame that its first pass has cleared: the target is white only from then on.
    const flush = touches || !current.emitted
    const width = Math.max(current.backdropWidth, x1)
    const height = Math.max(current.backdropHeight, y1)
    const growth = 4 * (width * height - current.backdropWidth * current.backdropHeight)
    if (!this.fits(growth, flush ? 1 : 0)) {
      return false
    }
    if (flush) {
      this.#flush()
    }
    if (current.backdrop < 0) {
      current.backdrop = this.#layer(width, height)
    } else {
      this.#layers[2 * current.backdrop] = width
      this.#layers[2 * current.backdrop + 1] = height
      this.#layerBytes += growth
    }
    current.backdropWidth = width
    current.backdropHeight = height
    this.#copy(current.word, current.backdrop, x0, y0, x1 - x0, y1 - y0, x0, y0)
    if (!flush && joins) {
      this.#extend(current, count, box)
    } else {
      current.pending.push(Op.Draw, first, count, slot, filter, mask, mode, backdrop)
      current.boxes.push(box[0], box[1], box[2], box[3])
    }
    return true
  }

  /** Appends a Mesh to the current frame, which must be a layer. */
  mesh(first: number, count: number): void {
    const current = this.#frames.at(-1)!
    if (current.word === NO_SLOT) {
      throw new Error('a mesh is drawn into a layer, never into the target')
    }
    current.pending.push(Op.Mesh, first, count, 0, 0, 0, 0, 0)
    // A mesh may cover its whole layer.
    current.boxes.push(0, 0, current.width, current.height)
  }

  /** Closes the target's pass (a clearing one when nothing drew) and returns the exactly sized arrays. Open frames are a bug: it throws. */
  finish(): { commands: Uint32Array<ArrayBuffer>; layers: Uint32Array<ArrayBuffer> } {
    if (this.#frames.length !== 1) {
      throw new Error('the stream finished inside an open layer')
    }
    this.#flush()
    this.#frames.pop()
    return { commands: Uint32Array.from(this.#out), layers: Uint32Array.from(this.#layers) }
  }

  /** A new w × h layer, its bytes charged. */
  #layer(w: number, h: number): number {
    this.#layers.push(w, h)
    this.#layerBytes += 4 * w * h
    return this.#layers.length / 2 - 1
  }

  #copy(from: number, to: number, x: number, y: number, w: number, h: number, dx: number, dy: number): void {
    this.#out.push(Op.Copy, from, LAYER_SLOT + to, x, y, w, h, (dx | dy << 16) >>> 0)
    this.#copies += 1
  }

  /** The current frame's pass, with its pending commands, into the output; nothing when it has emitted one and nothing is pending. */
  #flush(): void {
    const current = this.#frames.at(-1)!
    if (current.emitted && current.pending.length === 0) {
      return
    }
    this.#out.push(Op.Frame, current.word, 0, 0, 0, 0, 0, 0)
    // A loop, not a spread: a frame may hold more pending words than a call takes arguments.
    for (const word of current.pending) {
      this.#out.push(word)
    }
    this.#emitted += 1
    current.emitted = true
    current.pending = []
    current.boxes = []
  }

  /** Whether a Draw with these words joins the frame's last pending command. */
  #joins(current: Frame, first: number, slot: number, filter: number, mask: number, mode: number, backdrop: number,
    join: boolean): boolean {
    const p = current.pending
    const at = p.length - COMMAND_WORDS
    return at >= 0 && (mode === 0 || join) && p[at] === Op.Draw && p[at + 1]! + p[at + 2]! === first && p[at + 3] === slot
      && p[at + 4] === filter && p[at + 5] === mask && p[at + 6] === mode && p[at + 7] === backdrop
  }

  /** Adds `count` instances and `box` to the frame's last pending Draw. */
  #extend(current: Frame, count: number, box: Readonly<Box4>): void {
    const at = current.pending.length - COMMAND_WORDS
    current.pending[at + 2]! += count
    const b = current.boxes
    const i = b.length - 4
    b[i] = Math.min(b[i]!, box[0])
    b[i + 1] = Math.min(b[i + 1]!, box[1])
    b[i + 2] = Math.max(b[i + 2]!, box[2])
    b[i + 3] = Math.max(b[i + 3]!, box[3])
  }
}
