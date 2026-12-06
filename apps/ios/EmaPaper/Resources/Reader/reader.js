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
      return window.katex.renderToString(tex, { displayMode: display, throwOnError: true })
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

  /* `$$ … $$` as a block: fenced on its own lines, or with the dollars sharing a line with
     the formula. */
  md.block.ruler.before('fence', 'math_block', function (state, startLine, endLine, silent) {
    var start = state.bMarks[startLine] + state.tShift[startLine]
    if (state.sCount[startLine] - state.blkIndent >= 4 || state.src.slice(start, start + 2) !== '$$') {
      return false
    }
    var first = state.src.slice(start + 2, state.eMarks[startLine])
    var lines = []
    var last = startLine
    if (first.trim().length > 0 && /\$\$\s*$/.test(first)) {
      lines.push(first.replace(/\$\$\s*$/, ''))
    } else {
      lines.push(first)
      var closed = false
      for (last = startLine + 1; last < endLine; last++) {
        var text = state.src.slice(state.bMarks[last] + state.tShift[last], state.eMarks[last])
        if (/\$\$\s*$/.test(text)) {
          lines.push(text.replace(/\$\$\s*$/, ''))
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

  /* `$…$` and `$$…$$` inside a line. A dollar followed by a space, a closing one after a
     space or before a digit, is money, not math. */
  md.inline.ruler.after('escape', 'math_inline', function (state, silent) {
    var src = state.src
    var start = state.pos
    if (src.charCodeAt(start) !== 0x24) {
      return false
    }
    var display = src.charCodeAt(start + 1) === 0x24
    var fence = display ? '$$' : '$'
    var end = start + fence.length
    for (;;) {
      end = src.indexOf(fence, end)
      if (end === -1) {
        return false
      }
      var slashes = 0
      while (src.charCodeAt(end - 1 - slashes) === 0x5c) {
        slashes++
      }
      if (slashes % 2 === 0) {
        break
      }
      end++
    }
    var tex = src.slice(start + fence.length, end)
    if (!tex.trim()) {
      return false
    }
    if (!display && (/^\s|\s$/.test(tex) || /\d/.test(src.charAt(end + 1)))) {
      return false
    }
    if (!silent) {
      var token = state.push('math_inline', 'span', 0)
      token.content = tex
      token.meta = { display: display }
    }
    state.pos = end + fence.length
    return true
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
     which has no padding of its own and reports its height. */
  window.emaRender = function (markdown, mode) {
    document.body.className = mode
    document.getElementById('content').innerHTML = md.render(markdown)
    reportHeight()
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
