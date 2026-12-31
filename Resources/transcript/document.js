// A Markdown file in the Files tab, as a page to read. Swift calls doc.show, doc.setTheme,
// doc.setWrap, doc.go, doc.goTo, doc.find and doc.files; the page posts {type: 'ready'},
// {type: 'outline', headings}, {type: 'selection', text}, {type: 'place', path, line},
// {type: 'path', path, hash, line}, {type: 'files', paths}, {type: 'menu', file} and {type: 'copy', text}.
(function () {
  'use strict';
  const { post, esc, el, fold, codeBlock, keepTabs, tokenizer, pictureURL, previewPath, lineOf, sanitize } = window.page;
  const article = document.getElementById('article');
  const smooth = () => matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth';
  const isDark = () => !document.documentElement.classList.contains('light');
  const lineBreaks = text => text.split('\n').length - 1;

  // MARK: Reading: GitHub's Markdown, with its footnotes and the HTML that READMEs are written in.
  let footnotes = new Map(), cited = [];
  // <branch> and <YOUR_KEY> stand for something to fill in: no element, and never closed.
  function isBlank(src) {
    const name = /^ {0,3}<([a-z][\w-]*)(?: [\w-]+)*>/i.exec(src)?.[1];
    return !!name && (/[_-]/.test(name) || document.createElement(name) instanceof HTMLUnknownElement) && !new RegExp('</' + name, 'i').test(src);
  }
  const md = new marked.Marked({
    gfm: true,
    renderer: { code: codeBlock, html: token => last?.said && token.raw ? esc(token.raw) : token.text },
    tokenizer: { ...tokenizer, html: src => isBlank(src) ? undefined : false, tag: src => isBlank(src) ? undefined : false },
    extensions: [{
      // marked keeps where [name]: links lead to itself, and the count of lines went wrong there.
      name: 'definition', level: 'block',
      tokenizer(src) {
        const def = this.lexer.state.top && this.lexer.tokenizer.def(src);
        if (!def) return;
        this.lexer.tokens.links[def.tag] ||= { href: def.href, title: def.title };
        return { type: 'definition', raw: def.raw };
      },
      renderer: () => ''
    }, {
      name: 'footnote', level: 'block',
      // marked asks at each paragraph, so only that far, and not all through a long file without an
      // empty line: the rest of it takes long to look through.
      start: src => src.slice(0, 9999).split(/\n[ \t]*\n/, 1)[0].match(/^\[\^[^\]\s]+\]:/m)?.index,
      tokenizer(src) {
        // It goes on in lines set in, and in the next ones up to an empty line or another block.
        const m = /^\[\^([^\]\s]+)\]:[ \t]*([^\n]*(?:\n(?:[ \t]*\n)*(?: {2,}|\t)[^\n]+|\n(?![\s>|<#*+`~-]|\d+[.)]\s|\[\^)[^\n]+)*)(?:\n+|$)/.exec(src);
        if (!m) return;
        const token = { type: 'footnote', raw: m[0], tokens: this.lexer.blockTokens(m[2].replace(/^(?: {2,4}|\t)/gm, ''), []) };
        const name = m[1].toLowerCase();
        if (!footnotes.has(name)) footnotes.set(name, token);
        return token;
      },
      renderer: () => ''
    }, {
      name: 'citation', level: 'inline',
      start: src => src.indexOf('[^'),
      tokenizer(src) {
        const m = /^\[\^([^\]\s]+)\]/.exec(src);
        if (m) return { type: 'citation', raw: m[0], name: m[1] };
      },
      renderer(token) {
        const note = footnotes.get(token.name.toLowerCase());
        if (!note) return esc(token.raw);
        if (!cited.includes(note)) cited.push(note);
        const number = cited.indexOf(note) + 1;
        return `<sup><a href="#footnote-${number}" id="citation-${number}">${number}</a></sup>`;
      }
    }]
  });

  // What stands along in a line of text, and then all there may be.
  const along = {
    A: ['href', 'title'], ABBR: ['title'], B: [], BR: [], CITE: [], CODE: ['class'], DEL: [], DFN: [], EM: [], I: [], INS: [], KBD: [], MARK: [], Q: [], S: [],
    SAMP: [], SMALL: [], SPAN: ['class'], STRIKE: [], STRONG: [], SUB: [], SUP: [], TT: [], U: [], VAR: [],
    IMG: ['alt', 'title', 'width', 'height', 'align'], INPUT: ['type', 'checked', 'disabled']
  };
  const aligned = ['align'], cell = ['align', 'colspan', 'rowspan'];
  const tags = {
    ...along, P: aligned, DIV: aligned, CENTER: [], SECTION: [], H1: aligned, H2: aligned, H3: aligned, H4: aligned, H5: aligned, H6: aligned,
    HR: [], BLOCKQUOTE: [], UL: [], OL: ['start'], LI: [], DL: [], DT: [], DD: [], DETAILS: ['open'], SUMMARY: [], FIGURE: [], FIGCAPTION: [], PICTURE: [],
    TABLE: aligned, CAPTION: [], THEAD: [], TBODY: [], TFOOT: [], TR: aligned, TH: cell, TD: cell, PRE: [], BUTTON: ['class', 'type']
  };
  const gone = ['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'TITLE', 'IFRAME', 'OBJECT', 'EMBED', 'SVG', 'MATH', 'TEXTAREA', 'SELECT', 'SOURCE', 'AUDIO', 'VIDEO'];

  function visit(node, written) {
    const name = written.id || (node.tagName === 'A' && written.name);
    if (name) node.dataset.id = name;
    if (node.tagName === 'A' && written.href?.startsWith('#')) {
      node.dataset.anchor = written.href.slice(1);
      node.setAttribute('href', '#');
    } else if (node.tagName === 'A') {
      const hash = /#([^#]+)$/.exec(written.href || '');
      if (hash) node.dataset.hash = hash[1];
    } else if (node.tagName === 'PICTURE') {
      // One picture for dark and one for light: the one for the theme on show.
      const source = Array.from(node.querySelectorAll('source')).find(source => {
        const scheme = /prefers-color-scheme:\s*(dark|light)/.exec(source.getAttribute('media') || '');
        return scheme && (scheme[1] === 'dark') === isDark();
      });
      if (source) node.querySelector('img')?.setAttribute('src', (source.getAttribute('srcset') || '').trim().split(/\s/)[0]);
      return false;
    } else if (node.tagName === 'IMG') {
      const src = (written.src || '').trim(), path = previewPath(src);
      if (pictureURL.test(src)) node.setAttribute('src', src);
      // With a number for each file opened, or a picture of the same name beside the last one shows.
      else if (path) node.setAttribute('src', 'omux-picture://file/' + encodeURIComponent(path) + '?' + opened);
      else node.replaceWith(stand(written.alt, src, !!node.closest('a[href]')));
    }
  }

  // In place of a picture that isn't shown: its words, and for one from the web a link to it.
  // Nothing is loaded from the network, since a picture there learns who opened the file, and when.
  // One that is `linked`, as a badge is, goes on leading where the file says.
  const pictureIcon = '<svg viewBox="0 0 16 16"><rect x="2" y="3" width="12" height="10" rx="2"/><circle cx="5.7" cy="6.5" r="1"/><path d="M2.5 12l3.7-3.3 2.3 2 2.2-2.2 3 3"/></svg>';
  function stand(alt, src, linked) {
    const web = /^https?:/i.test(src), inside = /^data:/i.test(src), tag = web && !linked ? 'a' : 'span', node = el(`<${tag} class="picture">${pictureIcon}<span></span></${tag}>`);
    let name = (alt || '').trim();
    try { name ||= web ? 'Picture on ' + new URL(src).host : inside ? '' : src.split('/').pop(); } catch (e) {}
    node.lastChild.textContent = name || 'Picture';
    if (tag === 'a') node.href = src;
    node.title = web ? 'Pictures from the web are not loaded here' : inside ? "Couldn't show this picture" : `Couldn't show ${src}`;
    return node;
  }
  const without = img => img.replaceWith(stand(img.alt, decodeURIComponent(img.src.replace('omux-picture://file/', '').replace(/\?\d+$/, ''))));
  article.addEventListener('error', e => { if (e.target.tagName === 'IMG') without(e.target); }, true);
  // One that would take the Mac's memory to unpack stays out: a small file can hold a picture of any size.
  article.addEventListener('load', e => {
    if (e.target.tagName === 'IMG' && e.target.naturalWidth * e.target.naturalHeight > 1e8 && !/\.svg(?:\?|$)/i.test(e.target.src)) without(e.target);
  }, true);

  // What stands between --- lines at the top: a skill's name and description, a post's date.
  function frontMatter(text) {
    const fields = [];
    for (const line of text.split('\n')) {
      const field = /^([\w$][\w.$ -]*):(?:\s+(.*))?$/.exec(line);
      if (field) fields.push([field[1], /^[|>][+-]?$/.test(field[2] || '') ? '' : field[2] || '', /^[^|]/.test(field[2] || '')]);
      else if (fields.length) fields.at(-1)[1] += '\n' + line.replace(/^ {1,2}/, '');
      else if (line.trim() && !line.startsWith('#')) return null;
    }
    // Text over several lines runs on, unless it begins with a |.
    const value = (text, runsOn) => {
      text = text.trim();
      if (runsOn) text = text.replace(/(\S)[ \t]*\n[ \t]*(?=\S)/g, '$1 ');
      if (/^'[^\n]*'$/.test(text)) text = text.slice(1, -1).replace(/''/g, "'");
      else if (/^"[^\n]*"$/.test(text)) try { text = JSON.parse(text); } catch (e) { text = text.slice(1, -1); }
      return esc(text);
    };
    return fields.length ? el(`<dl class="front">${fields.map(([name, text, runsOn]) => `<div><dt>${esc(name)}</dt><dd>${value(text, runsOn)}</dd></div>`).join('')}</dl>`) : null;
  }

  const calls = {
    note: 'M8 7.2v3.6M8 5.1v.1M8 14A6 6 0 1 0 8 2a6 6 0 0 0 0 12z',
    tip: 'M6 11.5h4M6.6 13.6h2.8M5.9 9.6A4 4 0 1 1 10.1 9.6c-.4.3-.5.6-.5 1.1H6.4c0-.5-.1-.8-.5-1.1z',
    important: 'M8 4.8v3.4M8 10.2v.1M3 3h10a1 1 0 0 1 1 1v7a1 1 0 0 1-1 1H8.6L6 14v-2H3a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z',
    warning: 'M8 6.3v3.2M8 11.4v.1M7.1 2.9 1.9 12a1 1 0 0 0 .9 1.5h10.4a1 1 0 0 0 .9-1.5L8.9 2.9a1 1 0 0 0-1.8 0z',
    caution: 'M8 5v3.6M8 10.8v.1M5.5 2h5L14 5.5v5L10.5 14h-5L2 10.5v-5z'
  };
  // GitHub's names for emoji, those that files use.
  const signs = {
    '+1': '👍', '-1': '👎', art: '🎨', bell: '🔔', book: '📖', books: '📚', boom: '💥', bug: '🐛', bulb: '💡', construction: '🚧', eyes: '👀', fire: '🔥', gear: '⚙️',
    gem: '💎', globe_with_meridians: '🌐', hammer: '🔨', heart: '❤️', heavy_check_mark: '✔\uFE0E', house: '🏠', information_source: 'ℹ️', key: '🔑', link: '🔗', lock: '🔒',
    memo: '📝', no_entry: '⛔', no_entry_sign: '🚫', package: '📦', pencil: '📝', pencil2: '✏️', point_right: '👉', question: '❓', recycle: '♻️', rocket: '🚀',
    rotating_light: '🚨', smile: '😄', sparkles: '✨', speech_balloon: '💬', star: '⭐', star2: '🌟', tada: '🎉', warning: '⚠️', white_check_mark: '✅', wrench: '🔧', x: '❌', zap: '⚡'
  };
  function finish(page) {
    const walker = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode, at = node.parentElement;
      if (!/:[a-z\d_+-]+:/.test(node.nodeValue) || at?.closest('pre, code')) continue;
      // A link to a heading goes by the name of the sign.
      const heading = at?.closest('h1, h2, h3, h4, h5, h6');
      if (heading) heading.dataset.words ??= heading.textContent;
      node.nodeValue = node.nodeValue.replace(/:([a-z\d_+-]+):/g, (all, name) => Object.hasOwn(signs, name) ? signs[name] : all);
    }
    // Hebrew and Arabic read from the right.
    for (const node of page.children) if (/^(?:\s*\[!\w+\])?\P{L}*[\p{Script=Hebrew}\p{Script=Arabic}]/u.test(node.textContent)) node.dir = 'rtl';
    for (const quote of page.querySelectorAll('blockquote')) {
      const first = quote.firstElementChild, text = first?.tagName === 'P' && first.firstChild;
      const call = text?.nodeType === Node.TEXT_NODE && /^\s*\[!(note|tip|important|warning|caution)\][ \t]*(?:\n|$)/i.exec(text.nodeValue);
      if (!call) continue;
      const kind = call[1].toLowerCase();
      text.nodeValue = text.nodeValue.slice(call[0].length);
      if (first.firstChild.nodeValue === '' && first.childNodes[1]?.tagName === 'BR') first.childNodes[1].remove();
      if (!first.textContent.trim() && !first.querySelector('img, .picture')) first.remove();
      quote.className = 'call call-' + kind;
      quote.prepend(el(`<p class="kind"><svg viewBox="0 0 16 16"><path d="${calls[kind]}"/></svg>${kind[0].toUpperCase() + kind.slice(1)}</p>`));
    }
    for (const table of page.querySelectorAll('table')) {
      for (const cell of table.querySelectorAll('td')) if (cell.textContent.length > 40) cell.classList.add('long');
      for (const code of table.querySelectorAll('code')) if (code.textContent.length < 25) code.classList.add('whole');
      const box = el('<div class="table"></div>');
      table.replaceWith(box);
      box.append(table);
    }
  }

  // The file as blocks: each an element, the line of the file it starts at, and how many it takes.
  function blocksOf(text) {
    text = keepTabs(text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n'));
    // The sign is new each time: a comment in the file must not pass for one that tells a line.
    const blocks = [], starts = new WeakMap(), sign = '@' + Math.random().toString(36).slice(2) + ':';
    const front = /^---[ \t]*\n(?:([\s\S]*?)\n)?(?:---|\.\.\.)[ \t]*(?:\n|$)/.exec(text), card = front && frontMatter(front[1] || '');
    if (card) blocks.push({ node: card, line: 1 });
    footnotes = new Map(); cited = [];
    const tokens = md.lexer(card ? text.slice(front[0].length) : text), lined = [];
    let line = card ? 1 + lineBreaks(front[0]) : 1;
    for (const token of tokens) {
      // Told by a comment before it, since an element can begin in one block and end in another.
      lined.push({ type: 'html', block: true, raw: '', text: `<!--${sign}${line}-->` }, token);
      line += lineBreaks(token.raw);
    }
    let html = md.parser(lined);
    if (cited.length) {
      html += '<section><ol>';
      // One can cite the next, so the list may grow while it is written.
      for (let i = 0; i < cited.length; i++) html += `<li id="footnote-${i + 1}">${md.parser(cited[i].tokens)}<a href="#citation-${i + 1}" title="Back to the text">↩</a></li>`;
      html += '</ol></section>';
    }
    const page = sanitize(html, {
      tags, unwrap: true, gone, visit,
      comment(c) {
        if (c.data.startsWith(sign) && c.nextElementSibling) starts.set(c.nextElementSibling, Number(c.data.slice(sign.length)));
      }
    }).content;
    if (cited.length) page.lastElementChild.className = 'footnotes';
    finish(page);
    // Text that stands loose is a paragraph, with the links and pictures along in it. So no block
    // is an element that is replaced later, as a picture that can't be shown is.
    let loose = null;
    const add = (node, from) => blocks.push({ node, line: starts.get(from) || blocks.at(-1)?.line || 1 });
    for (const node of Array.from(page.childNodes)) {
      const text = node.nodeType !== Node.ELEMENT_NODE;
      if (!text && !Object.hasOwn(along, node.tagName)) {
        loose = null;
        add(node, node.className === 'table' ? node.firstChild : node);
        continue;
      }
      // Two texts side by side: a tag stood between them that this page doesn't know, such as <Card>.
      if (text && loose?.lastChild.nodeType === Node.TEXT_NODE && /\n\s*$/.test(loose.lastChild.nodeValue)) loose = null;
      // Taken out: with thousands of these left, WebKit goes over them all for each block that moves to the page.
      if (!loose && text && !node.nodeValue.trim()) { node.remove(); continue; }
      if (!loose) add(loose = document.createElement('p'), node);
      loose.append(node);
    }
    blocks.forEach((block, i) => {
      // WebKit cuts text at 65,536 characters, and takes minutes to lay out a long line across the pieces.
      block.node.normalize();
      block.key = block.node.outerHTML;
      block.lines = Math.max(1, (blocks[i + 1]?.line || line + 1) - block.line);
    });
    return blocks;
  }

  // MARK: Showing. A file written again while it is read keeps the elements that are the same,
  // and what is new or different is lit for a moment.
  let last = null, blocks = [], opened = 0;

  // Which blocks of the new text are on show already: the old block for each.
  function same(old, next) {
    const kept = new Map(), most = Math.min(old.length, next.length);
    let head = 0, tail = 0;
    while (head < most && old[head].key === next[head].key) kept.set(next[head], old[head++]);
    while (tail < most - head && old.at(-1 - tail).key === next.at(-1 - tail).key) kept.set(next.at(-1 - tail), old.at(-1 - tail++));
    const a = old.slice(head, old.length - tail), b = next.slice(head, next.length - tail), row = b.length + 1;
    // Between the equal ends, the longest run of equal ones in order. A file with too much of it new to compare is drawn again.
    if (a.length * b.length > 1e6) return kept;
    const run = new Uint16Array((a.length + 1) * row);
    for (let i = a.length - 1; i >= 0; i--) for (let j = b.length - 1; j >= 0; j--) {
      run[i * row + j] = a[i].key === b[j].key ? run[(i + 1) * row + j + 1] + 1 : Math.max(run[(i + 1) * row + j], run[i * row + j + 1]);
    }
    for (let i = 0, j = 0; i < a.length && j < b.length;) {
      if (a[i].key === b[j].key) kept.set(b[j++], a[i++]);
      else if (run[(i + 1) * row + j] >= run[i * row + j + 1]) i++; else j++;
    }
    return kept;
  }

  // An item or a row as it was written, with its box ticked or not.
  const wrote = node => node.textContent + Array.from(node.querySelectorAll('input'), box => Number(box.checked));
  const inside = (nodes, css) => nodes.flatMap(node => [...(node.matches(css) ? [node] : []), ...node.querySelectorAll(css)]);
  const titleOf = fold => fold.querySelector('summary')?.textContent;

  function show(doc) {
    const again = last?.path === doc.path, was = again ? place() : 0;
    if (!again && telling) tellPlace();
    last = doc;
    if (!again) { files.clear(); opened++; }
    let next;
    if (doc.error) next = [];
    // Swift found that drawing it takes minutes, or all of the Mac's memory.
    else if (doc.plain) {
      next = [{ node: el('<p class="empty">Shown as it is written: drawing it takes too long.</p>'), key: '', line: 1, lines: 1 }, { node: el('<pre><code></code></pre>'), key: doc.text, line: 1, lines: lineBreaks(doc.text) + 1 }];
      next[1].node.firstChild.textContent = doc.text;
    }
    else try { next = blocksOf(doc.text); } catch (e) { next = [{ node: el(`<pre><code>${esc(doc.text)}</code></pre>`), key: doc.text, line: 1, lines: 1 }]; }
    if (!next.length) next = [{ node: el(`<p class="empty">${esc(doc.error || 'This file is empty.')}</p>`), key: doc.error || '', line: 1, lines: 1 }];
    const kept = again ? same(blocks, next) : new Map(), stays = new Set(kept.values());
    // Of a list or a table written again, only the items and rows that are new are lit, and what the
    // reader has unfolded stays so.
    const going = again ? blocks.filter(block => !stays.has(block)).map(block => block.node) : [];
    const had = new Set(inside(going, 'li, tr').map(wrote)), open = new Set(inside(going, 'details[open]').map(titleOf));
    for (const block of blocks) if (!stays.has(block)) block.node.remove();
    let after = null;
    for (const block of next.toReversed()) {
      if (kept.has(block)) block.node = kept.get(block).node;
      else {
        if (again) {
          const parts = inside([block.node], 'li, tr'), fresh = parts.filter(part => !had.has(wrote(part)));
          const lit = fresh.length < parts.length ? fresh.filter(part => !fresh.some(other => other !== part && part.contains(other))) : [block.node];
          for (const node of lit) node.classList.add('changed');
          for (const fold of inside([block.node], 'details')) if (open.has(titleOf(fold))) fold.open = true;
        }
        article.insertBefore(block.node, after);
      }
      after = block.node;
    }
    blocks = next;
    outline();
    askForFiles();
    finder.refresh(true);
    if (doc.hash && toAnchor(doc.hash, again ? smooth() : 'auto')) hold();
    else if (!again) { toLine(doc.line || 0); if (finder.hits.length) finder.go(finder.nearest(), true); hold(); }
    else if (held?.node.isConnected) keep();
    else {
      // The same item in the list as it is now, the nearest if there are several.
      const away = node => Math.abs(node.getBoundingClientRect().top - held.gap), words = held && wrote(held.node);
      const twin = words && inside([article], held.node.tagName).filter(node => wrote(node) === words).sort((a, b) => away(a) - away(b))[0];
      if (twin) { held.node = twin; keep(); } else { toLine(was); hold(); }
    }
    pick();
  }
  article.addEventListener('animationend', e => e.target.classList.remove('changed', 'named'));

  // MARK: Where one is, as a line of the file and how far into its block. It outlasts a change of
  // width or of the file, and the editor opens at the same line.
  function place() {
    if (scrollY <= 0 || !blocks.length) return 0;
    let low = 0, high = blocks.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (blocks[middle].node.getBoundingClientRect().top <= 1) low = middle; else high = middle - 1;
    }
    const { node, line, lines } = blocks[low], box = node.getBoundingClientRect();
    return line + Math.min(0.999, Math.max(0, -box.top / (box.height || 1))) * lines;
  }
  function toLine(line) {
    const block = blocks.findLast(block => block.line <= line);
    if (!block || line <= 1) return scrollTo(0, 0);
    const box = block.node.getBoundingClientRect();
    scrollTo(0, scrollY + box.top + Math.min(1, (line - block.line) / block.lines) * box.height);
  }

  // A line someone named, such as README.md:40: its block is lit, with a little of what comes before it.
  function goTo(line) {
    const block = blocks.findLast(block => block.line <= line);
    if (!block) return;
    toLine(line);
    scrollBy(0, -innerHeight / 3);
    hold();
    block.node.classList.remove('changed', 'named');
    void block.node.offsetWidth;   // or an animation that runs already goes on instead of starting over
    block.node.classList.add('named');
  }

  // What is at the top of the view stays there when something above it changes its size: a picture
  // that has loaded, a paragraph written again, the panel made narrower.
  let held = null, telling = 0, size = '', ours = -1;
  const sized = () => article.offsetWidth + ' ' + article.offsetHeight;
  function hold() {
    size = sized(); ours = -1;
    // Between two blocks nothing stands: then the next one is held.
    const at = y => document.elementFromPoint(innerWidth / 2, y)?.closest('#article :is(p, li, tr, pre, h1, h2, h3, h4, h5, h6, summary, dt, dd, img)');
    const node = scrollY > 0 && (at(6) || at(22) || at(44) || at(80) || at(130));
    if (!node) { held = null; return; }
    const box = node.getBoundingClientRect();
    held = { node, gap: Math.max(0, box.top), above: Math.min(0, box.top) / (box.height || 1) };
  }
  function keep() {
    size = sized();
    if (!held?.node.isConnected) return;
    const box = held.node.getBoundingClientRect(), off = box.top - held.gap - held.above * box.height;
    if (Math.abs(off) >= 0.5) { scrollBy(0, off); ours = scrollY; }
  }
  new ResizeObserver(keep).observe(article);
  addEventListener('scroll', () => {
    // WebKit tells of scrolling before it tells of a new size, and scrolls by itself when the page
    // gets shorter: then what was at the top comes back, and not what is there now is held.
    if (size !== sized()) keep(); else if (scrollY !== ours) hold();
    telling ||= setTimeout(tellPlace, 200);
  });
  function tellPlace() {
    clearTimeout(telling);
    telling = 0;
    post({ type: 'place', path: last?.path, line: place() });
  }

  // MARK: Headings and links
  let headings = [], anchors = new Map(), told = '';
  function outline() {
    headings = Array.from(article.querySelectorAll('h1, h2, h3, h4, h5, h6')).filter(h => h.textContent.trim());
    anchors = new Map();
    const taken = new Map();
    for (const heading of headings) {
      // The name GitHub gives it, and a number where that is taken.
      const name = (heading.dataset.words || heading.textContent).trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, '').replace(/ /g, '-');
      let own = name, number = taken.get(name) || 0;
      while (anchors.has(own)) own = `${name}-${++number}`;
      taken.set(name, number);
      anchors.set(own, heading);
    }
    for (const node of article.querySelectorAll('[data-id]')) if (!anchors.has(node.dataset.id)) anchors.set(node.dataset.id, node);
    const list = headings.map(h => ({ level: Number(h.tagName[1]), text: h.textContent.trim().replace(/\s+/g, ' ') }));
    const now = JSON.stringify(list);
    if (now !== told) { told = now; post({ type: 'outline', headings: list }); }
  }
  function bring(node, behavior = smooth()) {
    for (let fold = node.closest('details:not([open])'); fold; fold = fold.parentElement.closest('details:not([open])')) fold.open = true;
    node.scrollIntoView({ block: 'start', behavior });
  }
  function toAnchor(name, behavior) {
    try { name = decodeURIComponent(name); } catch (e) {}
    name = name.replace(/^user-content-/, '');
    const node = anchors.get(name) || anchors.get(name.toLowerCase());
    if (node) bring(node, behavior);
    return !!node;
  }

  // Names of files that are really there, written as code, open them. Swift is asked which are.
  const files = new Map(), pathOf = code => code.textContent.replace(/:\d+(?::\d+)?$/, '');
  function askForFiles() {
    const ask = new Set();
    for (const code of article.querySelectorAll('code:not(pre code, a code)')) {
      const name = pathOf(code);
      if (!/^(?=.*[./])[^\s"'`<>|*?$={}:]{2,240}$/.test(name)) continue;
      if (files.get(name)) link(code); else if (!files.has(name)) ask.add(name);
    }
    if (ask.size) post({ type: 'files', paths: Array.from(ask).slice(0, 400) });
  }
  function link(code) {
    const a = el('<a href="#" class="path"></a>');
    a.dataset.path = pathOf(code);
    a.dataset.line = lineOf(code.textContent);
    code.replaceWith(a);
    a.append(code);
  }

  document.addEventListener('click', e => {
    const copy = e.target.closest('.copy'), a = e.target.closest('a');
    if (copy) {
      post({ type: 'copy', text: copy.nextElementSibling.textContent });
      copy.textContent = 'Copied';
      setTimeout(() => { copy.textContent = 'Copy'; }, 1200);
    } else if (a && 'anchor' in a.dataset) {
      e.preventDefault();
      if (!a.dataset.anchor) scrollTo({ top: 0, behavior: smooth() }); else toAnchor(a.dataset.anchor);
    } else if (a && 'path' in a.dataset) {
      e.preventDefault();
      post({ type: 'path', path: a.dataset.path, hash: a.dataset.hash || '', line: Number(a.dataset.line) });
    }
    // One to the web is WebKit's to follow: Swift is asked first, and opens the browser instead.
  });

  // Also asked after a file is shown: WebKit doesn't tell when the text that was selected goes away.
  let picked = '', picking = 0;
  function pick() {
    const text = finder.bar.contains(document.activeElement) ? '' : String(getSelection()).trim();
    if (text !== picked) { picked = text; post({ type: 'selection', text }); }
  }
  document.addEventListener('selectionchange', () => { clearTimeout(picking); picking = setTimeout(pick, 120); });

  // The link a menu is opened on or the middle button pressed: WebKit follows it by its address,
  // which for one to a file is only this page's.
  let pressed = null;
  for (const type of ['mousedown', 'contextmenu']) document.addEventListener(type, e => { pressed = e.target.closest('a'); });
  document.addEventListener('contextmenu', () => post({ type: 'menu', file: pressed?.getAttribute('href') === '#' }));

  // MARK: Find (⌘F). A phrase is found across bold words, links and line breaks inside a paragraph.
  const finder = {
    open: false, hits: [], index: -1,
    bar: el('<div class="find"><input type="text" placeholder="Find in this file" aria-label="Find"><span class="count"></span><button type="button" data-step="-1" aria-label="Previous">‹</button><button type="button" data-step="1" aria-label="Next">›</button><button type="button" data-close aria-label="Close">✕</button></div>'),
    get input() { return this.bar.firstChild; },
    show() {
      const text = String(getSelection()).trim();
      if (text && !/\n/.test(text) && text.length < 80 && document.activeElement !== this.input) this.input.value = text;
      this.open = true;
      this.bar.classList.add('show');
      this.room();
      this.input.focus();
      this.input.select();
      this.refresh();
    },
    hide() { this.open = false; this.bar.classList.remove('show'); this.room(); this.clear(); this.input.blur(); },
    // Above the first line, which the bar would cover. What is read further down stays where it is.
    room() {
      const top = article.getBoundingClientRect().top;
      document.body.classList.toggle('finding', this.open);
      if (scrollY) scrollBy(0, article.getBoundingClientRect().top - top);
    },
    clear() {
      const marks = article.querySelectorAll('mark.hit'), parents = new Set();
      for (const mark of marks) { parents.add(mark.parentNode); mark.replaceWith(...mark.childNodes); }
      for (const parent of parents) parent.normalize();
      this.hits = [];
      this.bar.querySelector('.count').textContent = '';
    },
    // `stay`: the file was written again. The view stays where it is.
    refresh(stay = false) {
      if (!this.open) return;
      const query = fold(this.input.value.trim()), was = this.index;
      this.clear();
      if (!query) return;
      // One range for all marks: WebKit moves every range there is with each change of the page.
      const texts = new Map(), walker = document.createTreeWalker(article, NodeFilter.SHOW_TEXT), range = document.createRange();
      while (walker.nextNode()) {
        const node = walker.currentNode;
        if (node.parentElement.closest('.copy')) continue;
        const box = node.parentElement.closest('p, li, h1, h2, h3, h4, h5, h6, td, th, pre, dt, dd, summary, blockquote, #article');
        if (!texts.has(box)) texts.set(box, []);
        texts.get(box).push(node);
      }
      for (const nodes of texts.values()) {
        const found = [], ends = [];
        let text = '';
        for (const node of nodes) ends.push((text += node.nodeValue).length);
        text = fold(text);
        for (let at = text.indexOf(query); at >= 0; at = text.indexOf(query, at + query.length)) found.push(at);
        // From the last one back: a mark splits its node, and only what is before it stays in place.
        let last = nodes.length - 1;
        const hits = found.reverse().map(at => {
          const marks = [];
          while (last > 0 && ends[last - 1] >= at + query.length) last--;
          for (let i = last; i >= 0 && ends[i] > at; i--) {
            const start = ends[i - 1] || 0, from = Math.max(at, start), to = Math.min(at + query.length, ends[i]);
            if (from >= to) continue;
            const mark = document.createElement('mark');
            range.setStart(nodes[i], from - start);
            range.setEnd(nodes[i], to - start);
            mark.className = 'hit';
            range.surroundContents(mark);
            marks.unshift(mark);
          }
          return marks;
        });
        this.hits.push(...hits.reverse());
      }
      this.go(stay ? Math.min(Math.max(was, 0), this.hits.length - 1) : this.nearest(), stay);
    },
    // The first at or below the top of the view, as one would look for it from there.
    nearest() {
      const at = this.hits.findIndex(([mark]) => mark.getBoundingClientRect().top >= 0);
      return at < 0 ? this.hits.length - 1 : at;
    },
    go(index, stay = false) {
      for (const mark of this.hits[this.index] || []) mark.classList.remove('current');
      this.index = index;
      this.bar.querySelector('.count').textContent = this.hits.length ? `${index + 1} of ${this.hits.length}` : 'No matches';
      const marks = this.hits[index];
      if (!marks) return;
      for (const mark of marks) mark.classList.add('current');
      if (stay) return;
      for (let fold = marks[0].closest('details:not([open])'); fold; fold = fold.parentElement.closest('details:not([open])')) fold.open = true;
      marks[0].scrollIntoView({ block: 'center' });
    },
    step(by) { if (this.hits.length) this.go((this.index + by + this.hits.length) % this.hits.length); }
  };
  document.body.append(finder.bar);
  finder.input.addEventListener('input', () => finder.refresh());
  finder.bar.addEventListener('click', e => {
    const button = e.target.closest('button');
    if (button?.dataset.step) finder.step(Number(button.dataset.step)); else if (button) finder.hide();
  });
  document.addEventListener('keydown', e => {
    const key = e.key.toLowerCase();
    if (e.metaKey && !e.shiftKey && key === 'f') finder.show();
    else if (e.metaKey && key === 'g' && finder.open) finder.step(e.shiftKey ? -1 : 1);
    else if (key === 'enter' && document.activeElement === finder.input) finder.step(e.shiftKey ? -1 : 1);
    else if (key === 'escape' && finder.open) finder.hide();
    else return;
    e.preventDefault();
  });

  window.doc = {
    show,
    follow: () => pressed?.click(),
    setTheme(theme) {
      const dark = isDark(), body = document.body.classList;
      window.page.setTheme(theme);
      for (const width of ['wide', 'narrow']) body.toggle('width-' + width, theme.width === width);
      body.toggle('compact', theme.density === 'compact');
      if (last && dark !== isDark() && /<picture/i.test(last.text || '')) {
        show({ ...last, hash: '' });
        for (const node of article.querySelectorAll('.changed')) node.classList.remove('changed');
      }
    },
    setWrap: on => document.body.classList.toggle('wrap', !!on),
    go: index => headings[index] && bring(headings[index]),
    goTo,
    find: () => finder.show(),
    // Of the names asked about, those that are files or folders.
    files({ path, asked, there }) {
      if (path !== last?.path) return;
      for (const name of asked) files.set(name, there.includes(name));
      askForFiles();
    },
    place,
    shown: () => last?.path
  };
  post({ type: 'ready' });
})();
