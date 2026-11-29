/**
 * Regenerates the stored picture hashes of the stage 4 rasteriser (docs/testing.md § Frontend): every stored
 * fixture page adapted into its scene, drawn by `runRegion` at scale 2 with devicePixelRatio 2, with glyphs that have no
 * outline drawn by `boxPainter`, composited by the CPU compositor with a pattern standing in for each image, and hashed
 * with SHA-256. It writes `app/lib/pdf/raster/fixtures/hashes.json`, keyed `<document>.p<page>`, sorted.
 *
 * Run from `apps/web` with `pnpm raster:hashes`. It is the only way to change the hashes, which `region.test.ts`
 * compares with; the same Node gives the same bytes.
 */

import { createHash } from 'node:crypto'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { composeList, mipChain, patternTexture } from '../app/lib/pdf/raster/compose.ts'
import { GlyphStore, glyphSlots, packGlyphs } from '../app/lib/pdf/raster/glyphs.ts'
import { boxPainter } from '../app/lib/pdf/raster/missing.ts'
import { runRegion } from '../app/lib/pdf/raster/region.ts'
import { textureSize } from '../app/lib/pdf/raster/sampling.ts'
import { adaptPage } from '../app/lib/pdf/scene/adapter.ts'
import { decodeFixture, fixtureInput } from '../app/lib/pdf/scene/fixture.ts'

const fixtures = fileURLToPath(new URL('../app/lib/pdf/scene/fixtures', import.meta.url))
const out = fileURLToPath(new URL('../app/lib/pdf/raster/fixtures', import.meta.url))

const hashes: Record<string, string> = {}
for (const name of readdirSync(fixtures).filter((entry) => entry.endsWith('.oplist.json')).sort()) {
  const fixture = decodeFixture(readFileSync(join(fixtures, name), 'utf8'))
  const { scene, side } = adaptPage(fixtureInput(fixture)).finish()
  const inline = side.inline as { width: number; height: number }[]
  const inlineSizes = Uint32Array.from(inline.flatMap(({ width, height }) => [width, height]))
  const width = Math.ceil(scene.view.width * 2)
  const height = Math.ceil(scene.view.height * 2)
  const store = new GlyphStore()
  const request = packGlyphs(Object.keys(fixture.glyphPaths), (id) => fixture.glyphPaths[id]!, new Set())
  if (request !== null) {
    store.add(request.ids, request.offsets, request.paths)
  }
  const reading = { scene, ocVisible: Uint8Array.from(fixture.ocVisible, Number), inlineSizes, slots: glyphSlots(scene, store) }
  const { list } = runRegion(reading, store, boxPainter, { width, height, transform: [2, 0, 0, 2, 0, 0], dpr: 2 })
  const sizes = [...scene.images, ...inline]
  const textures = sizes.map((size, slot) => {
    const { width: tw, height: th } = textureSize(size.width, size.height)
    return mipChain(patternTexture(tw, th, slot))
  })
  hashes[`${fixture.document}.p${fixture.page}`] = createHash('sha256').update(composeList(list, textures)).digest('hex')
}

mkdirSync(out, { recursive: true })
writeFileSync(join(out, 'hashes.json'), `${JSON.stringify(hashes, Object.keys(hashes).sort(), 2)}\n`)
console.log(`wrote ${Object.keys(hashes).length} hashes to app/lib/pdf/raster/fixtures/hashes.json`)
