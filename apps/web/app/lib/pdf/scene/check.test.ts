import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { adaptPage } from './adapter.ts'
import { buildReport, diffGrids, diffText, dilate, GRID, gridFromRecorded, gridFromScene, ORIGIN_TOLERANCE, reportLines,
  type Grid, type GridDiff, type TextDiff } from './check.ts'
import { RENDERER_STAGE } from './coverage.ts'
import { decodeFixture, fixtureInput } from './fixture.ts'
import type { Box4, Mat6 } from './matrix.ts'
import { OPS } from './ops.ts'
import { ClipKind, Flag, GlyphFlag, Kind, NoteReason, SceneBuilder, sceneBytes, type FontRecord, type PageScene } from './scene.ts'

/** One grid cell per point. */
const SQUARE: PageScene['view'] = { width: GRID, height: GRID, transform: [1, 0, 0, -1, 0, GRID] }
/** `page.getViewport({ scale: 1 })`'s transform for SQUARE. */
const SQUARE_VIEW: Mat6 = [1, 0, 0, -1, 0, GRID]
const LETTER: PageScene['view'] = { width: 612, height: 792, transform: [1, 0, 0, -1, 0, 792] }
/** `page.getViewport({ scale: 1 })`'s transform for an unrotated Letter page. */
const LETTER_VIEW: Mat6 = [1, 0, 0, -1, 0, 792]
const AT = { flags: 0, clip: -1, xform: 0 }
const ALL_VISIBLE = new Uint8Array(0)

/** pdf.js's boxes for a list of ops: each an op code, its arguments and the four bytes recorded for it. */
function recordedOps(...ops: [fn: number, args: unknown, box: number[]][]) {
  return { buffer: new Uint8Array(ops.flatMap(([, , box]) => box)).buffer, fnArray: ops.map(([fn]) => fn),
    argsArray: ops.map(([, args]) => args) }
}

/** pdf.js's boxes for filled paths. */
function recorded(...boxes: number[][]) {
  return recordedOps(...boxes.map(fill))
}

function fill(box: number[]): [number, unknown, number[]] {
  return [OPS.constructPath, [OPS.fill, [null], null], box]
}

/** The cells pdf.js recorded, for a scene with no text or groups unless one is given. */
function canvasGrid(boxes: ReturnType<typeof recordedOps>, scene: PageScene = NO_TEXT, ocVisible = ALL_VISIBLE): Grid {
  return gridFromRecorded(boxes, scene, ocVisible, SQUARE_VIEW)
}

/** The covered cells as "x,y", in grid order. */
function cells(grid: Grid | Uint8Array): string[] {
  const out: string[] = []
  ;('cells' in grid ? grid.cells : grid).forEach((v, i) => {
    if (v) out.push(`${i % GRID},${Math.floor(i / GRID)}`)
  })
  return out
}

function grid(...covered: [number, number][]): Grid {
  const g = new Uint8Array(GRID * GRID)
  for (const [x, y] of covered) g[y * GRID + x] = 1
  return { cells: g, skipped: 0 }
}

function fontRecord(kind: FontRecord['kind']): FontRecord {
  return { loadedName: 'F', kind, css: null, vertical: false, remeasure: false, fontMatrix: [0.001, 0, 0, 0.001, 0, 0],
    bbox: null, procs: {} }
}

function path(b: SceneBuilder, box: Box4, flags: number = Flag.Fill, clip = -1): number {
  const row = b.leaf(Kind.Path, 0, { ...AT, flags, clip, fill: b.solid(0) })
  b.setBox(row, box)
  return row
}

/** A clip to a rectangle, its path in the scene's pool as the adapter puts it there. */
function rectClip(b: SceneBuilder, parent: number, box: Box4): number {
  const [d0, d1] = b.path([0, box[0], box[1], 1, box[2], box[1], 1, box[2], box[3], 1, box[0], box[3], 4])
  return b.clips.intern(parent, ClipKind.Path, false, d0, d1, b.xform([1, 0, 0, 1, 0, 0]), `rect:${box.join(',')}`, box)
}

/** A `Text` row of one font, a glyph per entry: its Unicode (empty for none), origin and glyph flags. */
function text(b: SceneBuilder, font: number, flags: number, glyphs: [string, number, number, number?][], box?: Box4): number {
  let first = -1
  for (const [unicode, x, y, glyphFlags = 0] of glyphs) {
    const id = b.glyph({ font, code: 0, x, y, width: 500, unicode: unicode ? b.string(unicode) : -1, flags: glyphFlags })
    if (first < 0) first = id
  }
  const row = b.leaf(Kind.Text, 0, { ...AT, flags, fill: flags & Flag.Fill ? b.solid(0) : -1, d0: first, d1: glyphs.length })
  if (box) b.setBox(row, box)
  return row
}

/** One glyph per character, 6 pt apart on the baseline y = 92. */
function line(chars: string, x = 72): [string, number, number][] {
  return Array.from(chars, (ch, i) => [ch, x + 6 * i, 92])
}

function finished(b: SceneBuilder): PageScene {
  b.markTreeEnd()
  return b.finish()
}

/** A scene with no text, for boxes recorded without a showText. */
const NO_TEXT = finished(new SceneBuilder(0, 's', SQUARE))

describe('the grid of pdf.js’s recorded boxes', () => {
  it('marks min to max, both included, as pdf.js reads a max c as (c + 1) / 256', () => {
    const covered = cells(canvasGrid(recorded([10, 20, 12, 21])))
    expect(covered).toEqual(['10,20', '11,20', '12,20', '10,21', '11,21', '12,21'])
  })

  it('skips EMPTY_BBOX, and covers nothing for a box pdf.js left with its min above its max', () => {
    expect(cells(canvasGrid(recorded([255, 255, 0, 0], [30, 30, 29, 40], [30, 30, 40, 29])))).toEqual([])
  })

  it('is the union of every op, in any order, up to the grid’s last cell', () => {
    const ops = [[0, 0, 1, 1], [253, 254, 255, 255], [1, 1, 2, 1]]
    const forward = canvasGrid(recorded(...ops))
    expect(cells(forward)).toEqual(['0,0', '1,0', '0,1', '1,1', '2,1', '253,254', '254,254', '255,254', '253,255', '254,255',
      '255,255'])
    expect(canvasGrid(recorded(...ops.reverse()))).toEqual(forward)
  })

  it('covers nothing for a page with no ops', () => {
    expect(canvasGrid(recorded())).toEqual({ cells: new Uint8Array(GRID * GRID), skipped: 0 })
  })

  it('reads the drawing ops’ own boxes, not the hulls of their dependents that state ops hold', () => {
    const hull = [0, 0, 100, 100]
    const boxes = recordedOps(
      [OPS.save, null, hull],
      [OPS.dependency, ['g_d0_f1'], hull],
      [OPS.setFillRGBColor, ['#000000'], hull],
      [OPS.beginGroup, [{ bbox: null, matrix: null }], hull],
      [OPS.constructPath, [OPS.stroke, [null], null], [10, 10, 10, 10]],
      [OPS.showText, [[]], [20, 20, 20, 20]],
      [OPS.paintImageXObject, ['img_p0_1', 4, 4], [30, 30, 30, 30]],
      [OPS.paintInlineImageXObject, [{}], [40, 40, 40, 40]],
      [OPS.paintImageMaskXObject, [{}], [50, 50, 50, 50]],
      [OPS.paintSolidColorImageMask, null, [60, 60, 60, 60]],
      [OPS.shadingFill, ['pattern_p0_1'], [70, 70, 70, 70]],
      [OPS.endGroup, [{}], hull],
      [OPS.restore, null, hull],
    )
    const b = new SceneBuilder(0, 's', SQUARE)
    const group = b.open(Kind.Group, 0, AT)
    text(b, b.font(fontRecord('missing')), Flag.Fill, [['A', 20, 20]])
    b.close(group)
    expect(cells(canvasGrid(boxes, finished(b)))).toEqual(['10,10', '20,20', '30,30', '40,40', '50,50', '60,60', '70,70'])
  })

  it('reads no box of a showText whose run pdf.js records as its whole clip box, matching each to its Text row', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const missing = b.font(fontRecord('missing'))
    text(b, b.font(fontRecord('outline')), Flag.Fill, [['A', 10, 10]])
    text(b, missing, Flag.Fill, [['B', 20, 20]])
    text(b, missing, Flag.Fill | Flag.AddToClip, [['C', 30, 30]])
    text(b, missing, Flag.ClipOnly, [['D', 40, 40]])
    const scene = finished(b)
    const showText = (box: number[]): [number, unknown, number[]] => [OPS.showText, [[]], box]
    const boxes = recordedOps(showText([0, 0, 255, 255]), showText([20, 20, 20, 20]), showText([0, 0, 255, 255]),
      showText([0, 0, 255, 255]))
    expect(canvasGrid(boxes, scene)).toEqual({ cells: grid([20, 20]).cells, skipped: 3 })
    // A list with more or fewer showText ops than the scene has Text rows was not the scene's.
    expect(() => canvasGrid(recordedOps(showText([20, 20, 20, 20])), scene)).toThrow()
    expect(() => canvasGrid(boxes)).toThrow()
  })

  it('reads no box of a path that takes a pending clip or ends in n, neither of which draws', () => {
    const boxes = recordedOps(
      [OPS.clip, null, [0, 0, 100, 100]],
      fill([10, 10, 10, 10]),
      [OPS.constructPath, [OPS.endPath, [null], null], [20, 20, 20, 20]],
      fill([30, 30, 30, 30]),
    )
    expect(cells(canvasGrid(boxes))).toEqual(['30,30'])
  })

  it('drops a pending clip at a restore, a form’s bbox and an annotation’s rect, and keeps it past a group’s', () => {
    const page = (between: [number, unknown, number[]]) => cells(canvasGrid(recordedOps([OPS.clip, null, [0, 0, 0, 0]], between,
      fill([30, 30, 30, 30]))))
    expect(page([OPS.restore, null, [0, 0, 0, 0]])).toEqual(['30,30'])
    expect(page([OPS.paintFormXObjectBegin, [null, [0, 0, 10, 10]], [0, 0, 0, 0]])).toEqual(['30,30'])
    expect(page([OPS.paintFormXObjectBegin, [null, null], [0, 0, 0, 0]])).toEqual([])
    const annotation = cells(canvasGrid(recordedOps([OPS.clip, null, [0, 0, 0, 0]],
      [OPS.beginAnnotation, ['1R', [0, 0, 256, 256], [1, 0, 0, 1, 0, 0], [1, 0, 0, 1, 0, 0], false], [0, 0, 0, 0]],
      fill([30, 30, 30, 30]), [OPS.endAnnotation, null, [0, 0, 0, 0]])))
    expect(annotation).toEqual(['30,30'])
    const b = new SceneBuilder(0, 's', SQUARE)
    b.close(b.open(Kind.Group, 0, AT))
    const group = canvasGrid(recordedOps([OPS.clip, null, [0, 0, 0, 0]], [OPS.beginGroup, [{ bbox: null, matrix: null }], [0, 0, 0, 0]],
      fill([30, 30, 30, 30]), [OPS.endGroup, null, [0, 0, 0, 0]]), finished(b))
    expect(cells(group)).toEqual([])
  })

  it('cuts boxes by a group’s bbox and an annotation’s rect, which pdf.js clips its drawing to but not its boxes', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    // The group's CTM is the view's, moved 100 pt right; its matrix moves the bbox 10 pt more.
    b.close(b.open(Kind.Group, 0, { ...AT, xform: b.xform([1, 0, 0, -1, 100, GRID]) }))
    b.close(b.open(Kind.SoftMask, 0, AT))
    const scene = finished(b)
    const boxes = recordedOps(
      [OPS.beginGroup, [{ bbox: [0, 0, 20, 20], matrix: [1, 0, 0, 1, 10, 0] }], [0, 0, 0, 0]],
      fill([0, 200, 255, 255]),
      [OPS.endGroup, null, [0, 0, 0, 0]],
      [OPS.beginGroup, [{ bbox: null, matrix: null }], [0, 0, 0, 0]],
      fill([5, 5, 5, 5]),
      [OPS.endGroup, null, [0, 0, 0, 0]],
      [OPS.beginAnnotation, ['1R', [50, 50, 52, 52], [1, 0, 0, 1, 0, 0], [1, 0, 0, 1, 0, 0], false], [0, 0, 0, 0]],
      fill([0, 0, 255, 255]),
      [OPS.endAnnotation, null, [0, 0, 0, 0]],
    )
    const covered = cells(canvasGrid(boxes, scene))
    // The group's bbox is x 110 to 130 and y 236 to 255 on the page; the annotation's rect y 204 to 206.
    expect(covered.filter((c) => c.endsWith(',236'))).toEqual(Array.from({ length: 21 }, (_, i) => `${110 + i},236`))
    expect(covered).toContain('5,5')
    expect(covered.filter((c) => c.endsWith(',205'))).toEqual(['50,205', '51,205', '52,205'])
    expect(covered).toHaveLength(21 * 20 + 1 + 9)
    // A list with more or fewer groups than the scene has was not the scene's.
    expect(() => canvasGrid(boxes)).toThrow()
  })

  it('reads a path in hidden optional content, and leaves out and counts what a form begun there draws', () => {
    const none: number[] = [0, 0, 0, 0]
    const boxes = recordedOps(
      [OPS.beginMarkedContentProps, ['OC', { id: 'shown' }], none],
      fill([10, 10, 10, 10]),
      [OPS.beginMarkedContentProps, ['OC', { id: 'hidden' }], none],
      [OPS.beginMarkedContent, ['Span'], none],
      fill([20, 20, 20, 20]),
      [OPS.endMarkedContent, null, none],
      [OPS.paintFormXObjectBegin, [[1, 0, 0, 1, 50, 50], null], none],
      fill([30, 30, 30, 30]),
      [OPS.paintFormXObjectBegin, [null, null], none],
      fill([31, 31, 31, 31]),
      [OPS.paintFormXObjectEnd, null, none],
      [OPS.paintFormXObjectEnd, null, none],
      [OPS.endMarkedContent, null, none],
      // A form begun shown applied its matrix, so a path hidden inside it is where pdf.js recorded it.
      [OPS.paintFormXObjectBegin, [null, null], none],
      [OPS.beginMarkedContentProps, ['OC', { id: 'hidden' }], none],
      fill([40, 40, 40, 40]),
      [OPS.endMarkedContent, null, none],
      [OPS.paintFormXObjectEnd, null, none],
      [OPS.endMarkedContent, null, none],
    )
    expect(canvasGrid(boxes, NO_TEXT, new Uint8Array([1, 0, 0]))).toEqual({ cells: grid([10, 10], [20, 20], [40, 40]).cells,
      skipped: 2 })
    expect(canvasGrid(boxes, NO_TEXT, ALL_VISIBLE)).toEqual({ cells: grid([10, 10], [20, 20], [30, 30], [31, 31], [40, 40]).cells,
      skipped: 0 })
  })

  it('leaves out and counts what is drawn under a clip to a path with no points, until a restore of its level', () => {
    const none: number[] = [0, 0, 0, 0]
    const emptyClip = (): [number, unknown, number[]][] => [[OPS.clip, null, none],
      [OPS.constructPath, [OPS.endPath, [new Float32Array([4])], null], none]]
    const page = (...ops: [number, unknown, number[]][]) => canvasGrid(recordedOps(...ops))
    expect(page([OPS.save, null, none], ...emptyClip(), fill([10, 10, 10, 10]), [OPS.save, null, none], fill([11, 11, 11, 11]),
      [OPS.restore, null, none], fill([12, 12, 12, 12]), [OPS.restore, null, none], fill([20, 20, 20, 20])))
      .toEqual({ cells: grid([20, 20]).cells, skipped: 3 })
    // A form's end restores the level its begin saved; a clip set outside any save holds to the page's end.
    expect(page([OPS.paintFormXObjectBegin, [null, null], none], ...emptyClip(), fill([10, 10, 10, 10]),
      [OPS.paintFormXObjectEnd, null, none], fill([20, 20, 20, 20]), ...emptyClip(), fill([30, 30, 30, 30])))
      .toEqual({ cells: grid([20, 20]).cells, skipped: 2 })
    // A clip to a path with points is read as any clip: its path draws nothing, and what follows is read.
    expect(page([OPS.clip, null, none], [OPS.constructPath, [OPS.endPath, [new Float32Array([0, 1, 1, 4])], null], none],
      fill([10, 10, 10, 10]))).toEqual({ cells: grid([10, 10]).cells, skipped: 0 })
  })

  it('reads a box on the page’s edge cells as any other, content drawn in the last 1/256 of the page included', () => {
    expect(canvasGrid(recorded([255, 0, 255, 0], [0, 30, 0, 40]))).toEqual({ cells: grid([255, 0], ...Array.from({ length: 11 },
      (_, i): [number, number] => [0, 30 + i])).cells, skipped: 0 })
  })

  it('refuses boxes recorded for another list', () => {
    expect(() => canvasGrid({ ...recorded([0, 0, 1, 1]), fnArray: [] })).toThrow()
  })
})

describe('the scene’s grid', () => {
  it('quantises a box with pdf.js’s floor and ceil, so it reads as pdf.js would record it', () => {
    const b = new SceneBuilder(0, 's', { width: 512, height: 256, transform: [1, 0, 0, -1, 0, 256] })
    // x in 2 pt cells: floor(10.5) = 10 and ceil(12) = 12; y: floor(20.5) = 20 and ceil(21.2) = 22.
    path(b, [21, 20.5, 24, 21.2])
    expect(gridFromScene(finished(b), ALL_VISIBLE)).toEqual(canvasGrid(recorded([10, 20, 12, 22])))
  })

  it('clamps to the grid as pdf.js’s byte coordinates do', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    path(b, [-10, -10, 300, 0.5])
    const covered = cells(gridFromScene(finished(b), ALL_VISIBLE))
    expect(covered.length).toBe(256 * 2)
    expect(covered.at(-1)).toBe('255,1')
  })

  it('marks leaves, not containers, and nothing out of the page tree', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const form = b.open(Kind.Form, 0, AT)
    b.setBox(form, [0, 0, 100, 100])
    path(b, [10, 10, 11, 11])
    b.close(form)
    b.markTreeEnd()
    const glyph = b.open(Kind.Type3Glyph, 0, AT)
    path(b, [50, 50, 60, 60])
    b.close(glyph)
    expect(cells(gridFromScene(b.finish(), ALL_VISIBLE))).toEqual(['10,10', '11,10', '10,11', '11,11'])
  })

  it('leaves out an inactive row and every row of an inactive container', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const alone = path(b, [10, 10, 11, 10])
    const form = b.open(Kind.Form, 0, AT)
    const group = b.open(Kind.Group, 0, AT)
    path(b, [40, 40, 41, 40])
    b.close(group)
    b.close(form)
    const scene = finished(b)
    expect(cells(gridFromScene(scene, ALL_VISIBLE))).toEqual(['10,10', '11,10', '40,40', '41,40'])
    scene.obj.flags[alone]! &= ~Flag.Active
    scene.obj.flags[form]! &= ~Flag.Active
    expect(gridFromScene(scene, ALL_VISIBLE)).toEqual({ cells: new Uint8Array(GRID * GRID), skipped: 0 })
    scene.obj.flags[form]! |= Flag.Active
    expect(cells(gridFromScene(scene, ALL_VISIBLE))).toEqual(['40,40', '41,40'])
  })

  it('marks only paths in hidden optional content, and leaves out and counts a path under a form there', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const missing = b.font(fontRecord('missing'))
    const oc = b.open(Kind.OptionalContent, 0, { ...AT, d0: b.ocProps({ type: 'OCG', id: '1R' }), d1: 0 })
    path(b, [10, 10, 11, 10])
    b.setBox(b.leaf(Kind.Image, 0, { ...AT, d0: 0, d1: 0 }), [30, 30, 31, 30])
    text(b, missing, Flag.Fill, [['A', 50, 50]], [50, 50, 51, 50])
    const form = b.open(Kind.Form, 0, AT)
    path(b, [60, 60, 61, 60])
    b.setBox(b.leaf(Kind.Shading, 0, { ...AT, d0: 0, d1: 0 }), [70, 70, 71, 70])
    b.close(form)
    b.close(oc)
    // Hidden content inside a form begun shown is where the form put it.
    const shownForm = b.open(Kind.Form, 0, AT)
    const inner = b.open(Kind.OptionalContent, 0, { ...AT, d0: b.ocProps({ type: 'OCG', id: '1R' }), d1: 0 })
    path(b, [90, 90, 91, 90])
    b.close(inner)
    b.close(shownForm)
    const scene = finished(b)
    expect(gridFromScene(scene, new Uint8Array([0, 0]))).toEqual({ cells: grid([10, 10], [11, 10], [90, 90], [91, 90]).cells,
      skipped: 1 })
    const all = ['10,10', '11,10', '30,30', '31,30', '50,50', '51,50', '60,60', '61,60', '70,70', '71,70', '90,90', '91,90']
    expect(cells(gridFromScene(scene, new Uint8Array([1, 1])))).toEqual(all)
    // Props the check was given no visibility for are drawn.
    expect(cells(gridFromScene(scene, ALL_VISIBLE))).toEqual(all)
  })

  it('marks a soft mask’s content and a transparent paint, as pdf.js records both', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const mask = b.open(Kind.SoftMask, 0, { ...AT, d0: 1, d1: 0 })
    path(b, [10, 10, 11, 10])
    b.close(mask)
    b.setBox(b.leaf(Kind.Path, 0, { ...AT, flags: Flag.Fill, fill: b.transparent() }), [30, 30, 31, 30])
    expect(cells(gridFromScene(finished(b), ALL_VISIBLE))).toEqual(['10,10', '11,10', '30,30', '31,30'])
  })

  it('leaves out and counts each run pdf.js records as its whole clip box: an outline font’s, or one that adds to the clip', () => {
    for (const [kind, flags] of [['outline', Flag.Fill], ['outline', Flag.Invisible], ['missing', Flag.Fill | Flag.AddToClip],
      ['missing', Flag.ClipOnly]] as const) {
      const b = new SceneBuilder(0, 's', SQUARE)
      text(b, b.font(fontRecord(kind)), flags, [['A', 10, 10]], [10, 10, 11, 10])
      expect(gridFromScene(finished(b), ALL_VISIBLE)).toEqual({ cells: new Uint8Array(GRID * GRID), skipped: 1 })
    }
  })

  it('marks a run of a font without outlines by its box, and nothing when invisible', () => {
    for (const kind of ['missing', 'type3', 'invalid', 'failed'] as const) {
      const b = new SceneBuilder(0, 's', SQUARE)
      const font = b.font(fontRecord(kind))
      text(b, font, Flag.Fill, [['A', 10, 10]], [10, 10, 11, 10])
      text(b, font, Flag.Invisible, [['B', 30, 30]], [30, 30, 31, 30])
      expect(cells(gridFromScene(finished(b), ALL_VISIBLE))).toEqual(['10,10', '11,10'])
    }
  })

  it('leaves out and counts a Type 3 run whose glyph procedures paint a group, which pdf.js records uncut by its bbox', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const plain = b.font(fontRecord('type3'))
    const grouped = b.font(fontRecord('type3'))
    text(b, plain, Flag.Fill, [['A', 10, 10]], [10, 10, 11, 10])
    text(b, grouped, Flag.Fill, [['B', 30, 30]], [30, 30, 31, 30])
    b.markTreeEnd()
    const glyph = b.open(Kind.Type3Glyph, 0, AT)
    path(b, [0, 0, 1, 1])
    b.close(glyph)
    const groupGlyph = b.open(Kind.Type3Glyph, 0, AT)
    b.close(b.open(Kind.Group, 0, AT))
    b.close(groupGlyph)
    const scene = b.finish()
    scene.fonts[plain]!.procs = { g0: glyph }
    scene.fonts[grouped]!.procs = { g0: glyph, g1: groupGlyph }
    expect(gridFromScene(scene, ALL_VISIBLE)).toEqual({ cells: grid([10, 10], [11, 10]).cells, skipped: 1 })
    const showText = (box: number[]): [number, unknown, number[]] => [OPS.showText, [[]], box]
    expect(canvasGrid(recordedOps(showText([10, 10, 11, 10]), showText([0, 0, 255, 255])), scene))
      .toEqual({ cells: grid([10, 10], [11, 10]).cells, skipped: 1 })
  })

  it('marks a row under a text clip by the clip above it, as pdf.js cuts its box by none', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const rect = rectClip(b, -1, [100, 100, 200, 200])
    const textClip = b.clips.intern(rect, ClipKind.Text, false, 0, 1, -1, 'text', [110, 110, 120, 120])
    const inner = rectClip(b, textClip, [0, 0, 255, 255])
    path(b, [110, 110, 120, 120], Flag.Fill, inner)
    const covered = cells(gridFromScene(finished(b), ALL_VISIBLE))
    expect([covered.length, covered[0], covered.at(-1)]).toEqual([101 * 101, '100,100', '200,200'])
    const alone = new SceneBuilder(0, 's', SQUARE)
    path(alone, [10, 10, 20, 20], Flag.Fill, alone.clips.intern(-1, ClipKind.Text, false, 0, 1, -1, 'text', [10, 10, 20, 20]))
    expect(cells(gridFromScene(finished(alone), ALL_VISIBLE))).toHaveLength(GRID * GRID)
  })

  it('leaves out and counts a row under a clip to a path with no points, and marks the rest of the page', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    // `h W n`: the path is a closePath alone.
    const [d0, d1] = b.path([4])
    const none = b.clips.intern(-1, ClipKind.Path, false, d0, d1, 0, 'none', [Infinity, Infinity, -Infinity, -Infinity])
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, none, [10, 10, 20, 20]))
    path(b, [100, 100, 101, 100])
    expect(gridFromScene(finished(b), ALL_VISIBLE)).toEqual({ cells: grid([100, 100], [101, 100]).cells, skipped: 1 })
  })

  it('marks a row its clip cuts away by the clip’s box clamped onto the page, when the clip lies wholly off the page', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    // Off the right edge and above the top: pdf.js's box clamps to the corner cell.
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, -1, [300, -20, 310, -10]))
    // Off the left edge, across y 30 to 40.
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, -1, [-50, 30, -40, 40]))
    // On the page and apart from the row, which pdf.js then records min above max.
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, -1, [100, 100, 110, 110]))
    expect(cells(gridFromScene(finished(b), ALL_VISIBLE))).toEqual(['255,0',
      ...Array.from({ length: 11 }, (_, i) => `0,${30 + i}`)])
  })

  it('marks the edge cells by the clips’ box with no test for empty, when an off-page clip meets one on the page', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    const page = rectClip(b, -1, [0, 0, 256, 256])
    // The page, then off the right and above the top: x 300 to 256 and y 0 to -10 clamp to the corner cell.
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, page, [300, -20, 310, -10]))
    // The page, then off the left: x 0 to -40 clamps to column 0, across y 30 to 40.
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, rectClip(b, page, [-50, 30, -40, 40]))
    // Off the right, the page, then a clip on the page: x 300 to 110, inside out across the page, marks nothing.
    const right = rectClip(b, rectClip(b, rectClip(b, -1, [300, 100, 310, 110]), [0, 0, 256, 256]), [100, 100, 110, 110])
    path(b, [Infinity, Infinity, -Infinity, -Infinity], Flag.Fill, right)
    expect(cells(gridFromScene(finished(b), ALL_VISIBLE))).toEqual(['255,0',
      ...Array.from({ length: 11 }, (_, i) => `0,${30 + i}`)])
  })

  it('marks nothing for a run with no glyphs', () => {
    const b = new SceneBuilder(0, 's', SQUARE)
    b.font(fontRecord('outline'))
    b.leaf(Kind.Text, 0, { ...AT, flags: Flag.Fill, d0: -1, d1: 0 })
    expect(cells(gridFromScene(finished(b), ALL_VISIBLE))).toEqual([])
  })
})

describe('dilate', () => {
  it('widens each cell to its eight neighbours, inside the grid', () => {
    expect(cells(dilate(grid([5, 5]).cells))).toEqual(['4,4', '5,4', '6,4', '4,5', '5,5', '6,5', '4,6', '5,6', '6,6'])
    expect(cells(dilate(grid([0, 0], [255, 255]).cells))).toEqual(['0,0', '1,0', '0,1', '1,1', '254,254', '255,254', '254,255',
      '255,255'])
  })
})

describe('the grid difference', () => {
  it('counts each side’s cells against the other side widened by a cell, and carries what each left unread', () => {
    expect(diffGrids({ ...grid([10, 10]), skipped: 2 }, { ...grid([11, 11]), skipped: 3 }, SQUARE)).toEqual({ canvasCells: 1,
      sceneCells: 1, canvasOnly: 0, sceneOnly: 0, canvasOnlyBoxes: [], canvasSkipped: 2, sceneSkipped: 3 })
    const diff = diffGrids(grid([10, 10], [11, 10]), grid([12, 11]), SQUARE)
    expect([diff.canvasCells, diff.sceneCells, diff.canvasOnly, diff.sceneOnly]).toEqual([2, 1, 1, 0])
  })

  it('gives canvas-only cells as page-space boxes, a row’s runs merged down while they line up', () => {
    const canvas: [number, number][] = []
    for (let y = 20; y <= 23; y++) for (let x = 10; x <= 12; x++) canvas.push([x, y])
    canvas.push([100, 50], [101, 50], [30, 60], [31, 60], [32, 60], [30, 61])
    const diff = diffGrids(grid(...canvas), grid(), { width: 512, height: 256 })
    expect(diff.canvasOnly).toBe(12 + 2 + 4)
    expect(diff.canvasOnlyBoxes).toEqual([[20, 20, 26, 24], [200, 50, 204, 51], [60, 60, 66, 61], [60, 61, 62, 62]])
  })

  it('keeps at most 16 boxes, and counts every cell', () => {
    const canvas = Array.from({ length: 20 }, (_, k): [number, number] => [10 * k, 5])
    const diff = diffGrids(grid(...canvas), grid(), SQUARE)
    expect(diff.canvasOnly).toBe(20)
    expect(diff.canvasOnlyBoxes).toHaveLength(16)
  })
})

describe('the text difference', () => {
  it('is equal when the characters match with whitespace removed, and compares each item’s origin', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('missing')), Flag.Fill, [['H', 72, 92], ['i', 80, 92], [' ', 85, 92], ['t', 90, 92], ['o', 96, 92]])
    const diff = diffText(finished(b), [
      { str: 'Hi ', transform: [12, 0, 0, 12, 72, 700] },
      { str: '', transform: [1, 0, 0, 1, 0, 0] },
      { str: 't\no', transform: [12, 0, 0, 12, 90, 700] },
    ], LETTER_VIEW)
    expect(diff).toEqual({ sceneChars: 4, contentChars: 4, firstMismatch: -1, context: null, originsCompared: 2,
      originsOff: 0, maxOriginError: 0, offPage: { scene: 0, content: 0 }, unordered: 0 })
  })

  it('skips accents, annotations, inactive rows and rows out of the tree, and keeps a glyph’s characters together', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    const font = b.font(fontRecord('outline'))
    text(b, font, Flag.Fill, [['fi', 72, 92], ['´', 72, 85, GlyphFlag.Accent], ['n', 84, 92]])
    const annotation = b.open(Kind.Annotation, 0, { ...AT, d0: b.string('7R'), d1: 0 })
    text(b, font, Flag.Fill, [['X', 300, 92]])
    b.close(annotation)
    const inactive = text(b, font, Flag.Fill, [['Y', 300, 200]])
    // Invisible text is still the page's text.
    text(b, font, Flag.Invisible, [['z', 300, 300]])
    b.markTreeEnd()
    const glyph = b.open(Kind.Type3Glyph, 0, AT)
    text(b, font, Flag.Fill, [['Z', 0, 0]])
    b.close(glyph)
    const scene = b.finish()
    scene.obj.flags[inactive]! &= ~Flag.Active
    const diff = diffText(scene, [{ str: 'fin', transform: [12, 0, 0, 12, 72, 700] }, { str: 'z', transform: [1, 0, 0, 1, 300, 492] }],
      LETTER_VIEW)
    expect(diff.firstMismatch).toBe(-1)
    expect([diff.sceneChars, diff.originsCompared, diff.originsOff]).toEqual([4, 2, 0])
  })

  it('leaves out a glyph that is a format mark, and one off the page but for a zero-width mark, as getTextContent does', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    const font = b.font(fontRecord('missing'))
    text(b, font, Flag.Fill, [['x', 72, 92], ['­', 78, 92], ['y', 84, 92], ['o', 700, 92], ['u', 72, -1], ['́', 72, 800],
      ['t', 612, 792]])
    const diff = diffText(finished(b), [{ str: 'xýt', transform: [1, 0, 0, 1, 72, 700] }], LETTER_VIEW)
    expect([diff.firstMismatch, diff.sceneChars, diff.offPage]).toEqual([-1, 4, { scene: 2, content: 0 }])
  })

  it('leaves out the first character of an item that starts off the page, which pdf.js kept for its advance', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    // The scene leaves out the glyph at x -3; pdf.js keeps it, as its advance reaches the page.
    text(b, b.font(fontRecord('missing')), Flag.Fill, [['a', -3, 92], ['b', 3, 92], ['c', 9, 92]])
    const diff = diffText(finished(b), [{ str: 'abc', transform: [1, 0, 0, 1, -3, 700] }], LETTER_VIEW)
    expect([diff.firstMismatch, diff.offPage, diff.originsCompared]).toEqual([-1, { scene: 1, content: 1 }, 0])
  })

  it('compares an item that holds a right-to-left character without its order, which pdf.js’s bidi changes', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('missing')), Flag.Fill, line('אבאבxyz'))
    const scene = finished(b)
    const diff = diffText(scene, [{ str: 'xyzבאבא', transform: [1, 0, 0, 1, 72, 700] }], LETTER_VIEW)
    expect([diff.firstMismatch, diff.unordered, diff.originsCompared, diff.originsOff]).toEqual([-1, 1, 1, 0])
    // Another character in it is still a difference.
    expect(diffText(scene, [{ str: 'xyzבאבב', transform: [1, 0, 0, 1, 72, 700] }], LETTER_VIEW).firstMismatch).toBe(0)
  })

  it('finds the first difference, with 20 characters on each side', () => {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJ'
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('outline')), Flag.Fill, line(chars))
    const scene = finished(b)
    const content = `${chars.slice(0, 30)}#${chars.slice(31)}`
    const diff = diffText(scene, [{ str: content, transform: [12, 0, 0, 12, 72, 700] }], LETTER_VIEW)
    expect(diff.firstMismatch).toBe(30)
    expect(diff.context).toEqual({ scene: chars.slice(10, 50), content: content.slice(10, 50) })
  })

  it('differs when one glyph lost its Unicode, and when one side is the start of the other', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('outline')), Flag.Fill, line('abcd'))
    const scene = finished(b)
    expect(diffText(scene, [{ str: 'abcde', transform: [1, 0, 0, 1, 72, 700] }], LETTER_VIEW).firstMismatch).toBe(4)
    scene.glyphs.unicode[1] = -1
    const diff = diffText(scene, [{ str: 'abcd', transform: [1, 0, 0, 1, 72, 700] }], LETTER_VIEW)
    expect(diff.firstMismatch).toBe(1)
    expect(diff.context).toEqual({ scene: 'acd', content: 'abcd' })
  })

  it('counts an origin farther than the tolerance and keeps the largest error', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('outline')), Flag.Fill, line('abc'))
    const diff = diffText(finished(b), [
      { str: 'a', transform: [1, 0, 0, 1, 72 + ORIGIN_TOLERANCE / 2, 700] },
      { str: 'b', transform: [1, 0, 0, 1, 78, 702] },
      { str: 'c', transform: [1, 0, 0, 1, 84, 700] },
    ], LETTER_VIEW)
    expect([diff.originsCompared, diff.originsOff, diff.maxOriginError]).toEqual([3, 1, 2])
  })

  it('compares no origin of a vertical font, whose text content gives the pen, not the glyph’s vertical origin', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    const vertical = b.font({ ...fontRecord('missing'), vertical: true })
    // pdf.js draws each vertical glyph at the pen plus (-vmetric[1], vmetric[2]) in text space.
    text(b, vertical, Flag.Fill, [['あ', 192, 34.08], ['い', 192, 50.08]])
    text(b, b.font(fontRecord('outline')), Flag.Fill, line('ab'))
    const diff = diffText(finished(b), [
      { str: 'あい', transform: [16, 0, 0, 16, 200, 772] },
      { str: 'ab', transform: [1, 0, 0, 1, 72, 700] },
    ], LETTER_VIEW)
    expect([diff.firstMismatch, diff.originsCompared, diff.originsOff]).toEqual([-1, 1, 0])
  })

  it('compares no origin of a Type 3 font whose matrix translates, which pdf.js draws its glyphs away from the pen by', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    const moved = b.font({ ...fontRecord('type3'), fontMatrix: [0.002, 0, 0, 0.001, 0.1, 0.2] })
    // At 20 pt the glyph is drawn (2, 4) pt from the pen.
    text(b, moved, Flag.Fill, [['a', 74, 88]])
    text(b, b.font(fontRecord('type3')), Flag.Fill, [['b', 100, 92]])
    const diff = diffText(finished(b), [{ str: 'a', transform: [20, 0, 0, 20, 72, 700] }, { str: 'b', transform: [20, 0, 0, 20, 100, 700] }],
      LETTER_VIEW)
    expect([diff.firstMismatch, diff.originsCompared, diff.originsOff]).toEqual([-1, 1, 0])
  })

  it('compares no origin past the first difference, nor one of an item that starts with whitespace', () => {
    const b = new SceneBuilder(0, 's', LETTER)
    text(b, b.font(fontRecord('outline')), Flag.Fill, line('abcd'))
    const diff = diffText(finished(b), [
      { str: ' a', transform: [1, 0, 0, 1, 500, 0] },
      { str: 'b', transform: [1, 0, 0, 1, 78, 700] },
      { str: 'X', transform: [1, 0, 0, 1, 84, 700] },
      { str: 'd', transform: [1, 0, 0, 1, 90, 700] },
    ], LETTER_VIEW)
    expect([diff.firstMismatch, diff.originsCompared, diff.originsOff]).toEqual([2, 1, 0])
  })
})

describe('the report', () => {
  const stats = { slices: 1, totalMs: 3.14, longestMs: 3.14 }
  const grid0: GridDiff = { canvasCells: 18311, sceneCells: 18904, canvasOnly: 0, sceneOnly: 593, canvasOnlyBoxes: [],
    canvasSkipped: 120, sceneSkipped: 121 }
  const text0: TextDiff = { sceneChars: 28772, contentChars: 28772, firstMismatch: -1, context: null, originsCompared: 1410,
    originsOff: 0, maxOriginError: 0.2149, offPage: { scene: 0, content: 0 }, unordered: 0 }

  function page() {
    const b = new SceneBuilder(14, 'stamp', LETTER)
    b.opCounts[OPS.constructPath] = 2
    b.opCounts[OPS.showText] = 1
    b.opCounts[OPS.save] = 3
    path(b, [0, 0, 10, 10])
    path(b, [0, 0, 10, 10], Flag.Stroke)
    const group = b.open(Kind.Group, 0, AT)
    text(b, b.font(fontRecord('outline')), Flag.Fill, line('abc'))
    b.close(group)
    b.leaf(Kind.Image, 0, { ...AT, d0: 0, d1: 0 })
    return b
  }

  it('says what the page holds, what a later stage draws, and how it compares, in the sample’s lines', () => {
    const scene = finished(page())
    const report = buildReport({ scene, stats, renderMs: 328.4, grid: grid0, text: text0, rendererStage: 4 })
    expect(report).toMatchObject({ page: 14, stamp: 'stamp', ops: 6, rows: 5, glyphs: 3, verdict: 'match',
      byKind: { Path: 2, Text: 1, Image: 1, Group: 1 }, pending: { glyph: 3, group: 1 }, notDrawn: {} })
    expect(reportLines(report)).toEqual([
      `page 15 · 6 ops · 5 rows · 3 glyphs · ${(sceneBytes(scene) / 1024).toFixed(1)} KB · adapter 3.1 ms in 1 slice (longest 3.1 ms) · render 328 ms`,
      'kinds: Path 2, Text 1, Image 1, Group 1',
      'pending (drawn from a later stage): glyph 3 (5), group 1 (6)',
      'not drawn: none',
      'grid: canvas 18311 cells, scene 18904, canvas-only 0, scene-only 593; not read: 120 ops, 121 rows',
      'text: 28772 chars, equal; origins 1410 compared, 0 off (max 0.21 pt)',
      'verdict: match',
    ])
  })

  it('says how much text was left out off the page and how many items were compared without order', () => {
    const report = buildReport({ scene: finished(page()), stats, renderMs: null, grid: grid0,
      text: { ...text0, offPage: { scene: 7, content: 1 }, unordered: 2 }, rendererStage: 3 })
    expect(reportLines(report)[5]).toBe('text: 28772 chars, equal; origins 1410 compared, 0 off (max 0.21 pt); off the page: scene 7, '
      + 'content 1; right-to-left items unordered: 2')
  })

  it('counts every feature after the renderer’s stage as pending', () => {
    const report = buildReport({ scene: finished(page()), stats, renderMs: null, grid: grid0, text: text0, rendererStage: 3 })
    expect(report.pending).toEqual({ fill: 1, stroke: 1, image: 1, glyph: 3, group: 1 })
    expect(reportLines(report)[2]).toBe(
      'pending (drawn from a later stage): fill 1 (4), stroke 1 (4), image 1 (4), glyph 3 (5), group 1 (6)')
    expect(reportLines(report)[0]).not.toContain('render')
  })

  it('is a mismatch for content pdf.js drew alone, a text or origin difference, or an op never emitted', () => {
    const scene = finished(page())
    const verdict = (grid: GridDiff, text: TextDiff, s = scene) =>
      buildReport({ scene: s, stats, renderMs: null, grid, text, rendererStage: 3 }).verdict
    expect(verdict({ ...grid0, canvasOnly: 1 }, text0)).toBe('mismatch')
    expect(verdict(grid0, { ...text0, firstMismatch: 3, context: { scene: 'ab', content: 'ac' } })).toBe('mismatch')
    expect(verdict(grid0, { ...text0, originsOff: 1 })).toBe('mismatch')
    expect(verdict({ ...grid0, sceneOnly: 9000 }, text0)).toBe('match')
    const b = page()
    b.note(b.leaf(Kind.Path, 9, AT), NoteReason.UnexpectedOp)
    b.note(b.leaf(Kind.Image, 10, AT), NoteReason.ImageMissing)
    const odd = buildReport({ scene: finished(b), stats, renderMs: null, grid: grid0, text: text0, rendererStage: 3 })
    expect(odd.verdict).toBe('mismatch')
    expect(odd.notDrawn).toEqual({ ImageMissing: 1, UnexpectedOp: 1 })
    expect(reportLines(odd)[3]).toBe('not drawn: ImageMissing 1, UnexpectedOp 1')
  })

  it('prints the boxes pdf.js drew alone, and the text around the first difference', () => {
    const report = buildReport({ scene: finished(page()), stats: { slices: 3, totalMs: 20, longestMs: 8 }, renderMs: null,
      grid: { ...grid0, canvasOnly: 6, canvasOnlyBoxes: [[20, 20, 26, 24], [200, 50, 204.5, 51]] },
      text: { ...text0, contentChars: 28771, firstMismatch: 120, context: { scene: 'ab"c', content: 'abd' }, originsOff: 2,
        maxOriginError: 3 }, rendererStage: 3 })
    const lines = reportLines(report)
    expect(lines[0]).toContain('adapter 20.0 ms in 3 slices (longest 8.0 ms)')
    expect(lines.slice(4)).toEqual([
      'grid: canvas 18311 cells, scene 18904, canvas-only 6, scene-only 593; not read: 120 ops, 121 rows',
      '  canvas-only boxes (pt): 20.0 20.0 26.0 24.0; 200.0 50.0 204.5 51.0',
      'text: scene 28772 chars, content 28771, first difference at 120; origins 1410 compared, 2 off (max 3.00 pt)',
      '  scene:   "ab\\"c"',
      '  content: "abd"',
      'verdict: mismatch',
    ])
  })
})

const fixturesDir = join(import.meta.dirname, 'fixtures')
const fixtures = new Map(readdirSync(fixturesDir).filter((name) => name.endsWith('.oplist.json')).sort()
  .map((name) => [name.slice(0, -'.oplist.json'.length), decodeFixture(readFileSync(join(fixturesDir, name), 'utf8'))]))

/** A stored page adapted, with what the check compares it against: pdf.js's own boxes and text content. */
function stored(name: string) {
  const f = fixtures.get(name)!
  const { scene } = adaptPage(fixtureInput(f)).finish()
  // Every stored page's render list is its operator list (the capture checks), so its ops index the boxes.
  const ocVisible = Uint8Array.from(f.ocVisible, Number)
  const canvas = gridFromRecorded({ buffer: f.canvas.boxes, fnArray: f.fnArray, argsArray: f.argsArray }, scene, ocVisible, f.view.transform)
  return {
    f,
    scene,
    grid: () => diffGrids(canvas, gridFromScene(scene, ocVisible), scene.view),
    text: () => diffText(scene, f.text, f.view.transform),
  }
}

function largestPath(scene: PageScene): number {
  let largest = -1
  let area = -1
  for (let row = 0; row < scene.treeEnd; row++) {
    if (scene.obj.kind[row] !== Kind.Path) continue
    const [x0, y0, x1, y1] = scene.obj.bbox.subarray(row * 4, row * 4 + 4)
    if ((x1! - x0!) * (y1! - y0!) > area) [largest, area] = [row, (x1! - x0!) * (y1! - y0!)]
  }
  return largest
}

describe('every stored page against pdf.js’s own drawing of it', () => {
  for (const name of fixtures.keys()) {
    it(`${name}: pdf.js drew nowhere the scene has nothing, and the text and its origins are pdf.js’s`, () => {
      const { scene, grid, text } = stored(name)
      const report = buildReport({ scene, stats: { slices: 1, totalMs: 0, longestMs: 0 }, renderMs: null, grid: grid(),
        text: text(), rendererStage: RENDERER_STAGE })
      expect(report.grid!.canvasOnly).toBe(0)
      expect(report.text!.firstMismatch).toBe(-1)
      expect(report.text!.originsOff).toBe(0)
      expect(report.verdict).toBe('match')
    })
  }

  // Exceptions where the largest path's cells are all inside other rows' too: paths.p1's strokes are
  // grown for a miter limit of 10 and cover each other, and on text.p1 every fill is under a text clip,
  // which marks the page (`gridFromScene`); glyphs.p0's one path is beside its mode 7 clip's image, which the
  // clip marks as the page. groups.p7's largest path is its hidden mask's fill, under a form in hidden
  // optional content, which neither side reads; shadings.p5's one path lies inside the clip of its mask's
  // radial `sh`, which covers it.
  const overlapping = new Set(['paths.p1', 'text.p1', 'glyphs.p0', 'groups.p7', 'shadings.p5'])
  it('fails when the largest path is lost', () => {
    let pages = 0
    for (const name of fixtures.keys()) {
      const { scene, grid } = stored(name)
      const row = largestPath(scene)
      if (row < 0 || overlapping.has(name)) continue
      scene.obj.flags[row]! &= ~Flag.Active
      expect(grid().canvasOnly, name).toBeGreaterThan(0)
      pages++
    }
    expect(pages).toBe(25)
  })

  it('fails when one glyph loses its Unicode', () => {
    for (const name of ['text.p0', 'text.p1', 'text.p2', 'structure.p1']) {
      const { scene, text } = stored(name)
      const glyph = scene.glyphs.unicode.findIndex((id) => id >= 0 && scene.strings[id]!.trim() !== '')
      scene.glyphs.unicode[glyph] = -1
      expect(text().firstMismatch, name).toBeGreaterThanOrEqual(0)
    }
  })
})

describe('what the stored pages settle about pdf.js’s boxes and text', () => {
  it('records a soft mask’s content as it is drawn into the mask', () => {
    const { f } = stored('groups.p2')
    const boxes = new Uint8Array(f.canvas.boxes)
    let inMask = 0
    const recorded: boolean[] = []
    f.fnArray.forEach((fn, op) => {
      if (fn === OPS.beginGroup && (f.argsArray[op] as [{ smask: unknown }])[0].smask) inMask++
      else if (fn === OPS.endGroup) inMask = Math.max(0, inMask - 1)
      else if (fn === OPS.constructPath && inMask > 0) recorded.push(!(boxes[op * 4] === 255 && boxes[op * 4 + 2] === 0))
    })
    // The three masks paint two, one and two fills.
    expect(recorded).toEqual([true, true, true, true, true])
  })

  it('gives a vertical glyph’s pen as its text content origin, not the origin pdf.js draws it at', () => {
    // Of the page's four runs only the two Type 3 ones are compared; the two vertical ones would be off.
    const { scene, text } = stored('text.p2')
    expect([text().originsCompared, text().originsOff]).toEqual([2, 0])
    for (const font of scene.fonts) font.vertical = false
    expect([text().originsCompared, text().originsOff]).toEqual([4, 2])
  })

  it('gives text with rise the origin pdf.js draws it at', () => {
    const { f, text } = stored('text.p0')
    expect(f.text.some((item) => item.str === 'rise')).toBe(true)
    expect(text().originsCompared).toBe(f.text.filter((item) => /^\S/u.test(item.str)).length)
  })
})
