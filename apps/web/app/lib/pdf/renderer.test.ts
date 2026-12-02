import { describe, expect, it } from 'vitest'
import { notUsedLine, openOptions, readRendererSwitch } from './renderer'

describe('the developer switch', () => {
  it('reads pdfRenderer=webgpu and pdfRenderer=canvas, among other parameters too', () => {
    expect(readRendererSwitch('')).toBeNull()
    expect(readRendererSwitch('?pdfRenderer=webgpu')).toBe('webgpu')
    expect(readRendererSwitch('?document=4&pdfRenderer=webgpu')).toBe('webgpu')
    expect(readRendererSwitch('?pdfRenderer=canvas')).toBe('canvas')
    expect(readRendererSwitch('?pdfRenderer=canvas&document=4')).toBe('canvas')
  })

  it('is no switch for any other value', () => {
    expect(readRendererSwitch('?pdfRenderer=WebGPU')).toBeNull()
    expect(readRendererSwitch('?pdfRenderer=')).toBeNull()
    expect(readRendererSwitch('?pdfRenderer')).toBeNull()
    expect(readRendererSwitch('?pdfRenderer=canvas2d')).toBeNull()
  })
})

describe('the open options', () => {
  it('add nothing for a Canvas 2D document, so it opens as in stage 1', () => {
    const options = openOptions('canvas2d')
    expect(options).toEqual({})
    expect(Reflect.ownKeys(options)).toEqual([])
    expect(Object.isFrozen(options)).toBe(true)
  })

  it('ask for glyph outlines and no system fonts for a WebGPU document', () => {
    const options = openOptions('webgpu')
    expect(options).toEqual({ disableFontFace: true, useSystemFonts: false })
    expect(Object.isFrozen(options)).toBe(true)
  })
})

describe('the not-used line', () => {
  it('carries the report prefix and the reason', () => {
    expect(notUsedLine('no adapter')).toBe('[pdf webgpu] not used: no adapter')
  })
})
