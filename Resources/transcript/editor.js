// The Files panel's editor page: a textarea over a highlighted copy of the same text, kept in
// sync, so editing is native (undo, selection, dictation) and the colors come from highlight.js.
// Swift calls editor.load, editor.replace, editor.goTo, editor.setWrap, editor.setTheme,
// editor.markSaved and editor.text; the page posts {type: 'ready'}, {type: 'dirty', dirty, text},
// {type: 'save', text} and {type: 'place', line}.
(function () {
  'use strict';
  const scroller = document.getElementById('scroller');
  const gutter = document.getElementById('gutter');
  const stack = document.getElementById('stack');
  const layer = document.getElementById('layer');
  const code = document.getElementById('code');
  const input = document.getElementById('input');
  let language = null, saved = '', indent = '  ', highlightTimer = 0, took = 0, colorless = false, lines = 0, activeLine = 0;
  const bar = document.createElement('div');
  bar.className = 'current';
  stack.insertBefore(bar, input);
  // Highlighting past this many characters is skipped; the text stays editable, in one color.
  const highlightLimit = 300000;

  function post(message) {
    try { window.webkit.messageHandlers.omux.postMessage(message); } catch (e) {}
  }
  function esc(s) {
    return s.replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]));
  }

  function detectIndent(text) {
    if (/\n\t/.test(text)) return '\t';
    const m = text.match(/\n( +)\S/);
    if (m) return m[1].length >= 4 ? '    ' : '  ';
    return '  ';
  }

  // Markdown, a line at a time. highlight.js reads its marks across lines, so that a * alone in one
  // line made the rest of the file bold and blue.
  const inline = /(`+)(?!`)(.*?[^`])\1(?!`)|<!--.*?-->|<\/?[a-z][^<>]*>|(!?\[)([^\]]*)(\]\([^)]*\)|\]\[[^\]]*\])|(\*\*|__)(?=\S)(.*?\S)\6|(?<![\w*])([*_])(?=[^\s*_])(.*?[^\s*_])\8(?![\w*])|(~~)(?=\S)(.*?\S)~~|https?:\/\/[^\s<>)\]]+/gi;
  const span = (kind, html) => html && `<span class="${kind}">${html}</span>`;
  const mark = text => span('mark', esc(text));
  // Bold or slanted, but not where letters or signs come from another font: they have other widths there.
  const styled = (kind, text, html) => /[\u0530-\u1dff\u2190-\u2bff]/.test(text) ? html : span(kind, html);
  function words(text) {
    if (text.length > 4000) return esc(text);
    let html = '', at = 0;
    for (const m of text.matchAll(inline)) {
      const [all, ticks, , open, label, target, strong, loud, slant, leaning, gone, struck] = m;
      html += esc(text.slice(at, m.index));
      at = m.index + all.length;
      if (ticks) html += span('hljs-string', esc(all));
      else if (open) html += mark(open) + span('hljs-attr', words(label)) + mark(target);
      else if (strong) html += styled('strong', loud, mark(strong) + words(loud) + mark(strong));
      else if (slant) html += styled('slant', leaning, mark(slant) + words(leaning) + mark(slant));
      else if (gone) html += mark(gone) + span('struck', words(struck)) + mark(gone);
      else if (all.startsWith('<!--')) html += span('hljs-comment', esc(all));
      else html += all[0] === '<' ? mark(all) : span('hljs-attr', esc(all));
    }
    return html + esc(text.slice(at));
  }
  function markdown(text) {
    const lines = text.split('\n'), html = [];
    // What stands between --- lines at the top: a name, a description, a date.
    const front = /^---[ \t]*$/.test(lines[0]) ? lines.findIndex((line, i) => i && /^(---|\.\.\.)[ \t]*$/.test(line)) : -1;
    let fence = null, code = [], comment = false;
    const flush = () => { if (code.length) html.push(colored(code.join('\n'), fence.language)); code = []; };
    lines.forEach((line, i) => {
      if (i <= front) {
        const field = /^([\w$][\w.$ -]*)(:(?:\s.*)?)$/.exec(line);
        return html.push(field ? span('hljs-attr', esc(field[1])) + esc(field[2]) : /^(---|\.\.\.)/.test(line) ? mark(line) : esc(line));
      }
      if (fence) {
        const end = /^[ \t>]*(`{3,}|~{3,})[ \t]*$/.exec(line);
        if (!end || !end[1].startsWith(fence.mark)) return code.push(line);
        flush();
        fence = null;
        return html.push(mark(line));
      }
      if (comment || /^\s*<!--(?!.*-->)/.test(line)) {
        comment = !line.includes('-->');
        return html.push(span('hljs-comment', esc(line)));
      }
      const start = /^(?:[ \t>]|[-*+][ \t]|\d+[.)][ \t])*(`{3,}(?=[^`]*$)|~{3,})[ \t]*([\w+#.-]*)/.exec(line);
      if (start) {
        fence = { mark: start[1], language: start[2] };
        return html.push(mark(line));
      }
      if (/^[ \t]*([-*_=])(?:[ \t]*\1){2,}[ \t]*$/.test(line)) return html.push(mark(line));
      const [, quote, item, box, rest] = /^((?:[ \t]*>)*[ \t]*)((?:[-*+]|\d{1,9}[.)])[ \t]+)?(\[[ xX]\](?=[ \t]))?(.*)$/s.exec(line);
      const head = !item && /^(#{1,6})([ \t].*|)$/s.exec(rest);
      const table = /^\|/.test(rest), body = head ? mark(head[1]) + styled('strong', head[2], words(head[2])) : words(rest);
      html.push(mark(quote) + mark(item || '') + mark(box || '') + (quote.includes('>') && !head ? span('quote', body) : table ? body.replace(/\|/g, span('mark', '|')) : body));
    });
    flush();
    return html.join('\n');
  }

  // Some code takes very long to color, such as one line of 20,000 characters. After a second and a
  // half of it a file stays in one color, instead of standing still at every pause in the typing.
  let spent = 0;
  function colored(text, language) {
    if (spent > 1500 || !language || !hljs.getLanguage(language)) return esc(text);
    const began = performance.now();
    try { return hljs.highlight(text, { language, ignoreIllegals: true }).value; } catch (e) { return esc(text); }
    finally { spent += performance.now() - began; }
  }

  function paint() {
    const text = input.value;
    const plain = text.length > highlightLimit;
    document.body.classList.toggle('plain', plain);
    // A trailing newline needs a visible line, or the textarea grows past the layer.
    const end = text.endsWith('\n') ? ' ' : '';
    if (plain) code.textContent = text + end;
    else code.innerHTML = (language === 'markdown' ? markdown(text) : colored(text, language)) + end;
    if (spent <= 1500) spent = 0;
    fit();
    colorless = astray();
    if (colorless) code.textContent = text + end;
    numbers(text);
  }
  // Where a colored word begins, beside Chinese signs for one, a row can break elsewhere than it does
  // in the field, and all below would stand a row off its caret. At such a width there are no colors.
  const astray = () => input.value !== '' && Math.abs(input.offsetHeight - 2 * code.offsetTop - code.offsetHeight) > 4;

  // What is typed is seen only once it is painted: soon, and while the typing goes on.
  function schedulePaint() {
    highlightTimer ||= setTimeout(() => {
      highlightTimer = 0;
      const start = performance.now();
      paint();
      took = performance.now() - start;
    }, Math.min(120, took * 2));
  }

  function fit() {
    // The textarea sizes to its own content; the layer sits behind it at the same size.
    input.style.height = 'auto';
    input.style.height = input.scrollHeight + 'px';
    stack.style.height = input.scrollHeight + 'px';
    if (!document.body.classList.contains('wrap')) {
      input.style.width = 'auto';
      const width = Math.max(input.scrollWidth, scroller.clientWidth - gutter.offsetWidth);
      input.style.width = width + 'px';
      stack.style.width = width + 'px';
    } else {
      input.style.width = '';
      stack.style.width = '';
    }
  }

  function numbers(text) {
    const count = text.split('\n').length;
    if (count !== lines) {
      lines = count;
      let html = '';
      for (let i = 1; i <= count; i++) html += `<span>${i}</span>\n`;
      gutter.innerHTML = html;
      activeLine = 0;
    }
    caretLine();
    placeBar();
  }

  // The line the caret is on: its number lit in the gutter, a bar behind it in the text.
  function caretLine() {
    const line = input.value.slice(0, input.selectionStart).split('\n').length;
    if (line === activeLine) return;
    const spans = gutter.children;
    if (spans[activeLine - 1]) spans[activeLine - 1].classList.remove('active');
    if (spans[line - 1]) spans[line - 1].classList.add('active');
    activeLine = line;
    placeBar();
  }
  function placeBar() {
    const start = topOf(activeLine);
    bar.style.top = parseFloat(getComputedStyle(input).paddingTop) + start + 'px';
    bar.style.height = topOf(activeLine + 1) - start + 'px';
  }
  document.addEventListener('selectionchange', () => { if (document.activeElement === input) caretLine(); });
  input.addEventListener('keyup', caretLine);
  input.addEventListener('click', caretLine);
  input.addEventListener('focus', caretLine);

  /// Every change goes to Swift with the text it leaves: the page can be gone a moment later.
  function markDirty() {
    const text = input.value;
    post(text === saved ? { type: 'dirty', dirty: false } : { type: 'dirty', dirty: true, text });
  }

  input.addEventListener('input', () => { schedulePaint(); markDirty(); });
  input.addEventListener('scroll', () => { input.scrollTop = 0; input.scrollLeft = 0; });

  // As if typed, so that ⌘Z takes it back: setRangeText made all that came before it final.
  const type = text => document.execCommand(text ? 'insertText' : 'delete', false, text);

  input.addEventListener('keydown', e => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 's') {
      e.preventDefault();
      post({ type: 'save', text: input.value });
      return;
    }
    if (e.key === 'Tab') {
      e.preventDefault();
      const start = input.selectionStart, end = input.selectionEnd, value = input.value;
      if (start === end && !e.shiftKey) {
        type(indent);
      } else {
        // Indent or outdent every selected line.
        const lineStart = value.lastIndexOf('\n', start - 1) + 1;
        const block = value.slice(lineStart, end);
        const changed = e.shiftKey
          ? block.replace(indent === '\t' ? /^(\t| {1,4})/gm : new RegExp(`^(\\t| {1,${indent.length}})`, 'gm'), '')
          : block.replace(/^/gm, indent);
        if (changed === block) return;
        input.setSelectionRange(lineStart, end);
        if (block.length < 10000) type(changed);
        else {
          // Typing a thousand lines takes seconds. That much can't be taken back.
          input.setRangeText(changed);
          input.dispatchEvent(new Event('input'));
        }
        input.setSelectionRange(lineStart, lineStart + changed.length);
      }
      return;
    }
    if (e.key === 'Enter' && !e.metaKey && !e.ctrlKey && !e.altKey) {
      // Keep the previous line's indentation.
      const start = input.selectionStart;
      const lineStart = input.value.lastIndexOf('\n', start - 1) + 1;
      const lead = input.value.slice(lineStart, start).match(/^[ \t]*/)[0];
      if (lead) {
        e.preventDefault();
        type('\n' + lead);
      }
    }
  });

  window.addEventListener('resize', settle);

  // How far down the text a line begins. Lines that don't wrap are equally high, by a little less
  // than the style says, which adds up in a long file. Where they wrap, the line is looked up on the
  // layer, which wraps as the field does.
  function topOf(line) {
    const style = getComputedStyle(input), height = input.offsetHeight - 2 * parseFloat(style.paddingTop), text = input.value;
    if (line > lines) return height;
    if (!document.body.classList.contains('wrap')) return (line - 1) / lines * height;
    let at = 0;
    for (let i = 1; i < line; i++) at = text.indexOf('\n', at) + 1 || text.length;
    const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT), range = document.createRange();
    for (let start = 0; walker.nextNode(); start += walker.currentNode.length) {
      if (at >= start + walker.currentNode.length) continue;
      range.setStart(walker.currentNode, at - start);
      range.setEnd(walker.currentNode, at - start + 1);
      const box = range.getClientRects()[0] || range.getBoundingClientRect();
      return box.top - (parseFloat(style.lineHeight) - box.height) / 2 - code.getBoundingClientRect().top;
    }
    return height;
  }
  // The line at the top of the view, for coming back to it, here or on the page a Markdown file is
  // read on.
  function place() {
    if (scroller.scrollTop <= 0) return 0;
    let low = 1, high = Math.max(1, lines);
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (topOf(middle) <= scroller.scrollTop + 1) low = middle; else high = middle - 1;
    }
    return low;
  }
  // `came` is the line the reading page was at, and how much of it was above the view. Until another
  // line is at the top here, that page goes back to exactly there.
  let top = 0, telling = 0, came = 0;
  const lineOf = came => Math.floor(came + 0.05);
  scroller.addEventListener('scroll', () => {
    telling ||= setTimeout(() => { telling = 0; top = place(); post({ type: 'place', line: top === lineOf(came) ? came : top }); }, 200);
  });
  // A line someone named, such as Store.swift:120: lit, with a little of what comes before it.
  function goTo(line) {
    line = Math.min(Math.max(1, Math.floor(line)), Math.max(1, lines));
    let at = 0;
    for (let i = 1; i < line; i++) at = input.value.indexOf('\n', at) + 1;
    input.setSelectionRange(at, at);
    caretLine();
    scroller.scrollTop = topOf(line) - scroller.clientHeight / 3;
    top = place();
    bar.classList.remove('named');
    void bar.offsetWidth;   // or an animation that runs already goes on instead of starting over
    bar.classList.add('named');
  }
  // After a change of width, of the wrapping or of the font, the same line is at the top again.
  function settle() {
    fit();
    if (colorless || astray()) paint();
    placeBar();
    if (place() !== top) scroller.scrollTop = top > 1 ? topOf(top) : 0;
  }

  /// The file as it is on disk, with the typing left in it from before when there is some.
  function load(doc) {
    language = doc.language || null;
    document.body.classList.toggle('prose', language === 'markdown');
    show(doc);
    indent = detectIndent(saved);
    document.body.classList.toggle('wrap', !!doc.wrap);
    gutter.classList.toggle('hidden', !!doc.wrap);
    if (typeof doc.draft === 'string') input.value = doc.draft;
    lines = 0;
    paint();
    // A new value leaves the caret at its end, and the page would follow it there on focus.
    input.setSelectionRange(0, 0);
    came = doc.line || 0;
    top = Math.min(lines, lineOf(came));
    settle();
    markDirty();
  }

  function show(doc) {
    input.value = doc.text || '';
    // Read back, since the field has line ends of its own: a file with others isn't an edited one.
    saved = input.value;
  }

  /// New contents from disk; the caret and scroll stay where they can.
  function replace(doc) {
    const top = scroller.scrollTop, pos = input.selectionStart;
    show(doc);
    paint();
    scroller.scrollTop = top;
    try { input.setSelectionRange(Math.min(pos, saved.length), Math.min(pos, saved.length)); } catch (e) {}
    markDirty();
  }

  /// The text that was written, which may be behind what was typed while Swift wrote it.
  function markSaved(text) {
    saved = text;
    markDirty();
  }

  function setWrap(wrap) {
    document.body.classList.toggle('wrap', !!wrap);
    gutter.classList.toggle('hidden', !!wrap);
    settle();
  }

  function setTheme(theme) {
    const root = document.documentElement.style;
    if (theme.bg) root.setProperty('--bg', theme.bg);
    if (theme.fg) root.setProperty('--fg', theme.fg);
    if (theme.mono) root.setProperty('--mono', theme.mono);
    if (theme.size) root.setProperty('--size', theme.size + 'px');
    const dark = theme.dark !== false;
    document.getElementById('hl-dark').disabled = !dark;
    document.getElementById('hl-light').disabled = dark;
    root.setProperty('--muted', dark ? '#8d8d93' : '#6b6b70');
    settle();
  }

  function text() { return input.value; }

  window.editor = { load, replace, markSaved, setWrap, setTheme, text, place, goTo };
  post({ type: 'ready' });
})();
