/* The reader page's script (docs/ios.md § The document view): markdown through markdown-it
   with raw HTML switched off, math through KaTeX. The app calls `emaRender` with the
   markdown as a string; nothing here reads the network. */
(function () {
  'use strict'

  var md = window.markdownit({ html: false, linkify: true })

  function escapeHtml(text) {
    return md.utils.escapeHtml(text)
  }

  /* A formula KaTeX refuses falls back to its source, never to wrong glyphs. */
  function typeset(tex, display) {
    try {
      // Warnings (unicode in math mode, say) are not errors, and `\\degree` is a command
      // transcriptions write that KaTeX does not define: both as the web reader has them.
      return window.katex.renderToString(tex, {
        displayMode: display, throwOnError: true, strict: 'ignore', macros: { '\\degree': '^{\\circ}' }
      })
    } catch (error) {
      return display
        ? '<pre class="tex"><code>' + escapeHtml(tex) + '</code></pre>'
        : '<code class="tex">' + escapeHtml(tex) + '</code>'
    }
  }

  /* `<!-- page: N -->` on a line of its own (docs/parsing.md § Page markers). */
  md.block.ruler.before('fence', 'page_marker', function (state, startLine, endLine, silent) {
    var line = state.src.slice(state.bMarks[startLine] + state.tShift[startLine], state.eMarks[startLine])
    var match = /^<!--\s*page:\s*(\d+)\s*-->\s*$/.exec(line)
    if (!match) {
      return false
    }
    if (!silent) {
      var token = state.push('page_marker', 'div', 0)
      token.content = match[1]
      token.map = [startLine, startLine + 1]
    }
    state.line = startLine + 1
    return true
  }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] })

  md.renderer.rules.page_marker = function (tokens, index) {
    return '<div class="page-marker" data-page="' + tokens[index].content + '">' + tokens[index].content + '</div>\n'
  }

  /* What a formula holds and an escaped reference number does not. */
  var TEX_LIKE = /[\\^_{}=]/

  /* The fence a line opens display math with, or null: the rules of the web reader
     (`mathFence` in apps/web/app/lib/markdown.ts). `$$` alone, `$$x = 1$$` on one line, or
     `$$x = 1` closed lines later; a second `$$` anywhere but the line's end is prose. `\[`
     opens only alone on its line or on a line its first `\]` ends, around TeX: `\[87\]` is
     an escaped reference number. */
  function mathFence(line) {
    if (line.slice(0, 2) === '$$') {
      var again = line.indexOf('$$', 2)
      return again === -1 || (again === line.length - 2 && again > 2) ? '$$' : null
    }
    if (line === '\\[') {
      return '\\]'
    }
    var close = line.indexOf('\\]', 2)
    return line.slice(0, 2) === '\\[' && close === line.length - 2 && TEX_LIKE.test(line.slice(2, -2)) ? '\\]' : null
  }

  /* Display math as a block, in both spellings: `$$ … $$` and LaTeX's `\[ … \]`. The fence
     may share a line with the formula at either end. */
  md.block.ruler.before('fence', 'math_block', function (state, startLine, endLine, silent) {
    if (state.sCount[startLine] - state.blkIndent >= 4) {
      return false
    }
    var line = state.src.slice(state.bMarks[startLine] + state.tShift[startLine], state.eMarks[startLine]).trimEnd()
    var close = mathFence(line)
    if (!close) {
      return false
    }
    var opening = line.slice(2)
    var lines = []
    var last = startLine
    if (opening.slice(-2) === close) {
      lines.push(opening.slice(0, -2).trim())
    } else {
      if (opening.trim()) {
        lines.push(opening.trim())
      }
      var closed = false
      for (last = startLine + 1; last < endLine; last++) {
        var text = state.src.slice(state.bMarks[last] + state.tShift[last], state.eMarks[last]).trimEnd()
        // A fence nobody closed must not take the next page with it.
        if (/^<!--\s*page:\s*\d+\s*-->$/.test(text)) {
          break
        }
        if (text.slice(-2) === close) {
          if (text.slice(0, -2).trim()) {
            lines.push(text.slice(0, -2).trimEnd())
          }
          closed = true
          break
        }
        lines.push(text)
      }
      if (!closed) {
        return false
      }
    }
    if (!silent) {
      var token = state.push('math_block', 'div', 0)
      token.block = true
      token.content = lines.join('\n')
      token.map = [startLine, last + 1]
    }
    state.line = last + 1
    return true
  }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] })

  md.renderer.rules.math_block = function (tokens, index) {
    return typeset(tokens[index].content, true) + '\n'
  }

  /* `$…$` inside a line, as the web reader reads it (`mathSpanAt`): it closes on the first
     dollar at brace depth zero, since TeX nests math inside `\text{…}`. It never crosses a
     backtick or a line break, holds no leading or trailing space, and a closing dollar
     before a digit is money. `$$…$$` inside a line closes on the next unescaped `$$`. */
  md.inline.ruler.after('escape', 'math_inline', function (state, silent) {
    var src = state.src
    var start = state.pos
    if (src.charCodeAt(start) !== 0x24) {
      return false
    }
    var display = src.charCodeAt(start + 1) === 0x24
    var end = -1
    if (display) {
      for (end = src.indexOf('$$', start + 2); end !== -1; end = src.indexOf('$$', end + 1)) {
        var slashes = 0
        while (src.charCodeAt(end - 1 - slashes) === 0x5c) {
          slashes++
        }
        if (slashes % 2 === 0) {
          break
        }
      }
    } else {
      var depth = 0
      for (var index = start + 1; index < src.length; index++) {
        var char = src.charAt(index)
        if (char === '\\') {
          index++
        } else if (char === '`' || char === '\n') {
          break
        } else if (char === '{') {
          depth++
        } else if (char === '}') {
          depth = Math.max(0, depth - 1)
        } else if (char === '$' && depth === 0) {
          end = index
          break
        }
      }
    }
    if (end === -1) {
      return false
    }
    var fence = display ? 2 : 1
    var tex = src.slice(start + fence, end)
    if (!tex.trim() || (!display && (/^\s|\s$/.test(tex) || /\d/.test(src.charAt(end + 1))))) {
      return false
    }
    if (!silent) {
      var token = state.push('math_inline', 'span', 0)
      token.content = tex
      token.meta = { display: display }
    }
    state.pos = end + fence
    return true
  })

  /* `\( … \)` and `\[ … \]` inside a line, the LaTeX spellings (`latexMathAt` on the web).
     Read before markdown's own backslash escape, which would take the `\(` for itself, and
     before emphasis, so an underscore inside is TeX's. Spaces inside are trimmed; the span
     never crosses a backtick or a line break; `\[87\]` is a reference number, not TeX. */
  md.inline.ruler.before('escape', 'math_latex', function (state, silent) {
    var src = state.src
    var start = state.pos
    var kind = src.charAt(start + 1)
    if (src.charCodeAt(start) !== 0x5c || (kind !== '(' && kind !== '[')) {
      return false
    }
    var close = kind === '(' ? ')' : ']'
    for (var index = start + 2; index < src.length; index++) {
      var char = src.charAt(index)
      if (char === '`' || char === '\n') {
        return false
      }
      if (char !== '\\') {
        continue
      }
      if (src.charAt(index + 1) === close) {
        var tex = src.slice(start + 2, index).trim()
        if (!tex || (kind === '[' && !TEX_LIKE.test(tex))) {
          return false
        }
        if (!silent) {
          var token = state.push('math_inline', 'span', 0)
          token.content = tex
          token.meta = { display: false }
        }
        state.pos = index + 2
        return true
      }
      index++
    }
    return false
  })

  md.renderer.rules.math_inline = function (tokens, index) {
    return typeset(tokens[index].content, tokens[index].meta.display)
  }

  /* The three tags a transcription writes, and no other HTML: superscripts, subscripts and
     a line break. */
  md.inline.ruler.before('text', 'plain_tag', function (state, silent) {
    if (state.src.charCodeAt(state.pos) !== 0x3c) {
      return false
    }
    var match = /^<(\/?)(sup|sub)>|^<br\s*\/?>/i.exec(state.src.slice(state.pos, state.pos + 8))
    if (!match) {
      return false
    }
    if (!silent) {
      var token = state.push('plain_tag', '', 0)
      token.content = match[2] ? '<' + match[1] + match[2].toLowerCase() + '>' : '<br>'
    }
    state.pos += match[0].length
    return true
  })

  md.renderer.rules.plain_tag = function (tokens, index) {
    return tokens[index].content
  }

  /* A wide table scrolls on its own instead of widening the page. */
  md.renderer.rules.table_open = function () {
    return '<div class="table"><table>\n'
  }
  md.renderer.rules.table_close = function () {
    return '</table></div>\n'
  }

  function post(message) {
    var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ema
    if (handler) {
      handler.postMessage(message)
    }
  }

  function reportHeight() {
    post({ type: 'height', value: document.getElementById('content').getBoundingClientRect().height })
  }

  /* `mode` is `document` for the document view and `message` for an answer in the thread,
     which has no padding of its own and reports its height. `accent` is the app's accent
     colour, light and dark, which links take. */
  window.emaRender = function (markdown, mode, accent) {
    document.body.className = mode
    if (accent) {
      document.documentElement.style.setProperty('--accent', 'light-dark(' + accent[0] + ', ' + accent[1] + ')')
    }
    document.getElementById('content').innerHTML = md.render(markdown)
    reportHeight()
    /* Once the page is free again, which is after it laid the text out. Not on a frame:
       a page that is not on screen is given none. */
    setTimeout(function () { post({ type: 'drawn' }) }, 0)
  }

  document.addEventListener('DOMContentLoaded', function () {
    new ResizeObserver(reportHeight).observe(document.getElementById('content'))
  })

  /* A picture the scheme handler could not answer shows as its placeholder. */
  document.addEventListener('error', function (event) {
    if (event.target && event.target.tagName === 'IMG') {
      event.target.classList.add('missing')
    }
  }, true)

  var selectionTimer = 0
  document.addEventListener('selectionchange', function () {
    clearTimeout(selectionTimer)
    selectionTimer = setTimeout(function () {
      post({ type: 'selection', text: String(window.getSelection()) })
    }, 250)
  })
})()
