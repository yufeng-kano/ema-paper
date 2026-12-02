import { describe, expect, it } from 'vitest'
import { countHits, findInPage, firstHitFrom, foldQuery, hitNumber, itemPoint, pageText, stepHit } from './find'

const item = (str: string, hasEOL = false) => ({ str, hasEOL })

describe('a page’s folded text', () => {
  it('joins the items, a line end as one space', () => {
    const page = pageText([item('Attention is'), item(' '), item('all you', true), item('need')])
    expect(page.text).toBe('attention is all you need')
  })

  it('makes one space of any run of whitespace, across items too, and starts with none', () => {
    const page = pageText([item('  '), item('one \t two '), item(' ', true), item('', true), item(' three')])
    expect(page.text).toBe('one two three')
  })

  it('folds a ligature, a full-width letter and a combining accent', () => {
    expect(pageText([item('eﬃcient')]).text).toBe('efficient')
    expect(pageText([item('ＡＢＣ１')]).text).toBe('abc1')
    expect(pageText([item('café')]).text).toBe('café')
  })
})

describe('a query', () => {
  it('is folded as the text is', () => {
    expect(foldQuery('Ｅﬃcient  Café')).toBe('efficient café')
  })

  it('is empty when it holds only whitespace', () => {
    expect(foldQuery('  \t')).toBe('')
    expect(foldQuery('')).toBe('')
  })
})

describe('hits in a page', () => {
  it('finds every hit, none overlapping another', () => {
    const page = pageText([item('aaaa aa')])
    expect(findInPage(page, 'aa')).toEqual([0, 2, 5])
    expect(findInPage(page, '')).toEqual([])
    expect(findInPage(page, 'b')).toEqual([])
  })

  it('finds a phrase that runs over a line end', () => {
    const page = pageText([item('scaled dot-product', true), item('attention')])
    const [at] = findInPage(page, foldQuery('Dot-Product Attention'))
    expect(at).toBe(7)
    expect(itemPoint(page, at!, 'start')).toEqual({ item: 0, offset: 7 })
    expect(itemPoint(page, at! + 20, 'end')).toEqual({ item: 1, offset: 9 })
  })

  it('places a hit that ends on a line end’s space at the end of its item', () => {
    const page = pageText([item('one', true), item('two')])
    const [at] = findInPage(page, 'one ')
    expect(itemPoint(page, at! + 3, 'end')).toEqual({ item: 0, offset: 3 })
    expect(itemPoint(page, 3, 'start')).toEqual({ item: 0, offset: 3 })
  })

  it('maps a hit inside a folded cluster to the whole cluster', () => {
    // `ﬁ` is one character in the item and two in the folded text.
    const page = pageText([item('deﬁne it')])
    expect(page.text).toBe('define it')
    const [at] = findInPage(page, 'in')
    expect(at).toBe(3)
    expect(itemPoint(page, 3, 'start')).toEqual({ item: 0, offset: 2 })
    expect(itemPoint(page, 4, 'end')).toEqual({ item: 0, offset: 4 })
    // After the ligature the offsets are one short of the folded ones.
    expect(itemPoint(page, 7, 'start')).toEqual({ item: 0, offset: 6 })
  })

  it('gives the space of a line end that pdf.js wrote as an empty item to the items beside it', () => {
    const page = pageText([item('you'), item('', true), item('need')])
    expect(page.text).toBe('you need')
    // `you ` ends at the end of `you`, and ` need` starts at the start of `need`.
    expect(itemPoint(page, 3, 'end')).toEqual({ item: 0, offset: 3 })
    expect(itemPoint(page, 3, 'start')).toEqual({ item: 2, offset: 0 })
  })

  it('skips the items that hold nothing when it names a hit’s item', () => {
    const page = pageText([item('one'), item(''), item(' '), item('  '), item('two')])
    expect(page.text).toBe('one two')
    expect(itemPoint(page, 4, 'start')).toEqual({ item: 4, offset: 0 })
    expect(itemPoint(page, 6, 'end')).toEqual({ item: 4, offset: 3 })
  })
})

describe('hits across pages', () => {
  // Page 2 is not read yet, page 3 has no hit.
  const hits = [[4, 9], undefined, [], [1]]

  it('counts and numbers them in page order', () => {
    expect(countHits(hits)).toBe(3)
    expect(hitNumber(hits, { page: 0, hit: 1 })).toBe(2)
    expect(hitNumber(hits, { page: 3, hit: 0 })).toBe(3)
  })

  it('starts a new query on the first hit at or after a page', () => {
    expect(firstHitFrom(hits, 0)).toEqual({ page: 0, hit: 0 })
    expect(firstHitFrom(hits, 1)).toEqual({ page: 3, hit: 0 })
    expect(firstHitFrom([[], [3]], 2)).toBeNull()
  })

  it('keeps to a place on the page: the first hit at or after it, else the next page’s', () => {
    expect(firstHitFrom(hits, 0, 9)).toEqual({ page: 0, hit: 1 })
    expect(firstHitFrom(hits, 0, 5)).toEqual({ page: 0, hit: 1 })
    expect(firstHitFrom(hits, 0, 10)).toEqual({ page: 3, hit: 0 })
    expect(firstHitFrom(hits, 3, 2)).toBeNull()
  })

  it('steps over pages with no hit and goes round', () => {
    expect(stepHit(hits, { page: 0, hit: 0 }, 1)).toEqual({ page: 0, hit: 1 })
    expect(stepHit(hits, { page: 0, hit: 1 }, 1)).toEqual({ page: 3, hit: 0 })
    expect(stepHit(hits, { page: 3, hit: 0 }, 1)).toEqual({ page: 0, hit: 0 })
    expect(stepHit(hits, { page: 0, hit: 0 }, -1)).toEqual({ page: 3, hit: 0 })
    expect(stepHit(hits, { page: 3, hit: 0 }, -1)).toEqual({ page: 0, hit: 1 })
  })

  it('goes round a single page’s hits', () => {
    expect(stepHit([[1, 5]], { page: 0, hit: 1 }, 1)).toEqual({ page: 0, hit: 0 })
    expect(stepHit([[1, 5]], { page: 0, hit: 0 }, -1)).toEqual({ page: 0, hit: 1 })
    expect(stepHit([[1]], { page: 0, hit: 0 }, 1)).toEqual({ page: 0, hit: 0 })
  })
})
