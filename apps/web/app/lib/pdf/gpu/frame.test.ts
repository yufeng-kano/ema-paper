import { describe, expect, it } from 'vitest'
import type { Gpu } from './device'
import { whenLayersIdle } from './frame'

/**
 * A Gpu with only `layerWork`, held by an earlier job until `release`. `job(name)` is a draw that, as drawBase and
 * drawSharp do, puts its own GPU work in `layerWork`; that work is done when `finish(name)` is called.
 */
function harness() {
  let release!: () => void
  const gpu = { layerWork: new Promise<void>((resolve) => { release = resolve }) } as Gpu
  const order: string[] = []
  const finishers = new Map<string, () => void>()
  let live = 0
  let peak = 0
  const job = (name: string) => () => {
    live += 1
    peak = Math.max(peak, live)
    order.push(name)
    gpu.layerWork = new Promise<void>((resolve) => {
      finishers.set(name, () => {
        live -= 1
        resolve()
      })
    })
    return name
  }
  return { gpu, release, order, job, finish: (name: string) => finishers.get(name)!(), peak: () => peak }
}

/** Every microtask queued so far has run. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

describe('one job with layers on the GPU at a time', () => {
  it('lets one of the waiters woken by one settlement draw, and the next once its work is done', async () => {
    const { gpu, release, order, job, finish, peak } = harness()
    const drawn = ['a', 'b', 'c'].map((name) => whenLayersIdle(gpu, job(name)))
    release()
    await settle()
    expect(order).toEqual(['a'])
    finish('a')
    await settle()
    expect(order).toEqual(['a', 'b'])
    finish('b')
    await settle()
    expect(order).toEqual(['a', 'b', 'c'])
    finish('c')
    expect(await Promise.all(drawn)).toEqual(['a', 'b', 'c'])
    expect(peak()).toBe(1)
  })

  it('lets the next waiter draw at once after one that drew nothing', async () => {
    const { gpu, release, order, job, finish, peak } = harness()
    const cancelled = whenLayersIdle(gpu, () => null)
    const first = whenLayersIdle(gpu, job('first'))
    const second = whenLayersIdle(gpu, job('second'))
    release()
    expect(await cancelled).toBeNull()
    expect(await first).toBe('first')
    await settle()
    expect(order).toEqual(['first'])
    finish('first')
    expect(await second).toBe('second')
    finish('second')
    expect(peak()).toBe(1)
  })
})
